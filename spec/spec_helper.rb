# frozen_string_literal: true

# Configure Rails Environment
ENV['RAILS_ENV'] = 'test'
CI_ORM = (ENV['CI_ORM'] || :active_record).to_sym
PK_COLUMN = {active_record: :id, mongoid: :_id}[CI_ORM]

if RUBY_ENGINE == 'jruby'
  # Workaround for JRuby CI failure https://github.com/jruby/jruby/issues/6547#issuecomment-774104996
  require 'i18n/backend'
  require 'i18n/backend/simple'
end

require 'fileutils'
require 'simplecov'
require 'simplecov-lcov'

SimpleCov.formatters = [SimpleCov::Formatter::HTMLFormatter, SimpleCov::Formatter::LcovFormatter]

SimpleCov.start do
  add_filter '/spec/'
  add_filter '/vendor/bundle/'
end

SimpleCov::Formatter::LcovFormatter.config do |c|
  c.report_with_single_file = true
  c.single_report_path = 'coverage/lcov.info'
end

require File.expand_path('dummy_app/config/environment', __dir__)

require 'rspec/rails'
require 'factory_bot'
require 'factories'
require 'policies'
require "database_cleaner/#{CI_ORM}"
require "orm/#{CI_ORM}"
require 'paper_trail/frameworks/rspec' if defined?(PaperTrail)

CARRIERWAVE_MOUNTED = CI_ORM == :active_record || defined?(CarrierWave::Mongoid)

Dir[File.expand_path('support/**/*.rb', __dir__),
    File.expand_path('shared_examples/**/*.rb', __dir__)].sort.each { |f| require f }

ActionMailer::Base.delivery_method = :test
ActionMailer::Base.perform_deliveries = true
ActionMailer::Base.default_url_options[:host] = 'example.com'

Rails.backtrace_cleaner.remove_silencers!

require 'capybara/cuprite'
Capybara.javascript_driver = :cuprite
Capybara.register_driver(:cuprite) do |app|
  # Refs. https://github.com/rubycdp/ferrum/issues/470
  #
  # A cold CI runner regularly takes longer than Ferrum's ten second default to
  # get the first Chrome up far enough to report its websocket URL, which shows
  # up as a Ferrum::ProcessTimeoutError on whichever js example happens to run
  # first. Waiting longer costs nothing when the browser does start.
  Capybara::Cuprite::Driver.new(app, js_errors: true, process_timeout: 60)
end
Capybara.server = :webrick

RailsAdmin.setup_all_extensions

# Rails 8 draws routes lazily in development and test (Rails::Engine::LazyRouteSet),
# and the first access is what triggers the draw. That path is not thread-safe:
# RoutesReloader#execute flips @loaded to true *before* reloading, and reloading
# undefines every named route helper before redefining it. A second thread landing
# in that window gets nil from #reload_routes_unless_loaded, so LazyRouteSet's
# method_missing falls through to super and raises NoMethodError instead of waiting.
#
# js: true examples serve requests from WEBrick threads while the example itself
# calls route helpers, so both sides race to trigger the very first draw. Warm the
# routes up here, while still single-threaded, so nothing has to draw them later.
Rails.application.reload_routes_unless_loaded if Rails.application.respond_to?(:reload_routes_unless_loaded)

RSpec.configure do |config|
  config.expect_with :rspec do |c|
    c.syntax = :expect
  end

  config.disable_monkey_patching!

  config.include RSpec::Matchers
  config.include RailsAdmin::Engine.routes.url_helpers

  config.include Warden::Test::Helpers

  config.include Capybara::DSL, type: :request
  config.include Capybara::RSpecMatchers, type: :request

  config.verbose_retry = true
  config.display_try_failure_messages = true
  config.around :each, :js do |example|
    example.run_with_retry retry: (ENV['CI'] && RUBY_ENGINE == 'jruby' ? 3 : 2)
  end
  # Capybara's own after hook resets the sessions before it restores the driver,
  # so when resetting raises - which a browser that died during a js example
  # reliably does - the driver is left pointing at cuprite, and the non-js
  # examples that follow run through the browser instead of rack_test. They then
  # fail in ways that have nothing to do with what they test: a download rather
  # than a rendered page, for one. after hooks run in reverse order of
  # definition, so this one restores the driver before Capybara can give up.
  config.after do
    Capybara.use_default_driver
  end
  config.after :each, :js do
    next unless page.driver.browser.respond_to?(:console)

    page.driver.browser.console.select { |message| message.source == :console_api }.each { |message| warn(message) }
  end

  config.retry_callback = proc do |example|
    example.metadata[:retry] = 6 if [Ferrum::DeadBrowserError, Ferrum::NoExecutionContextError, Ferrum::TimeoutError].include?(example.exception.class)
    if example.metadata[:js]
      attempt = 0
      begin
        Capybara.reset!
      rescue Ferrum::TimeoutError, Ferrum::NoExecutionContextError
        attempt += 1
        raise if attempt >= 5

        retry
      end
    end
  end

  config.before(:suite) do
    dummy = File.expand_path('dummy_app', __dir__)
    if CI_ASSET == :external
      # Build rails_admin.{js,css} into the dummy app the way a jsbundling/cssbundling app would.
      system('npm', 'install', '--silent', chdir: dummy) || raise('dummy app npm install failed')
      system('npm', 'run', 'build', '--silent', chdir: dummy) || raise('dummy app asset build failed')
    else
      # sprockets/propshaft serve the gem's prebuilt app/assets/builds/rails_admin.{js,css}.
      # A leftover :external build in the dummy app sits earlier on the asset path and would
      # shadow it - drop it so switching CI_ASSET locally stays deterministic.
      FileUtils.rm_f(Dir[File.join(dummy, 'app/assets/builds/rails_admin.{js,css}')])
    end
  end

  config.before do |example|
    DatabaseCleaner.strategy =
      if CI_ORM == :mongoid || example.metadata[:js]
        :deletion
      else
        :transaction
      end

    DatabaseCleaner.start
    RailsAdmin::Config.reset
    RailsAdmin::Config.asset_source = CI_ASSET
  end

  config.after(:each) do
    Warden.test_reset!
    DatabaseCleaner.clean
  end

  CI_TARGET_ORMS.each do |orm|
    if orm == CI_ORM
      config.filter_run_excluding "skip_#{orm}": true
    else
      config.filter_run_excluding orm => true
    end
  end

  # MongoDB has transactions only on a replica set, which CI runs but a local server may not.
  config.filter_run_excluding transactions: ->(_) { CI_ORM == :mongoid && !Mongoid.default_client.database.command(hello: 1).first.key?('setName') }

  config.filter_run_excluding composite_primary_keys: true unless defined?(ActiveRecord) && ActiveRecord.gem_version >= Gem::Version.new('7.1') || defined?(CompositePrimaryKeys)
end

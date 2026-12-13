# frozen_string_literal: true

module UrlBlocklistHelper
  # The URLs the browser blocks requests to. Cuprite 1.0 moved the blocklist
  # from the browser to the driver.
  def url_blocklist
    url_blocklist_owner.url_blacklist # rubocop:disable Naming/InclusiveLanguage
  end

  def url_blocklist=(patterns)
    url_blocklist_owner.url_blacklist = patterns # rubocop:disable Naming/InclusiveLanguage
  end

private

  def url_blocklist_owner
    page.driver.respond_to?(:url_blacklist) ? page.driver : page.driver.browser # rubocop:disable Naming/InclusiveLanguage
  end
end

RSpec.configure do |config|
  config.include UrlBlocklistHelper, type: :request
end

# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'HistoryIndex action', type: :request, active_record: true do
  subject { page }

  let(:user) { FactoryBot.create :user }
  let(:paper_trail_test) { FactoryBot.create :paper_trail_test }
  before(:each) do
    RailsAdmin.config do |config|
      config.audit_with :paper_trail, 'User', 'PaperTrail::Version'
    end

    PaperTrail::Version.delete_all
    with_versioning do
      PaperTrail.request.whodunnit = user.id
      30.times do |i|
        paper_trail_test.update!(name: "updated name #{i}")
      end
    end
  end

  it 'shows the history' do
    visit history_index_path(model_name: 'paper_trail_test')
    is_expected.to have_css(%([href="/admin/paper_trail_test/#{paper_trail_test.id}"]), count: 20)
  end

  it 'supports pagination' do
    visit history_index_path(model_name: 'paper_trail_test', page: 2)
    is_expected.to have_css(%([href="/admin/paper_trail_test/#{paper_trail_test.id}"]), count: 11)
  end

  it 'supports sorting', js: true do
    visit history_index_path(model_name: 'paper_trail_test')
    find('th.header', text: 'Item').click
    is_expected.to have_css('th.item.headerSortDown')
  end

  it 'keeps the sort and drops the page on search' do
    visit history_index_path(model_name: 'paper_trail_test', sort: 'item', sort_reverse: 'true', page: 2)
    fill_in 'query', with: 'update'
    click_button 'Refresh'
    expect(page).to have_current_path(/query=update/)
    expect(Rack::Utils.parse_query(URI.parse(current_url).query)).to eq('query' => 'update', 'sort' => 'item', 'sort_reverse' => 'true')
  end

  it 'drops the page from the sort links' do
    visit history_index_path(model_name: 'paper_trail_test', page: 2)
    queries = all('th.header', minimum: 1).map { |th| Rack::Utils.parse_query(URI.parse(th['data-href']).query) }
    expect(queries).to all(include('sort'))
    expect(queries.flat_map(&:keys)).not_to include('page')
  end

  describe 'authorization scope' do
    class HistoryIndexAbility
      include CanCan::Ability
      def initialize(user)
        can :access, :rails_admin
        can :read, :dashboard
        if user.roles.include?(:restricted)
          can :manage, PaperTrailTest, name: 'mine'
        else
          can :manage, :all
        end
      end
    end

    before do
      with_versioning do
        PaperTrailTest.create!(name: 'mine')
        PaperTrailTest.create!(name: 'theirs').update!(name: 'theirs-updated')
        # Its last state is within the restricted scope, but that cannot be told from the records
        doomed = PaperTrailTest.create!(name: 'mine')
        doomed.destroy!
        @destroyed_label = "Paper trail test ##{doomed.id}"
      end
      RailsAdmin.config do |c|
        c.authenticate_with { warden.authenticate! scope: :user }
        c.current_user_method(&:current_user)
      end
      login_as user
    end

    context 'with CanCanCan' do
      before { RailsAdmin.config { |c| c.authorize_with(:cancancan, HistoryIndexAbility) } }

      it 'lists only the records the user may see' do
        user.update(roles: %i[restricted])
        visit history_index_path(model_name: 'paper_trail_test')
        is_expected.to have_css('td', text: /\Amine\z/)
        is_expected.not_to have_content('theirs-updated')
      end

      it 'leaves out destroyed records unless the user may see every record' do
        user.update(roles: %i[restricted])
        visit history_index_path(model_name: 'paper_trail_test')
        is_expected.not_to have_content(@destroyed_label)
      end

      it 'lists destroyed records for a user who may see every record' do
        visit history_index_path(model_name: 'paper_trail_test')
        is_expected.to have_content(@destroyed_label)
        is_expected.to have_content('theirs-updated')
      end
    end

    context 'with Pundit' do
      before do
        stub_const('PaperTrailTestPolicy', Class.new(ApplicationPolicy) do
          const_set(:Scope, Class.new do
            def initialize(_user, scope)
              @scope = scope
            end

            def resolve
              @scope.where(name: 'mine')
            end
          end)
        end)
        RailsAdmin.config { |c| c.authorize_with(:pundit) }
        user.update(roles: %i[admin])
      end

      it 'lists only the records within the policy scope' do
        visit history_index_path(model_name: 'paper_trail_test')
        is_expected.to have_css('td', text: /\Amine\z/)
        is_expected.not_to have_content('theirs-updated')
        is_expected.not_to have_content(@destroyed_label)
      end
    end

    context 'without authorization' do
      it 'lists destroyed records' do
        visit history_index_path(model_name: 'paper_trail_test')
        is_expected.to have_content(@destroyed_label)
      end
    end

    context 'with an auditing adapter which cannot narrow the listing' do
      let(:legacy_adapter) do
        Class.new do
          def initialize(inner)
            @inner = inner
          end

          def listing_for_model(*args)
            @inner.listing_for_model(*args)
          end
        end
      end

      before do
        adapter_class = legacy_adapter
        RailsAdmin.config do |c|
          c.authorize_with(:cancancan, HistoryIndexAbility)
          c.audit_with { @auditing_adapter = adapter_class.new(RailsAdmin::Extensions::PaperTrail::AuditingAdapter.new(self, 'User', 'PaperTrail::Version')) }
        end
        allow(Rails.logger).to receive(:warn).and_call_original
      end

      it 'lists nothing and warns when the user may not see every record' do
        user.update(roles: %i[restricted])
        expect(Rails.logger).to receive(:warn).with(/listing_for_objects/)
        visit history_index_path(model_name: 'paper_trail_test')
        is_expected.not_to have_css('td', text: /\Amine\z/)
        is_expected.not_to have_content('theirs-updated')
      end

      it 'lists everything when the user may see every record' do
        expect(Rails.logger).not_to receive(:warn).with(/listing_for_objects/)
        visit history_index_path(model_name: 'paper_trail_test')
        is_expected.to have_content('theirs-updated')
        is_expected.to have_content(@destroyed_label)
      end
    end
  end

  context "when Kaminari's custom param_name is set" do
    before { Kaminari.config.param_name = :pagina }
    after { Kaminari.config.param_name = :page }

    it 'picks the page value from params' do
      visit history_index_path(model_name: 'paper_trail_test', pagina: 2)
      is_expected.to have_css(%([href="/admin/paper_trail_test/#{paper_trail_test.id}"]), count: 11)
    end

    it 'drops the page on search' do
      visit history_index_path(model_name: 'paper_trail_test', sort: 'item', pagina: 2)
      fill_in 'query', with: 'update'
      click_button 'Refresh'
      expect(page).to have_current_path(/query=update/)
      expect(Rack::Utils.parse_query(URI.parse(current_url).query)).to eq('query' => 'update', 'sort' => 'item')
    end

    it 'drops the page from the sort links' do
      visit history_index_path(model_name: 'paper_trail_test', pagina: 2)
      queries = all('th.header', minimum: 1).map { |th| Rack::Utils.parse_query(URI.parse(th['data-href']).query) }
      expect(queries).to all(include('sort'))
      expect(queries.flat_map(&:keys)).not_to include('pagina')
    end
  end
end

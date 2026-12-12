# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Dashboard action', type: :request do
  subject { page }

  it 'shows statistics by default' do
    allow(RailsAdmin.config(Player).abstract_model).to receive(:count).and_return(0)
    expect(RailsAdmin.config(Player).abstract_model).to receive(:count)
    visit dashboard_path
  end

  it 'does not show statistics if turned off' do
    RailsAdmin.config do |c|
      c.included_models = [Player]
      c.actions do
        dashboard do
          statistics false
        end
        index # mandatory
      end
    end

    expect(RailsAdmin.config(Player).abstract_model).not_to receive(:count)
    visit dashboard_path
  end

  it 'does not show history if turned off', active_record: true do
    RailsAdmin.config do |c|
      c.audit_with :paper_trail, 'User', 'PaperTrail::Version'
      c.included_models = [PaperTrailTest]
      c.actions do
        dashboard do
          history false
        end
        index # mandatory
        new
        history_index
      end
    end
    with_versioning do
      visit new_path(model_name: 'paper_trail_test')
      fill_in 'paper_trail_test[name]', with: 'Jackie Robinson'
      click_button 'Save'
    end
    visit dashboard_path
    is_expected.not_to have_content 'Jackie Robinson'
  end

  describe 'history', active_record: true do
    let(:user) { FactoryBot.create :user }

    before do
      with_versioning do
        PaperTrailTest.create!(name: 'mine')
        PaperTrailTest.create!(name: 'theirs').update!(name: 'theirs-updated')
        doomed = PaperTrailTest.create!(name: 'mine')
        doomed.destroy!
        @destroyed_label = "Paper trail test ##{doomed.id}"
      end
      RailsAdmin.config do |c|
        c.audit_with :paper_trail, 'User', 'PaperTrail::Version'
        c.authenticate_with { warden.authenticate! scope: :user }
        c.current_user_method(&:current_user)
      end
      login_as user
    end

    it 'shows the history of every record without authorization' do
      visit dashboard_path
      is_expected.to have_content('theirs-updated')
      is_expected.to have_content(@destroyed_label)
    end

    context 'with CanCanCan' do
      let(:ability) do
        Class.new do
          include CanCan::Ability
          def initialize(_user)
            can :access, :rails_admin
            can :read, :dashboard
            can :read, :history
            can :manage, PaperTrailTest, name: 'mine'
          end
        end
      end

      it 'leaves out a model the user may see only part of' do
        ability_class = ability
        RailsAdmin.config { |c| c.authorize_with(:cancancan, ability_class) }
        visit dashboard_path
        is_expected.not_to have_css('td', text: /\Amine\z/)
        is_expected.not_to have_content('theirs-updated')
        is_expected.not_to have_content(@destroyed_label)
      end

      it 'shows the history of a model the user may see every record of' do
        full_ability = Class.new do
          include CanCan::Ability
          def initialize(_user)
            can :manage, :all
          end
        end
        RailsAdmin.config { |c| c.authorize_with(:cancancan, full_ability) }
        visit dashboard_path
        is_expected.to have_content('theirs-updated')
        is_expected.to have_content(@destroyed_label)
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
          define_method(:index?) { true }
        end)
        RailsAdmin.config { |c| c.authorize_with(:pundit) }
        user.update(roles: %i[admin])
      end

      it 'leaves out a model whose policy scope is narrowed' do
        visit dashboard_path
        is_expected.not_to have_css('td', text: /\Amine\z/)
        is_expected.not_to have_content('theirs-updated')
        is_expected.not_to have_content(@destroyed_label)
      end
    end
  end

  it 'counts are different for same-named models in different modules' do
    allow(RailsAdmin.config(User::Confirmed).abstract_model).to receive(:count).and_return(10)
    allow(RailsAdmin.config(Comment::Confirmed).abstract_model).to receive(:count).and_return(0)

    visit dashboard_path
    expect(find('tr.user_confirmed_links .progress').text).to eq '10'
    expect(find('tr.comment_confirmed_links .progress').text).to eq '0'
  end

  it 'most recent change dates are different for same-named models in different modules' do
    user_create = 10.days.ago
    comment_create = 20.days.ago
    FactoryBot.create(:user_confirmed, created_at: user_create)
    FactoryBot.create(:comment_confirmed, created_at: comment_create)

    visit dashboard_path
    expect(find('tr.user_confirmed_links')).to have_content '10 days ago'
    expect(find('tr.comment_confirmed_links')).to have_content '20 days ago'
  end

  describe 'I18n' do
    around do |example|
      I18n.config.available_locales = I18n.config.available_locales + [:xx]
      I18n.backend.class.send(:include, I18n::Backend::Pluralization)
      I18n.backend.store_translations :xx,
                                      admin: {
                                        misc: {
                                          ago: 'back',
                                        },
                                      },
                                      datetime: {
                                        distance_in_words: {
                                          x_days: {
                                            one: '1 day',
                                          },
                                        },
                                      }

      I18n.locale = :xx

      example.run

      I18n.locale = :en
      I18n.config.available_locales = I18n.config.available_locales - [:xx]
    end

    it "fallbacks to 'ago' when 'time_ago' is not available" do
      FactoryBot.create(:player, created_at: 1.day.ago)

      visit dashboard_path
      expect(page).to have_content '1 day back'
    end
  end
end

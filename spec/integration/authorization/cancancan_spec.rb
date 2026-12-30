# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'RailsAdmin CanCanCan Authorization', type: :request do
  class Ability
    include CanCan::Ability
    def initialize(user)
      can :access, :rails_admin if user.roles.include? :admin
      can :read, :dashboard
      if user.roles.include? :test_exception
        can :access, :rails_admin
        can :manage, :all
        can :show_in_app, :all

        can %i[update destroy], Player
        cannot %i[update destroy], Player, retired: true
      else
        can :manage, Player if user.roles.include? :manage_player
        can :read, Player, retired: false if user.roles.include? :read_player
        can :create, Player, suspended: true if user.roles.include? :create_player
        can :update, Player, retired: false if user.roles.include? :update_player
        can :destroy, Player, retired: false if user.roles.include? :destroy_player
        can :history, Player, retired: false if user.roles.include? :history_player
        can :show_in_app, Player, retired: false if user.roles.include? :show_in_app_player
      end
    end
  end

  class AdminAbility
    include CanCan::Ability
    def initialize(user)
      can :access, :rails_admin if user.roles.include? :admin
      can :show_in_app, :all
      can :manage, :all
    end
  end

  # Rules that look at what a record holds once the input is assigned
  class AssociationAbility
    include CanCan::Ability
    def initialize(_user)
      can :access, :rails_admin
      can :read, :dashboard
      can :read, Team, name: 'mine'
      can(:update, Team) { |team| team.name == 'mine' && team.players.all? { |p| p.name == 'mine' } && team.fans.all? { |f| f.name == 'mine' } }
      can :read, Player, name: 'mine'
      can(:update, Player) { |player| player.name == 'mine' && (player.team.nil? || player.team.name == 'mine') && (player.draft.nil? || player.draft.college == 'mine') }
      can(:create, Player) { |player| player.team.nil? || player.team.name == 'mine' }
      can :manage, Fan, name: 'mine'
      can :manage, Draft, college: 'mine'
    end
  end

  # Only some of the associated records may be read
  class ReadableTeamAbility
    include CanCan::Ability
    def initialize(_user)
      can :access, :rails_admin
      can :read, :dashboard
      can :manage, Player
      can :read, Team, name: 'mine'
    end
  end

  subject { page }

  before do
    RailsAdmin.config do |c|
      c.authorize_with(:cancancan)
      c.authenticate_with { warden.authenticate! scope: :user }
      c.current_user_method(&:current_user)
    end
    @player_model = RailsAdmin::AbstractModel.new(Player)
    @user = FactoryBot.create :user
    login_as @user
  end

  describe 'with no roles' do
    before do
      @user.update(roles: [])
    end

    it 'GET /admin should raise CanCan::AccessDenied' do
      expect { visit dashboard_path }.to raise_error(CanCan::AccessDenied)
    end

    it 'GET /admin/player should raise CanCan::AccessDenied' do
      expect { visit index_path(model_name: 'player') }.to raise_error(CanCan::AccessDenied)
    end
  end

  describe 'with read player role' do
    before do
      @user.update(roles: %i[admin read_player])
    end

    it 'GET /admin should show Player but not League' do
      visit dashboard_path
      is_expected.to have_content('Player')
      is_expected.not_to have_content('League')
      is_expected.not_to have_content('Add new')
    end

    it 'GET /admin/player should render successfully but not list retired players and not show new, edit, or delete actions' do
      # ensure :name column to be shown
      RailsAdmin.config Player do
        list do
          field :name
        end
      end
      @players = [
        FactoryBot.create(:player, retired: false),
        FactoryBot.create(:player, retired: true),
      ]

      visit index_path(model_name: 'player')

      is_expected.to have_content(@players[0].name)
      is_expected.not_to have_content(@players[1].name)
      is_expected.not_to have_content('Add new')
      is_expected.to have_css('.show_member_link')
      is_expected.not_to have_css('.edit_member_link')
      is_expected.not_to have_css('.delete_member_link')
      is_expected.not_to have_css('.history_show_member_link')
      is_expected.not_to have_css('.show_in_app_member_link')
    end

    it 'GET /admin/team should raise CanCan::AccessDenied' do
      expect { visit index_path(model_name: 'team') }.to raise_error(CanCan::AccessDenied)
    end

    it 'GET /admin/player/new should raise CanCan::AccessDenied' do
      expect { visit new_path(model_name: 'player') }.to raise_error(CanCan::AccessDenied)
    end
  end

  describe 'with create and read player role' do
    before do
      @user.update(roles: %i[admin read_player create_player])
    end

    it 'GET /admin/player/new should render and create record upon submission' do
      visit new_path(model_name: 'player')

      is_expected.not_to have_content('Save and edit')
      is_expected.not_to have_content('Delete')

      is_expected.to have_content('Save and add another')
      fill_in 'player[name]', with: 'Jackie Robinson'
      fill_in 'player[number]', with: '42'
      fill_in 'player[position]', with: 'Second baseman'
      click_button 'Save' # first(:button, "Save").click
      is_expected.not_to have_content('Edit')

      @player = RailsAdmin::AbstractModel.new('Player').first
      expect(@player.name).to eq('Jackie Robinson')
      expect(@player.number).to eq(42)
      expect(@player.position).to eq('Second baseman')
      expect(@player).to be_suspended # suspended is inherited behavior based on permission
    end

    it 'POST /admin/player/new with unauthorized attribute value should raise access denied' do
      visit new_path(model_name: 'player')
      fill_in 'player[name]', with: 'Jackie Robinson'
      choose name: 'player[suspended]', option: '0'
      expect { click_button 'Save' }.to raise_error(CanCan::AccessDenied)
    end

    it 'GET /admin/player/1/edit should raise access denied' do
      @player = FactoryBot.create :player
      expect { visit edit_path(model_name: 'player', id: @player.id) }.to raise_error(CanCan::AccessDenied)
    end
  end

  describe 'with update and read player role' do
    before do
      @user.update(roles: %i[admin read_player update_player])
    end

    it 'GET /admin/player/1/edit should render and update record upon submission' do
      @player = FactoryBot.create :player
      visit edit_path(model_name: 'player', id: @player.id)
      is_expected.to have_content('Save and edit')
      is_expected.not_to have_content('Save and add another')
      is_expected.not_to have_content('Add new')
      is_expected.not_to have_content('Delete')
      is_expected.not_to have_content('History')
      is_expected.not_to have_content('Show in app')
      fill_in 'player[name]', with: 'Jackie Robinson'
      click_button 'Save' # click_button "Save" # first(:button, "Save").click
      @player.reload
      expect(@player.name).to eq('Jackie Robinson')
    end

    it 'GET /admin/player/1/edit with retired player should raise access denied' do
      @player = FactoryBot.create :player, retired: true
      expect { visit edit_path(model_name: 'player', id: @player.id) }.to raise_error(CanCan::AccessDenied)
    end

    it 'PUT /admin/player/new with unauthorized attribute value should raise access denied' do
      @player = FactoryBot.create :player
      visit edit_path(model_name: 'player', id: @player.id)
      choose name: 'player[retired]', option: '1'
      expect { click_button 'Save' }.to raise_error(CanCan::AccessDenied)
    end

    it 'GET /admin/player/1/delete should raise access denied' do
      @player = FactoryBot.create :player
      expect { visit delete_path(model_name: 'player', id: @player.id) }.to raise_error(CanCan::AccessDenied)
    end
  end

  describe 'with history role' do
    it 'shows links to history action' do
      @user.update(roles: %i[admin read_player history_player])
      @player = FactoryBot.create :player

      visit index_path(model_name: 'player')
      is_expected.to have_css('.show_member_link')
      is_expected.not_to have_css('.edit_member_link')
      is_expected.not_to have_css('.delete_member_link')
      is_expected.to have_css('.history_show_member_link')

      visit show_path(model_name: 'player', id: @player.id)
      is_expected.to have_content('Show')
      is_expected.not_to have_content('Edit')
      is_expected.not_to have_content('Delete')
      is_expected.to have_content('History')
    end
  end

  describe 'with show in app role' do
    it 'shows links to show in app action' do
      @user.update(roles: %i[admin read_player show_in_app_player])
      @player = FactoryBot.create :player

      visit index_path(model_name: 'player')
      is_expected.to have_css('.show_member_link')
      is_expected.not_to have_css('.edit_member_link')
      is_expected.not_to have_css('.delete_member_link')
      is_expected.not_to have_css('.history_show_member_link')
      is_expected.to have_css('.show_in_app_member_link')

      visit show_path(model_name: 'player', id: @player.id)
      is_expected.to have_content('Show')
      is_expected.not_to have_content('Edit')
      is_expected.not_to have_content('Delete')
      is_expected.not_to have_content('History')
      is_expected.to have_content('Show in app')
    end
  end

  describe 'with all roles' do
    it 'shows links to all actions' do
      @user.update(roles: %i[admin manage_player])
      @player = FactoryBot.create :player

      visit index_path(model_name: 'player')
      is_expected.to have_css('.show_member_link')
      is_expected.to have_css('.edit_member_link')
      is_expected.to have_css('.delete_member_link')
      is_expected.to have_css('.history_show_member_link')
      is_expected.to have_css('.show_in_app_member_link')

      visit show_path(model_name: 'player', id: @player.id)
      is_expected.to have_content('Show')
      is_expected.to have_content('Edit')
      is_expected.to have_content('Delete')
      is_expected.to have_content('History')
      is_expected.to have_content('Show in app')
    end
  end

  describe 'with destroy and read player role' do
    before do
      @user.update(roles: %i[admin read_player destroy_player])
    end

    it 'GET /admin/player/1/delete should render and destroy record upon submission' do
      @player = FactoryBot.create :player
      player_id = @player.id
      visit delete_path(model_name: 'player', id: player_id)

      click_button "Yes, I'm sure"

      expect(@player_model.get(player_id)).to be_nil
    end

    it 'GET /admin/player/1/delete with retired player should raise access denied' do
      @player = FactoryBot.create :player, retired: true
      expect { visit delete_path(model_name: 'player', id: @player.id) }.to raise_error(CanCan::AccessDenied)
    end

    it 'GET /admin/player/bulk_delete should render records which are authorized to' do
      active_player = FactoryBot.create :player, retired: false
      retired_player = FactoryBot.create :player, retired: true

      post bulk_action_path(bulk_action: 'bulk_delete', model_name: 'player', bulk_ids: [active_player, retired_player].collect(&:id))

      expect(response.body).to include(active_player.name)
      expect(response.body).not_to include(retired_player.name)
    end

    it 'POST /admin/player/bulk_destroy should destroy records which are authorized to' do
      active_player = FactoryBot.create :player, retired: false
      retired_player = FactoryBot.create :player, retired: true

      delete bulk_delete_path(model_name: 'player', bulk_ids: [active_player, retired_player].collect(&:id))
      expect(@player_model.get(active_player.id)).to be_nil
      expect(@player_model.get(retired_player.id)).not_to be_nil
    end
  end

  describe 'with exception role' do
    it 'GET /admin/player/bulk_delete should render records which are authorized to' do
      @user.update(roles: %i[admin test_exception])
      active_player = FactoryBot.create :player, retired: false
      retired_player = FactoryBot.create :player, retired: true

      post bulk_action_path(bulk_action: 'bulk_delete', model_name: 'player', bulk_ids: [active_player, retired_player].collect(&:id))

      expect(response.body).to include(active_player.name)
      expect(response.body).not_to include(retired_player.name)
    end

    it 'POST /admin/player/bulk_destroy should destroy records which are authorized to' do
      @user.update(roles: %i[admin test_exception])
      active_player = FactoryBot.create :player, retired: false
      retired_player = FactoryBot.create :player, retired: true

      delete bulk_delete_path(model_name: 'player', bulk_ids: [active_player, retired_player].collect(&:id))
      expect(@player_model.get(active_player.id)).to be_nil
      expect(@player_model.get(retired_player.id)).not_to be_nil
    end
  end

  describe 'with a custom admin ability' do
    before do
      RailsAdmin.config do |c|
        c.authorize_with :cancancan do
          ability_class { AdminAbility }
        end
      end
      @user = FactoryBot.create :user
      login_as @user
    end

    describe 'with admin role only' do
      before do
        @user.update(roles: [:admin])
      end

      it 'GET /admin/team should render successfully' do
        visit index_path(model_name: 'team')
        expect(page.status_code).to eq(200)
      end

      it 'GET /admin/player/new should render successfully' do
        visit new_path(model_name: 'player')
        expect(page.status_code).to eq(200)
      end

      it 'GET /admin/player/1/edit should render successfully' do
        @player = FactoryBot.create :player
        visit edit_path(model_name: 'player', id: @player.id)
        expect(page.status_code).to eq(200)
      end

      it 'GET /admin/player/1/edit with retired player should render successfully' do
        @player = FactoryBot.create :player, retired: true
        visit edit_path(model_name: 'player', id: @player.id)
        expect(page.status_code).to eq(200)
      end

      it 'GET /admin/player/1/delete should render successfully' do
        @player = FactoryBot.create :player
        visit delete_path(model_name: 'player', id: @player.id)
        expect(page.status_code).to eq(200)
      end

      it 'GET /admin/player/1/delete with retired player should render successfully' do
        @player = FactoryBot.create :player, retired: true
        visit delete_path(model_name: 'player', id: @player.id)
        expect(page.status_code).to eq(200)
      end
    end
  end

  describe 'with an associated record the user may not read' do
    let!(:team) { FactoryBot.create :team, name: 'mine' }
    let(:player) { FactoryBot.create :player, team: FactoryBot.create(:team, name: 'theirs') }

    before do
      RailsAdmin.config do |c|
        c.authorize_with :cancancan do
          ability_class { ReadableTeamAbility }
        end
      end
      RailsAdmin.config Player do
        field :name
        field :team
      end
    end

    it 'saving the edit form keeps the record' do
      visit edit_path(model_name: 'player', id: player.id)
      is_expected.to have_select('Team', options: ['', 'mine', 'theirs'], selected: 'theirs')
      click_button 'Save'
      is_expected.to have_content 'Player successfully updated'
      expect(player.reload.team.name).to eq 'theirs'
    end
  end

  describe 'with rules on associations' do
    let!(:team) { FactoryBot.create :team, name: 'mine' }
    let!(:other_team) { FactoryBot.create :team, name: 'theirs' }
    let!(:own_player) { FactoryBot.create :player, name: 'mine', team: team }
    let!(:foreign_player) { FactoryBot.create :player, name: 'theirs', team: other_team }

    before do
      RailsAdmin.config do |c|
        c.authorize_with :cancancan do
          ability_class { AssociationAbility }
        end
      end
    end

    # has_many and has_one are written at once, so only a transaction takes them back.
    it 'PUT /admin/team/1/edit leaves no has_many assignment written when refused', transactions: true do
      expect do
        put edit_path(model_name: 'team', id: team.id, team: {player_ids: [own_player.id, foreign_player.id]})
      end.to raise_error(CanCan::AccessDenied)
      expect(foreign_player.reload.team_id).to eq other_team.id
    end

    it 'PUT /admin/team/1/edit leaves no has_many assignment written when the record fails to save', transactions: true do
      free_player = FactoryBot.create :player, name: 'mine'
      put edit_path(model_name: 'team', id: team.id, team: {player_ids: [own_player.id, free_player.id], manager: ''})
      expect(response).to have_http_status(:not_acceptable)
      expect(free_player.reload.team_id).to be_nil
    end

    context 'when what is written is outside the transaction' do
      before do
        allow_any_instance_of(RailsAdmin::AbstractModel).to receive(:save) do |_, record, &block|
          block&.call(record)
          record.save
        end
      end

      it 'PUT /admin/team/1/edit tells about a has_many assignment it could not take back' do
        expect do
          put edit_path(model_name: 'team', id: team.id, team: {player_ids: [own_player.id, foreign_player.id]})
        end.to raise_error(RailsAdmin::UnauthorizedWritesLeft, /could not be taken back/)
      end

      it 'PUT /admin/team/1/edit refuses as usual when what was written is allowed' do
        free_player = FactoryBot.create :player, name: 'mine'
        expect do
          put edit_path(model_name: 'team', id: team.id, team: {player_ids: [own_player.id, free_player.id], name: 'theirs'})
        end.to raise_error(CanCan::AccessDenied)
      end
    end

    it 'PUT /admin/team/1/edit writes the has_many assignment allowed' do
      free_player = FactoryBot.create :player, name: 'mine'
      put edit_path(model_name: 'team', id: team.id, team: {player_ids: [own_player.id, free_player.id]})
      expect(response).to have_http_status(:found)
      expect(free_player.reload.team_id).to eq team.id
    end

    it 'PUT /admin/team/1/edit leaves no has_and_belongs_to_many assignment written when refused' do
      foreign_fan = FactoryBot.create :fan, name: 'theirs'
      expect do
        put edit_path(model_name: 'team', id: team.id, team: {fan_ids: [foreign_fan.id]})
      end.to raise_error(CanCan::AccessDenied)
      expect(team.reload.fans).to be_empty
    end

    it 'PUT /admin/player/1/edit leaves no has_one assignment written when refused', transactions: true do
      foreign_draft = FactoryBot.create :draft, college: 'theirs', player: foreign_player
      expect do
        put edit_path(model_name: 'player', id: own_player.id, player: {draft_id: foreign_draft.id})
      end.to raise_error(CanCan::AccessDenied)
      expect(foreign_draft.reload.player_id).to eq foreign_player.id
    end

    it 'PUT /admin/player/1/edit leaves no belongs_to assignment written when refused' do
      expect do
        put edit_path(model_name: 'player', id: own_player.id, player: {team_id: other_team.id})
      end.to raise_error(CanCan::AccessDenied)
      expect(own_player.reload.team_id).to eq team.id
    end

    it 'POST /admin/player/new creates nothing when refused' do
      expect do
        expect do
          post new_path(model_name: 'player', player: {name: 'mine', number: 42, team_id: other_team.id})
        end.to raise_error(CanCan::AccessDenied)
      end.not_to(change { Player.count })
    end
  end
end

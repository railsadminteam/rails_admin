# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'BelongsToAssociation field', type: :request do
  subject { page }

  it 'does not add a related id to the belongs_to create team link' do
    @player = FactoryBot.create :player
    visit edit_path(model_name: 'player', id: @player.id)
    is_expected.to have_selector("a[data-link='/admin/team/new?modal=true']")
  end

  describe 'on create' do
    let!(:draft) { FactoryBot.create :draft }
    let(:team) { FactoryBot.create :team }

    it 'shows selects' do
      visit new_path(model_name: 'player')
      is_expected.to have_selector('select#player_team_id')
    end

    context 'with default_value' do
      before do
        id = team.id
        RailsAdmin.config Player do
          configure :team do
            default_value id
          end
        end
      end

      it 'shows the value as selected' do
        visit new_path(model_name: 'player')
        expect(find('select#player_team_id').value).to eq team.id.to_s
      end
    end
  end

  describe 'on show' do
    before do
      @team   = FactoryBot.create :team
      @player = FactoryBot.create :player, team_id: @team.id
      visit show_path(model_name: 'player', id: @player.id)
    end

    it 'shows associated objects' do
      is_expected.to have_css("a[href='/admin/team/#{@team.id}']")
    end
  end

  context 'when associated_collection_scope leaves out the associated record' do
    let!(:teams) { FactoryBot.create_list :team, 2 }
    let(:player) { FactoryBot.create :player, team: teams[0] }
    before do
      id = teams[0].id
      RailsAdmin.config Player do
        field :name
        field :team do
          associated_collection_scope { proc { |scope| scope.where.not(id: id) } }
        end
      end
    end

    it 'keeps the record on save' do
      visit edit_path(model_name: 'player', id: player.id)
      is_expected.to have_select('Team', selected: teams[0].name)
      click_button 'Save'
      is_expected.to have_content 'Player successfully updated'
      expect(player.reload.team).to eq teams[0]
    end

    it 'keeps the record when the form is shown again after a failed save' do
      visit edit_path(model_name: 'player', id: player.id)
      fill_in 'Name', with: ''
      click_button 'Save'
      is_expected.to have_content 'Player failed to be updated'
      is_expected.to have_select('Team', selected: teams[0].name)
      fill_in 'Name', with: 'Jackie Robinson'
      click_button 'Save'
      is_expected.to have_content 'Player successfully updated'
      expect(player.reload.team).to eq teams[0]
    end

    it 'does not add the record to the options of others' do
      visit new_path(model_name: 'player', player: {team_id: teams[0].id})
      is_expected.to have_select('Team', options: ['', teams[1].name])

      other = FactoryBot.create :player, team: teams[1]
      page.driver.submit :put, edit_path(model_name: 'player', id: other.id), player: {name: '', team_id: teams[0].id}
      is_expected.to have_content 'Player failed to be updated'
      is_expected.to have_select('Team', options: ['', teams[1].name])
    end
  end

  context 'when the scope of the associated model leaves out the associated record' do
    let!(:teams) { FactoryBot.create_list :team, 2 }
    let(:player) { FactoryBot.create :player, team: teams[0] }
    before do
      id = teams[0].id
      RailsAdmin.config Team do
        scope { Team.where.not(id: id) }
      end
      RailsAdmin.config Player do
        field :team
      end
    end

    it 'keeps the record on save' do
      visit edit_path(model_name: 'player', id: player.id)
      click_button 'Save'
      is_expected.to have_content 'Player successfully updated'
      expect(player.reload.team).to eq teams[0]
    end
  end

  context 'with custom primary_key option' do
    let(:users) { FactoryBot.create_list :managing_user, 2 }
    let!(:teams) { [FactoryBot.create(:managed_team, manager: users[0].email), FactoryBot.create(:managed_team)] }
    before do
      RailsAdmin.config.included_models = [ManagedTeam, ManagingUser]
      RailsAdmin.config ManagedTeam do
        field :user
      end
    end

    it 'allows update' do
      visit edit_path(model_name: 'managed_team', id: teams[0].id)
      expect(page).to have_css("select#managed_team_manager option[value=\"#{users[0].email}\"]")
      select("ManagingUser ##{users[1].id}", from: 'User')
      click_button 'Save'
      teams[0].reload
      expect(teams[0].user).to eq users[1]
    end

    context 'when fetching associated objects via xhr' do
      before do
        RailsAdmin.config ManagedTeam do
          field(:user) { associated_collection_cache_all false }
        end
      end

      it 'allows update', js: true do
        visit edit_path(model_name: 'managed_team', id: teams[0].id)
        find('input.ra-filtering-select-input').set('M')
        page.execute_script("document.querySelector('input.ra-filtering-select-input').dispatchEvent(new KeyboardEvent('keydown'))")
        expect(page).to have_selector('ul.ui-autocomplete li.ui-menu-item a', text: "ManagingUser ##{users[1].id}")
        page.execute_script %{[...document.querySelectorAll('ul.ui-autocomplete li.ui-menu-item')].find(e => e.innerText.includes("ManagingUser ##{users[1].id}")).click()}
        click_button 'Save'
        teams[0].reload
        expect(teams[0].user).to eq users[1]
      end
    end
  end

  context 'with composite foreign keys', composite_primary_keys: true do
    let!(:fanship) { FactoryBot.create(:fanship) }
    let(:favorite_player) { FactoryBot.create(:favorite_player) }

    describe 'via default field' do
      it 'allows update' do
        visit edit_path(model_name: 'favorite_player', id: favorite_player.id)
        is_expected.to have_select('Fanship', selected: "Fanship ##{favorite_player.fanship.id}")
        select("Fanship ##{fanship.id}", from: 'Fanship')
        click_button 'Save'
        is_expected.to have_content 'Favorite player successfully updated'
        expect(FavoritePlayer.all.map(&:fanship)).to eq [fanship]
      end

      context 'with invalid key' do
        before do
          allow_any_instance_of(RailsAdmin::Config::Fields::Types::BelongsToAssociation).
            to receive(:collection).and_return([["Fanship ##{fanship.id}", 'invalid']])
        end

        it 'fails to update' do
          visit edit_path(model_name: 'favorite_player', id: favorite_player.id)
          select("Fanship ##{fanship.id}", from: 'Fanship')
          click_button 'Save'
          is_expected.to have_content 'Fanship must exist'
        end
      end
    end

    describe 'via remote-sourced field' do
      before do
        RailsAdmin.config FavoritePlayer do
          field :fanship do
            associated_collection_cache_all false
          end
        end
      end

      it 'allows update', js: true do
        visit edit_path(model_name: 'favorite_player', id: favorite_player.id)
        find('.fanship_field input.ra-filtering-select-input').set(fanship.fan_id)
        page.execute_script("document.querySelector('.fanship_field input.ra-filtering-select-input').dispatchEvent(new KeyboardEvent('keydown'))")
        expect(page).to have_selector('ul.ui-autocomplete li.ui-menu-item a', text: "Fanship ##{fanship.id}")
        page.execute_script %{[...document.querySelectorAll('ul.ui-autocomplete li.ui-menu-item')].find(e => e.innerText.includes("Fanship ##{fanship.id}")).click()}
        click_button 'Save'
        is_expected.to have_content 'Favorite player successfully updated'
        expect(FavoritePlayer.all.map(&:fanship)).to eq [fanship]
      end
    end

    describe 'via nested field' do
      it 'allows update' do
        visit edit_path(model_name: 'nested_favorite_player', id: favorite_player.id)
        fill_in 'Since', with: '2020-01-23'
        click_button 'Save'
        is_expected.to have_content 'Nested favorite player successfully updated'
        expect(favorite_player.reload.fanship.since).to eq Date.new(2020, 1, 23)
      end
    end
  end
end

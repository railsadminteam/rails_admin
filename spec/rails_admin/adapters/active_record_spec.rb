# frozen_string_literal: true

require 'spec_helper'
require 'timecop'

RSpec.describe 'RailsAdmin::Adapters::ActiveRecord', active_record: true do
  it_behaves_like 'a RailsAdmin adapter' do
    let(:adapter_record_type) { ActiveRecord::Base }
    let(:adapter_property_type) { RailsAdmin::Adapters::ActiveRecord::Property }
    let(:adapter_association_type) { RailsAdmin::Adapters::ActiveRecord::Association }
    let(:adapter_missing_id) { 'abc' }
  end

  let(:activerecord_config) do
    if ::ActiveRecord::Base.respond_to? :connection_db_config
      ::ActiveRecord::Base.connection_db_config.configuration_hash
    else
      ::ActiveRecord::Base.connection_config
    end
  end
  let(:like) do
    if %w[postgresql postgis].include? activerecord_config[:adapter]
      '(field ILIKE ?)'
    else
      '(LOWER(field) LIKE ?)'
    end
  end
  let(:not_like) do
    if %w[postgresql postgis].include? activerecord_config[:adapter]
      '(field NOT ILIKE ?)'
    else
      '(LOWER(field) NOT LIKE ?)'
    end
  end

  def column(name)
    abstract_model.search_column(RailsAdmin::Criteria::Path[name])
  end

  def predicates_for(scope)
    scope.where_clause.instance_variable_get(:@predicates)
    #          .map do |predicate|
    #       if predicate.is_a? Arel::Nodes::BoundSqlLiteral
    #         binds = predicate.positional_binds
    #         predicate.sql_with_placeholders.delete_prefix('(').delete_suffix(')').gsub('?') do |_|
    #           bind = binds.shift
    #           case bind
    #           when Date
    #             "'#{bind.to_fs(:db)}'"
    #           when DateTime, Time
    #             "'#{bind.to_fs(:db)}'"
    #           else
    #             p bind
    #             bind.to_s
    #           end
    #         end
    #       else
    #         predicate
    #       end
    #          end
  end

  describe '#associations' do
    it 'returns Association class' do
      expect(RailsAdmin::AbstractModel.new(Player).associations.first).
        to be_a_kind_of RailsAdmin::Adapters::ActiveRecord::Association
    end
  end

  describe '#properties' do
    it 'returns Property class' do
      expect(RailsAdmin::AbstractModel.new(Player).properties.first).
        to be_a_kind_of RailsAdmin::Adapters::ActiveRecord::Property
    end
  end

  describe '#base_class' do
    it 'returns inheritance base class' do
      expect(RailsAdmin::AbstractModel.new(Hardball).base_class).to eq Ball
    end
  end

  # Behavior shared with the other adapters lives in 'a RailsAdmin adapter'
  # (spec/shared_examples/shared_examples_for_adapters.rb). Only what is specific
  # to ActiveRecord stays here.
  describe 'data access methods' do
    let(:abstract_model) { RailsAdmin::AbstractModel.new('Player') }
    let!(:players) do
      FactoryBot.create_list(:player, 3) + [
        # Multibyte players
        FactoryBot.create(:player, name: 'Антоха'),
        FactoryBot.create(:player, name: 'Петруха'),
      ]
    end

    # Mongoid provides no GlobalID support, so this cannot be part of the shared
    # contract. Regression test for the removal of the AbstractObject proxy (#2847).
    it '#get returns an object that can be passed to ActiveJob' do
      expect { NullJob.perform_later(abstract_model.get(players.first.id)) }.not_to raise_error
    end

    describe '#count' do
      context 'when default-scoped with select' do
        before do
          class PlayerWithDefaultScope < Player
            self.table_name = 'players'
            default_scope { select(:id, :name) }
          end
        end
        let(:abstract_model) { RailsAdmin::AbstractModel.new('PlayerWithDefaultScope') }

        it 'does not break' do
          expect(abstract_model.count).to eq(players.count)
        end
      end
    end

    describe '#all' do
      it 'supports eager loading' do
        expect(abstract_model.all(include: :team).includes_values).to eq([:team])
      end

      it 'supports retrieval by bulk_ids with composite primary keys', composite_primary_keys: true do
        expect(RailsAdmin::AbstractModel.new(Fanship).all(
          bulk_ids: %w[1_2 3_4],
        ).to_sql.tr('`', '"')).to include 'WHERE ("fans_teams"."fan_id" = 1 AND "fans_teams"."team_id" = 2 OR "fans_teams"."fan_id" = 3 AND "fans_teams"."team_id" = 4)'
      end

      # Multiple columns, table-qualified hashes and rejection of invalid values
      # are ActiveRecord-only input formats.
      it 'supports ordering by multiple columns' do
        expect(abstract_model.all(sort: %w[id name], sort_reverse: true).to_sql.tr('`', '"')).to include('ORDER BY "players"."id" ASC, "players"."name" ASC')
        expect(abstract_model.all(include: :team, sort: {players: :name, teams: :name}, sort_reverse: true).to_sql.tr('`', '"')).to include('ORDER BY "players"."name" ASC, "teams"."name" ASC')
        expect { abstract_model.all(sort: 1, sort_reverse: true) }.to raise_error ArgumentError, /Unsupported/
      end

      it 'supports multibyte querying' do
        unless activerecord_config[:adapter] == 'sqlite3'
          results = abstract_model.all(query: players[4].name)
          expect(results).to eq(players[4, 1])
        end
      end

      it 'leaves out a column the queried term could never fit' do
        player = FactoryBot.create(:player, name: '6121234567')
        expect(abstract_model.all(query: '6121234567')).to eq [player]
      end
    end

    # The shared suite asks only that records come out in order; how the batches
    # are fetched to get there is ActiveRecord's own business.
    describe '#each_record' do
      def queries_during(&block)
        queries = []
        callback = ->(*, payload) { queries << payload[:sql].tr('`', '"') unless payload[:name] == 'SCHEMA' }
        ActiveSupport::Notifications.subscribed(callback, 'sql.active_record', &block)
        queries
      end

      before { stub_const('RailsAdmin::Adapters::ActiveRecord::Repository::BATCH_SIZE', 2) }

      it 'walks a sort by the primary key in keyset batches, with no offset' do
        scope = abstract_model.all(sort: abstract_model.primary_key)
        records = nil
        queries = queries_during { records = abstract_model.each_record(scope).to_a }

        expect(records).to eq scope.to_a
        expect(queries.size).to be > 1
        expect(queries.grep(/OFFSET/)).to be_empty
      end

      # Rows that sort equal are otherwise free to come back in a different order
      # for each batch, and an export stitched together from those batches can
      # repeat one row and miss another.
      it 'breaks ties by the primary key when sorting by anything else' do
        Player.update_all(name: 'same')
        scope = abstract_model.all(sort: RailsAdmin::Criteria::Path[:name])
        records = nil
        queries = queries_during { records = abstract_model.each_record(scope).to_a }

        expect(records.collect(&:id)).to match_array players.collect(&:id)
        expect(queries.first).to match(/ORDER BY "players"\."name" desc, "players"\."id"/)
        expect(queries.grep(/OFFSET/)).not_to be_empty
      end

      it 'keeps a limit the scope already has' do
        scope = abstract_model.all(sort: RailsAdmin::Criteria::Path[:name], limit: 3)

        expect(abstract_model.each_record(scope).to_a).to eq scope.to_a
      end

      it 'follows a sort by a composite primary key, either way', composite_primary_keys: true do
        5.times { FactoryBot.create :fanship }
        fanships = RailsAdmin::AbstractModel.new('Fanship')

        [false, true].each do |sort_reverse|
          scope = fanships.all(sort: fanships.primary_key, sort_reverse: sort_reverse)
          expect(fanships.each_record(scope).to_a).to eq scope.to_a
        end
      end

      it 'walks a scope with no order the way find_each does' do
        expect(abstract_model.each_record(Player.all).to_a).to match_array players
      end
    end
  end

  describe '#sort_expression' do
    let(:abstract_model) { RailsAdmin::AbstractModel.new('Player') }

    it 'quotes the table and column names of a local attribute' do
      expect(abstract_model.sort_expression(RailsAdmin::Criteria::Path[:name])).
        to match(/^["`]players["`]\.["`]name["`]$/)
    end

    it 'quotes the table and column names of an associated attribute' do
      expect(abstract_model.sort_expression(RailsAdmin::Criteria::Path[:team, :name])).
        to match(/^["`]teams["`]\.["`]name["`]$/)
    end

    it 'uses the quoting style of the connection' do
      adapter =
        if ::ActiveRecord::Base.respond_to?(:connection_db_config)
          ::ActiveRecord::Base.connection_db_config.configuration_hash[:adapter]
        else
          ::ActiveRecord::Base.connection_config[:adapter]
        end
      expected = adapter == 'mysql2' ? '`teams`.`name`' : '"teams"."name"'
      expect(abstract_model.sort_expression(RailsAdmin::Criteria::Path[:team, :name])).to eq expected
    end

    it 'hands table-qualified strings through untouched' do
      expect(abstract_model.sort_expression('teams.name')).to eq 'teams.name'
    end

    it 'rejects a path through an unknown association' do
      expect { abstract_model.sort_expression(RailsAdmin::Criteria::Path[:nonexistent, :name]) }.
        to raise_error ArgumentError, /Unknown association/
    end

    it 'sorts by a table name including a schema' do
      quoted_table_name = Player.connection.quote_table_name('league.players')
      allow(Player).to receive(:quoted_table_name).and_return(quoted_table_name)
      expect(abstract_model.all(sort: RailsAdmin::Criteria::Path[:name]).to_sql).
        to end_with "ORDER BY #{quoted_table_name}.#{Player.connection.quote_column_name('name')} desc"
    end
  end

  describe '#search_column' do
    let(:abstract_model) { RailsAdmin::AbstractModel.new('Team') }

    it 'quotes the table and column names of a local attribute' do
      expect(abstract_model.search_column(RailsAdmin::Criteria::Path[:name])).
        to match(/^["`]teams["`]\.["`]name["`]$/)
    end

    it 'quotes the table and column names of an associated attribute' do
      expect(abstract_model.search_column(RailsAdmin::Criteria::Path[:division, :name])).
        to match(/^["`]divisions["`]\.["`]name["`]$/)
    end

    it 'hands table-qualified strings through untouched' do
      expect(abstract_model.search_column('leagues.name')).to eq 'leagues.name'
    end
  end

  describe '#search_table' do
    let!(:repository) { RailsAdmin::AbstractModel.new('Team').repository }

    it 'returns the unquoted name of the table a path leads to' do
      expect(repository.search_table(RailsAdmin::Criteria::Path[:name])).to eq 'teams'
      expect(repository.search_table(RailsAdmin::Criteria::Path[:division, :name])).to eq 'divisions'
    end

    it 'keeps the schema in the table name' do
      allow(Team).to receive(:table_name).and_return('league.teams')
      expect(repository.search_table(RailsAdmin::Criteria::Path[:name])).to eq 'league.teams'
    end

    it 'reads the table out of a table-qualified string' do
      expect(repository.search_table('leagues.name')).to eq 'leagues'
      expect(repository.search_table('name')).to be_nil
    end
  end

  describe '#query_scope' do
    let(:abstract_model) { RailsAdmin::AbstractModel.new('Team') }
    let!(:teams) do
      [{}, {name: 'somewhere foos'}, {manager: 'foo junior'}].
        collect { |h| FactoryBot.create :team, h }
    end

    it 'makes correct query' do
      expect(abstract_model.all(query: 'foo')).to match_array teams[1..2]
    end

    context "when field's searchable_columns is empty" do
      before do
        RailsAdmin.config do |c|
          c.model Team do
            field :players
          end
        end
      end

      it 'does not break' do
        expect { abstract_model.all(query: 'foo') }.not_to raise_error
      end
    end

    context 'when parsing is not idempotent' do
      before do
        RailsAdmin.config do |c|
          c.model Team do
            field :name do
              def parse_value(value)
                "#{value}s"
              end
            end
          end
        end
      end

      it 'parses value only once' do
        expect(abstract_model.all(query: 'foo')).to match_array teams[1]
      end
    end
  end

  describe '#filter_scope' do
    let(:abstract_model) { RailsAdmin::AbstractModel.new('Team') }

    let!(:division) { FactoryBot.create :division, name: 'bar division' }
    let!(:teams) do
      [{}, {division: division}, {name: 'somewhere foos', division: division}, {name: 'nowhere foos'}].
        collect { |h| FactoryBot.create :team, h }
    end

    context 'without configuration' do
      before do
        allow(Rails.configuration).to receive(:database_configuration) { nil }
      end

      after do
        allow(Rails.configuration).to receive(:database_configuration).and_call_original
      end

      it 'does not raise error' do
        expect { abstract_model.all(filters: {'name' => {'0000' => {o: 'like', v: 'foo'}}}) }.to_not raise_error
      end
    end

    it 'makes correct query' do
      expect(abstract_model.all(filters: {'name' => {'0000' => {o: 'like', v: 'foo'}}, 'division' => {'0001' => {o: 'like', v: 'bar'}}}, include: :division)).to eq([teams[2]])
    end

    context 'when parsing is not idempotent' do
      before do
        RailsAdmin.config do |c|
          c.model Team do
            field :name do
              def parse_value(value)
                "some#{value}"
              end
            end
          end
        end
      end

      it 'parses value only once' do
        expect(abstract_model.all(filters: {'name' => {'0000' => {o: 'like', v: 'where'}}})).to match_array teams[2]
      end
    end

    context 'when a default_search_operator is set' do
      before do
        RailsAdmin.config do |c|
          c.default_search_operator = 'starts_with'
        end
      end

      it 'only matches on prefix' do
        # Specified operator is honored and matches
        expect(abstract_model.all(filters: {'name' => {'0000' => {o: 'like', v: 'where'}}})).to match_array teams[2..3]

        # No operator falls back to the default_search_operator(starts_with) and doesn't match NON-PREFIX
        expect(abstract_model.all(filters: {'name' => {'0000' => {v: 'where'}}})).to be_empty

        # No operator falls back to the default_search_operator(starts_with) and doesn't match NON-PREFIX
        expect(abstract_model.all(filters: {'name' => {'0000' => {v: 'somewhere'}}})).to match_array teams[2]
      end
    end
  end

  describe '#build_statement' do
    let(:abstract_model) { RailsAdmin::AbstractModel.new('FieldTest') }

    def build_statement(type, value, operator)
      abstract_model.repository.send(:build_statement, :field, type, value, operator)
    end

    it "ignores '_discard' operator or value" do
      [['_discard', ''], ['', '_discard']].each do |value, operator|
        expect(build_statement(:string, value, operator)).to be_nil
      end
    end

    it "strips '_discard' from array values" do
      expect(build_statement(:enum, ['_discard'], nil)).to be_nil
      expect(build_statement(:enum, %w[_discard foo bar], nil)).to eq(['(field IN (?))', %w[foo bar]])
    end

    describe 'string type queries' do
      it 'supports string type query' do
        expect(build_statement(:string, '', nil)).to be_nil
        expect(build_statement(:string, 'foo', 'was')).to be_nil
        expect(build_statement(:string, 'foo', 'default')).to eq([like, '%foo%'])
        expect(build_statement(:string, 'foo', 'like')).to eq([like, '%foo%'])
        expect(build_statement(:string, 'foo', 'not_like')).to eq([not_like, '%foo%'])
        expect(build_statement(:string, 'foo', 'starts_with')).to eq([like, 'foo%'])
        expect(build_statement(:string, 'foo', 'ends_with')).to eq([like, '%foo'])
        expect(build_statement(:string, 'foo', 'is')).to eq(['(field = ?)', 'foo'])
      end

      it 'performs case-insensitive searches' do
        unless %w[postgresql postgis].include?(activerecord_config[:adapter])
          expect(build_statement(:string, 'foo', 'default')).to eq([like, '%foo%'])
          expect(build_statement(:string, 'FOO', 'default')).to eq([like, '%foo%'])
        end
      end

      it 'chooses like statement in per-model basis' do
        allow(FieldTest.connection).to receive(:adapter_name).and_return('postgresql')
        expect(build_statement(:string, 'foo', 'default')).to eq(['(field ILIKE ?)', '%foo%'])
        allow(FieldTest.connection).to receive(:adapter_name).and_return('sqlite3')
        expect(build_statement(:string, 'foo', 'default')).to eq(['(LOWER(field) LIKE ?)', '%foo%'])
      end

      # Where the comparison is LOWER(), the term is lowered in Ruby to match.
      it 'lowers a multibyte term' do
        allow(FieldTest.connection).to receive(:adapter_name).and_return('sqlite3')
        expect(build_statement(:string, 'ÄÖÜ', 'default')).to eq(['(LOWER(field) LIKE ?)', '%äöü%'])
      end

      it "supports '_blank' operator" do
        [['_blank', ''], ['', '_blank']].each do |value, operator|
          expect(build_statement(:string, value, operator)).to eq(["(field IS NULL OR field = '')"])
        end
      end

      it "supports '_present' operator" do
        [['_present', ''], ['', '_present']].each do |value, operator|
          expect(build_statement(:string, value, operator)).to eq(["(field IS NOT NULL AND field != '')"])
        end
      end

      it "supports '_null' operator" do
        [['_null', ''], ['', '_null']].each do |value, operator|
          expect(build_statement(:string, value, operator)).to eq(['(field IS NULL)'])
        end
      end

      it "supports '_not_null' operator" do
        [['_not_null', ''], ['', '_not_null']].each do |value, operator|
          expect(build_statement(:string, value, operator)).to eq(['(field IS NOT NULL)'])
        end
      end

      it "supports '_empty' operator" do
        [['_empty', ''], ['', '_empty']].each do |value, operator|
          expect(build_statement(:string, value, operator)).to eq(["(field = '')"])
        end
      end

      it "supports '_not_empty' operator" do
        [['_not_empty', ''], ['', '_not_empty']].each do |value, operator|
          expect(build_statement(:string, value, operator)).to eq(["(field != '')"])
        end
      end
    end

    describe 'boolean type queries' do
      it 'supports boolean type query' do
        %w[false f 0].each do |value|
          expect(build_statement(:boolean, value, nil)).to eq(['(field IS NULL OR field = ?)', false])
        end
        %w[true t 1].each do |value|
          expect(build_statement(:boolean, value, nil)).to eq(['(field = ?)', true])
        end
        expect(build_statement(:boolean, 'word', nil)).to be_nil
      end

      it "supports '_blank' operator" do
        [['_blank', ''], ['', '_blank']].each do |value, operator|
          expect(build_statement(:boolean, value, operator)).to eq(['(field IS NULL)'])
        end
      end

      it "supports '_present' operator" do
        [['_present', ''], ['', '_present']].each do |value, operator|
          expect(build_statement(:boolean, value, operator)).to eq(['(field IS NOT NULL)'])
        end
      end

      it "supports '_null' operator" do
        [['_null', ''], ['', '_null']].each do |value, operator|
          expect(build_statement(:boolean, value, operator)).to eq(['(field IS NULL)'])
        end
      end

      it "supports '_not_null' operator" do
        [['_not_null', ''], ['', '_not_null']].each do |value, operator|
          expect(build_statement(:boolean, value, operator)).to eq(['(field IS NOT NULL)'])
        end
      end

      it "supports '_empty' operator" do
        [['_empty', ''], ['', '_empty']].each do |value, operator|
          expect(build_statement(:boolean, value, operator)).to eq(['(field IS NULL)'])
        end
      end

      it "supports '_not_empty' operator" do
        [['_not_empty', ''], ['', '_not_empty']].each do |value, operator|
          expect(build_statement(:boolean, value, operator)).to eq(['(field IS NOT NULL)'])
        end
      end
    end

    describe 'numeric type queries' do
      it 'supports integer type query' do
        expect(build_statement(:integer, '1', nil)).to eq(['(field = ?)', 1])
        expect(build_statement(:integer, 'word', nil)).to be_nil
        expect(build_statement(:integer, '1', 'default')).to eq(['(field = ?)', 1])
        expect(build_statement(:integer, 'word', 'default')).to be_nil
        expect(build_statement(:integer, '1', 'between')).to eq(['(field = ?)', 1])
        expect(build_statement(:integer, 'word', 'between')).to be_nil
        expect(build_statement(:integer, ['6', '', ''], 'default')).to eq(['(field = ?)', 6])
        expect(build_statement(:integer, ['7', '10', ''], 'default')).to eq(['(field = ?)', 7])
        expect(build_statement(:integer, ['8', '', '20'], 'default')).to eq(['(field = ?)', 8])
        expect(build_statement(:integer, %w[9 10 20], 'default')).to eq(['(field = ?)', 9])
      end

      it 'supports integer type range query' do
        expect(build_statement(:integer, ['', '', ''], 'between')).to be_nil
        expect(build_statement(:integer, ['2', '', ''], 'between')).to be_nil
        expect(build_statement(:integer, ['', '3', ''], 'between')).to eq(['(field >= ?)', 3])
        expect(build_statement(:integer, ['', '', '5'], 'between')).to eq(['(field <= ?)', 5])
        expect(build_statement(:integer, ['', '10', '20'], 'between')).to eq(['(field BETWEEN ? AND ?)', 10, 20])
        expect(build_statement(:integer, %w[15 10 20], 'between')).to eq(['(field BETWEEN ? AND ?)', 10, 20])
        expect(build_statement(:integer, ['', 'word1', ''], 'between')).to be_nil
        expect(build_statement(:integer, ['', '', 'word2'], 'between')).to be_nil
        expect(build_statement(:integer, ['', 'word3', 'word4'], 'between')).to be_nil
      end

      it 'supports both decimal and float type queries' do
        expect(build_statement(:decimal, '1.1', nil)).to eq(['(field = ?)', 1.1])
        expect(build_statement(:decimal, 'word', nil)).to be_nil
        expect(build_statement(:decimal, '1.1', 'default')).to eq(['(field = ?)', 1.1])
        expect(build_statement(:decimal, 'word', 'default')).to be_nil
        expect(build_statement(:decimal, '1.1', 'between')).to eq(['(field = ?)', 1.1])
        expect(build_statement(:decimal, 'word', 'between')).to be_nil
        expect(build_statement(:decimal, ['6.1', '', ''], 'default')).to eq(['(field = ?)', 6.1])
        expect(build_statement(:decimal, ['7.1', '10.1', ''], 'default')).to eq(['(field = ?)', 7.1])
        expect(build_statement(:decimal, ['8.1', '', '20.1'], 'default')).to eq(['(field = ?)', 8.1])
        expect(build_statement(:decimal, ['9.1', '10.1', '20.1'], 'default')).to eq(['(field = ?)', 9.1])
        expect(build_statement(:decimal, ['', '', ''], 'between')).to be_nil
        expect(build_statement(:decimal, ['2.1', '', ''], 'between')).to be_nil
        expect(build_statement(:decimal, ['', '3.1', ''], 'between')).to eq(['(field >= ?)', 3.1])
        expect(build_statement(:decimal, ['', '', '5.1'], 'between')).to eq(['(field <= ?)', 5.1])
        expect(build_statement(:decimal, ['', '10.1', '20.1'], 'between')).to eq(['(field BETWEEN ? AND ?)', 10.1, 20.1])
        expect(build_statement(:decimal, ['15.1', '10.1', '20.1'], 'between')).to eq(['(field BETWEEN ? AND ?)', 10.1, 20.1])
        expect(build_statement(:decimal, ['', 'word1', ''], 'between')).to be_nil
        expect(build_statement(:decimal, ['', '', 'word2'], 'between')).to be_nil
        expect(build_statement(:decimal, ['', 'word3', 'word4'], 'between')).to be_nil

        expect(build_statement(:float, '1.1', nil)).to eq(['(field = ?)', 1.1])
        expect(build_statement(:float, 'word', nil)).to be_nil
        expect(build_statement(:float, '1.1', 'default')).to eq(['(field = ?)', 1.1])
        expect(build_statement(:float, 'word', 'default')).to be_nil
        expect(build_statement(:float, '1.1', 'between')).to eq(['(field = ?)', 1.1])
        expect(build_statement(:float, 'word', 'between')).to be_nil
        expect(build_statement(:float, ['6.1', '', ''], 'default')).to eq(['(field = ?)', 6.1])
        expect(build_statement(:float, ['7.1', '10.1', ''], 'default')).to eq(['(field = ?)', 7.1])
        expect(build_statement(:float, ['8.1', '', '20.1'], 'default')).to eq(['(field = ?)', 8.1])
        expect(build_statement(:float, ['9.1', '10.1', '20.1'], 'default')).to eq(['(field = ?)', 9.1])
        expect(build_statement(:float, ['', '', ''], 'between')).to be_nil
        expect(build_statement(:float, ['2.1', '', ''], 'between')).to be_nil
        expect(build_statement(:float, ['', '3.1', ''], 'between')).to eq(['(field >= ?)', 3.1])
        expect(build_statement(:float, ['', '', '5.1'], 'between')).to eq(['(field <= ?)', 5.1])
        expect(build_statement(:float, ['', '10.1', '20.1'], 'between')).to eq(['(field BETWEEN ? AND ?)', 10.1, 20.1])
        expect(build_statement(:float, ['15.1', '10.1', '20.1'], 'between')).to eq(['(field BETWEEN ? AND ?)', 10.1, 20.1])
        expect(build_statement(:float, ['', 'word1', ''], 'between')).to be_nil
        expect(build_statement(:float, ['', '', 'word2'], 'between')).to be_nil
        expect(build_statement(:float, ['', 'word3', 'word4'], 'between')).to be_nil
      end

      it 'supports decimal and float values written with trailing zeros' do
        expect(build_statement(:decimal, '19.90', nil)).to eq(['(field = ?)', 19.9])
        expect(build_statement(:float, '2.50', 'default')).to eq(['(field = ?)', 2.5])
        expect(build_statement(:decimal, ['', '1.50', '10.00'], 'between')).to eq(['(field BETWEEN ? AND ?)', 1.5, 10.0])
      end

      it 'supports numeric values written with a sign or leading zeros' do
        expect(build_statement(:integer, '+5', nil)).to eq(['(field = ?)', 5])
        expect(build_statement(:integer, '007', nil)).to eq(['(field = ?)', 7])
        expect(build_statement(:float, '-0.50', nil)).to eq(['(field = ?)', -0.5])
      end

      it 'ignores numeric values in notations other than plain decimal' do
        %w[0x1A 1_000 1e5 .5 5. Infinity].each do |value|
          expect(build_statement(:float, value, nil)).to be_nil
        end
      end

      it "supports '_blank' operator" do
        [['_blank', ''], ['', '_blank']].each do |value, operator|
          aggregate_failures do
            expect(build_statement(:integer, value, operator)).to eq(['(field IS NULL)'])
            expect(build_statement(:decimal, value, operator)).to eq(['(field IS NULL)'])
            expect(build_statement(:float, value, operator)).to eq(['(field IS NULL)'])
          end
        end
      end

      it "supports '_present' operator" do
        [['_present', ''], ['', '_present']].each do |value, operator|
          aggregate_failures do
            expect(build_statement(:integer, value, operator)).to eq(['(field IS NOT NULL)'])
            expect(build_statement(:decimal, value, operator)).to eq(['(field IS NOT NULL)'])
            expect(build_statement(:float, value, operator)).to eq(['(field IS NOT NULL)'])
          end
        end
      end

      it "supports '_null' operator" do
        [['_null', ''], ['', '_null']].each do |value, operator|
          aggregate_failures do
            expect(build_statement(:integer, value, operator)).to eq(['(field IS NULL)'])
            expect(build_statement(:decimal, value, operator)).to eq(['(field IS NULL)'])
            expect(build_statement(:float, value, operator)).to eq(['(field IS NULL)'])
          end
        end
      end

      it "supports '_not_null' operator" do
        [['_not_null', ''], ['', '_not_null']].each do |value, operator|
          aggregate_failures do
            expect(build_statement(:integer, value, operator)).to eq(['(field IS NOT NULL)'])
            expect(build_statement(:decimal, value, operator)).to eq(['(field IS NOT NULL)'])
            expect(build_statement(:float, value, operator)).to eq(['(field IS NOT NULL)'])
          end
        end
      end

      it "supports '_empty' operator" do
        [['_empty', ''], ['', '_empty']].each do |value, operator|
          aggregate_failures do
            expect(build_statement(:integer, value, operator)).to eq(['(field IS NULL)'])
            expect(build_statement(:decimal, value, operator)).to eq(['(field IS NULL)'])
            expect(build_statement(:float, value, operator)).to eq(['(field IS NULL)'])
          end
        end
      end

      it "supports '_not_empty' operator" do
        [['_not_empty', ''], ['', '_not_empty']].each do |value, operator|
          aggregate_failures do
            expect(build_statement(:integer, value, operator)).to eq(['(field IS NOT NULL)'])
            expect(build_statement(:decimal, value, operator)).to eq(['(field IS NOT NULL)'])
            expect(build_statement(:float, value, operator)).to eq(['(field IS NOT NULL)'])
          end
        end
      end
    end

    describe 'date/time type queries' do
      let(:scope) { FieldTest.all }

      it 'supports date type query' do
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'date_field' => {'1' => {v: ['', '2012-02-01', '2012-03-01'], o: 'between'}}))).to eq(predicates_for(scope.where("(#{column(:date_field)} BETWEEN ? AND ?)", Date.new(2012, 2, 1), Date.new(2012, 3, 1))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'date_field' => {'1' => {v: ['', '2012-03-01', ''], o: 'between'}}))).to eq(predicates_for(scope.where("(#{column(:date_field)} >= ?)", Date.new(2012, 3, 1))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'date_field' => {'1' => {v: ['', '', '2012-02-01'], o: 'between'}}))).to eq(predicates_for(scope.where("(#{column(:date_field)} <= ?)", Date.new(2012, 2, 1))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'date_field' => {'1' => {v: ['2012-02-01'], o: 'default'}}))).to eq(predicates_for(scope.where("(#{column(:date_field)} = ?)", Date.new(2012, 2, 1))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'date_field' => {'1' => {v: [], o: 'today'}}))).to eq(predicates_for(scope.where("(#{column(:date_field)} = ?)", Date.current)))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'date_field' => {'1' => {v: [], o: 'yesterday'}}))).to eq(predicates_for(scope.where("(#{column(:date_field)} = ?)", Date.yesterday)))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'date_field' => {'1' => {v: [], o: 'this_week'}}))).to eq(predicates_for(scope.where("(#{column(:date_field)} BETWEEN ? AND ?)", Date.current.beginning_of_week, Date.current.end_of_week)))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'date_field' => {'1' => {v: [], o: 'last_week'}}))).to eq(predicates_for(scope.where("(#{column(:date_field)} BETWEEN ? AND ?)", 1.week.ago.to_date.beginning_of_week, 1.week.ago.to_date.end_of_week)))
      end

      it 'supports datetime type query' do
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'datetime_field' => {'1' => {v: ['', '2012-02-01T12:00:00', '2012-03-01T12:00:00'], o: 'between'}}))).to eq(predicates_for(scope.where("(#{column(:datetime_field)} BETWEEN ? AND ?)", Time.utc(2012, 2, 1, 12), Time.utc(2012, 3, 1, 12))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'datetime_field' => {'1' => {v: ['', '2012-03-01T12:00:00', ''], o: 'between'}}))).to eq(predicates_for(scope.where("(#{column(:datetime_field)} >= ?)", Time.utc(2012, 3, 1, 12))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'datetime_field' => {'1' => {v: ['', '', '2012-02-01T12:00:00'], o: 'between'}}))).to eq(predicates_for(scope.where("(#{column(:datetime_field)} <= ?)", Time.utc(2012, 2, 1, 12))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'datetime_field' => {'1' => {v: ['2012-02-01T12:00:00'], o: 'default'}}))).to eq(predicates_for(scope.where("(#{column(:datetime_field)} = ?)", Time.utc(2012, 2, 1, 12))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'datetime_field' => {'1' => {v: [], o: 'today'}}))).to eq(predicates_for(scope.where("(#{column(:datetime_field)} BETWEEN ? AND ?)", Date.current.beginning_of_day, Date.current.end_of_day)))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'datetime_field' => {'1' => {v: [], o: 'yesterday'}}))).to eq(predicates_for(scope.where("(#{column(:datetime_field)} BETWEEN ? AND ?)", Date.yesterday.beginning_of_day, Date.yesterday.end_of_day)))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'datetime_field' => {'1' => {v: [], o: 'this_week'}}))).to eq(predicates_for(scope.where("(#{column(:datetime_field)} BETWEEN ? AND ?)", Date.current.beginning_of_week.beginning_of_day, Date.current.end_of_week.end_of_day)))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'datetime_field' => {'1' => {v: [], o: 'last_week'}}))).to eq(predicates_for(scope.where("(#{column(:datetime_field)} BETWEEN ? AND ?)", 1.week.ago.beginning_of_week, 1.week.ago.end_of_week)))
      end

      it 'supports time type query' do
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'time_field' => {'1' => {v: ['', '2000-01-01T12:00:00', '2000-01-01T14:00:00'], o: 'between'}}))).to eq(predicates_for(scope.where("(#{column(:time_field)} BETWEEN ? AND ?)", Time.utc(2000, 1, 1, 12), Time.utc(2000, 1, 1, 14))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'time_field' => {'1' => {v: ['', '2000-01-01T14:00:00', ''], o: 'between'}}))).to eq(predicates_for(scope.where("(#{column(:time_field)} >= ?)", Time.utc(2000, 1, 1, 14))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'time_field' => {'1' => {v: ['', '', '2000-01-01T12:00:00'], o: 'between'}}))).to eq(predicates_for(scope.where("(#{column(:time_field)} <= ?)", Time.utc(2000, 1, 1, 12))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'time_field' => {'1' => {v: ['2000-01-01T12:00:00'], o: 'default'}}))).to eq(predicates_for(scope.where("(#{column(:time_field)} = ?)", Time.utc(2000, 1, 1, 12))))
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'time_field' => {'1' => {v: ['2021-02-03T12:00:00'], o: 'default'}}))).to eq(predicates_for(scope.where("(#{column(:time_field)} = ?)", Time.utc(2000, 1, 1, 12))))
      end
    end

    it 'supports enum type query' do
      expect(build_statement(:enum, '1', nil)).to eq(['(field IN (?))', ['1']])
    end

    it "supports '_blank' and '_present' operators on an enum without comparing it against ''" do
      [['_blank', ''], ['', '_blank']].each do |value, operator|
        expect(build_statement(:enum, value, operator)).to eq(['(field IS NULL)'])
      end
      [['_present', ''], ['', '_present']].each do |value, operator|
        expect(build_statement(:enum, value, operator)).to eq(['(field IS NOT NULL)'])
      end
    end

    describe 'with ActiveRecord native enum' do
      let(:scope) { FieldTest.all }

      it 'supports integer enum type query' do
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'integer_enum_field' => {'1' => {v: 2, o: 'default'}}))).to eq(predicates_for(scope.where("(#{column(:integer_enum_field)} IN (?))", [2])))
      end

      it 'supports string enum type query' do
        expect(predicates_for(abstract_model.repository.send(:filter_scope, scope, 'string_enum_field' => {'1' => {v: 'm', o: 'default'}}))).to eq(predicates_for(scope.where("(#{column(:string_enum_field)} IN (?))", ['m'])))
      end
    end

    describe 'uuid type queries' do
      it 'supports uuid type query' do
        uuid = SecureRandom.uuid
        expect(build_statement(:uuid, uuid, nil)).to eq(['(field = ?)', uuid])
      end

      it 'supports uuid type query in upper case' do
        uuid = SecureRandom.uuid.upcase
        expect(build_statement(:uuid, uuid, nil)).to eq(['(field = ?)', uuid])
      end

      it "supports '_blank' operator" do
        [['_blank', ''], ['', '_blank']].each do |value, operator|
          expect(build_statement(:uuid, value, operator)).to eq(['(field IS NULL)'])
        end
      end

      it "supports '_present' operator" do
        [['_present', ''], ['', '_present']].each do |value, operator|
          expect(build_statement(:uuid, value, operator)).to eq(['(field IS NOT NULL)'])
        end
      end

      it "supports '_null' operator" do
        [['_null', ''], ['', '_null']].each do |value, operator|
          expect(build_statement(:uuid, value, operator)).to eq(['(field IS NULL)'])
        end
      end

      it "supports '_not_null' operator" do
        [['_not_null', ''], ['', '_not_null']].each do |value, operator|
          expect(build_statement(:uuid, value, operator)).to eq(['(field IS NOT NULL)'])
        end
      end

      it "supports '_empty' operator" do
        [['_empty', ''], ['', '_empty']].each do |value, operator|
          expect(build_statement(:uuid, value, operator)).to eq(['(field IS NULL)'])
        end
      end

      it "supports '_not_empty' operator" do
        [['_not_empty', ''], ['', '_not_empty']].each do |value, operator|
          expect(build_statement(:uuid, value, operator)).to eq(['(field IS NOT NULL)'])
        end
      end
    end
  end

  describe 'model attribute method' do
    let(:abstract_model) { RailsAdmin::AbstractModel.new('Player') }

    it '#scoped returns relation object' do
      expect(abstract_model.scoped).to be_a_kind_of(ActiveRecord::Relation)
    end

    it '#table_name works' do
      expect(abstract_model.table_name).to eq('players')
    end
  end
end

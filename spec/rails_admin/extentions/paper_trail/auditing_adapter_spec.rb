# frozen_string_literal: true

require 'spec_helper'

RSpec.describe RailsAdmin::Extensions::PaperTrail::AuditingAdapter, active_record: true do
  let(:controller) { double(set_paper_trail_whodunnit: nil) }

  describe '#initialize' do
    it 'accepts the user and version classes as arguments' do
      adapter = described_class.new(controller, User::Confirmed, Trail)
      expect(adapter.user_class).to eq User::Confirmed
      expect(adapter.version_class).to eq Trail
    end

    it 'supports block DSL' do
      adapter = described_class.new(controller) do
        user_class User::Confirmed
        version_class Trail
        sort_by(created_at: :asc)
      end
      expect(adapter.user_class).to eq User::Confirmed
      expect(adapter.version_class).to eq Trail
      expect(adapter.sort_by).to eq({created_at: :asc})
    end
  end

  describe '#listing_for_model' do
    subject { RailsAdmin::Extensions::PaperTrail::AuditingAdapter.new(nil) }
    let(:model) { RailsAdmin::AbstractModel.new(PaperTrailTest) }

    it 'uses the given sort order' do
      expect_any_instance_of(ActiveRecord::Relation).to receive(:reorder).with(whodunnit: :asc).and_call_original
      subject.listing_for_model model, nil, :username, false, true, nil, 20
    end

    it 'uses the default order when sort is not given' do
      expect_any_instance_of(ActiveRecord::Relation).to receive(:reorder).with(id: :desc).and_call_original
      subject.listing_for_model model, nil, false, false, true, nil, 20
    end
  end

  describe '#listing_for_objects' do
    subject { RailsAdmin::Extensions::PaperTrail::AuditingAdapter.new(nil) }
    let(:model) { RailsAdmin::AbstractModel.new(PaperTrailTest) }
    let!(:mine) { with_versioning { PaperTrailTest.create!(name: 'mine') } }
    let!(:theirs) { with_versioning { PaperTrailTest.create!(name: 'theirs') } }
    let!(:destroyed_id) { with_versioning { PaperTrailTest.create!(name: 'gone').tap(&:destroy!).id } }

    def items(objects)
      subject.listing_for_objects(model, objects, nil, false, false, true, nil, 20).map(&:item).uniq
    end

    it 'lists the versions of the given records only' do
      expect(items(PaperTrailTest.where(id: mine.id))).to eq [mine.id]
    end

    it 'leaves out destroyed records, which are no longer among the records' do
      expect(items(PaperTrailTest.all)).to match_array [mine.id, theirs.id]
    end
  end

  describe '#listing_for_object' do
    subject { RailsAdmin::Extensions::PaperTrail::AuditingAdapter.new(nil) }
    let(:model) { RailsAdmin::AbstractModel.new(PaperTrailTest) }

    it 'sorts by the given column, not by the default order has_paper_trail puts on the association' do
      object = nil
      with_versioning do
        PaperTrail.request.whodunnit = 'charlie'
        object = PaperTrailTest.create!(name: 'a')
        PaperTrail.request.whodunnit = 'bravo'
        object.update!(name: 'b')
        PaperTrail.request.whodunnit = 'alpha'
        object.update!(name: 'c')
      end

      asc = subject.listing_for_object(model, object, nil, :username, false, true, nil, 20)
      expect(asc.map(&:username)).to eq(%w[alpha bravo charlie])
    end
  end
end

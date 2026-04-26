require "rails_helper"

RSpec.describe TrackMapping, type: :model do
  let(:track) { CanonicalTrack.create!(title: "T", artist: "A", duration_ms: 1000) }

  it "uniques on (service, external_id)" do
    TrackMapping.create!(canonical_track: track, service: "spotify", external_id: "sp:1")
    expect {
      TrackMapping.create!(canonical_track: track, service: "spotify", external_id: "sp:1")
    }.to raise_error(ActiveRecord::RecordInvalid)
  end

  it "allows the same external_id across services" do
    TrackMapping.create!(canonical_track: track, service: "spotify", external_id: "1")
    expect {
      TrackMapping.create!(canonical_track: track, service: "ytm", external_id: "1")
    }.not_to raise_error
  end
end

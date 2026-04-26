require "rails_helper"

RSpec.describe CanonicalPlaylistTrack, type: :model do
  let(:user) { create(:user) }
  let(:playlist) { create(:canonical_playlist, user: user) }
  let(:track) { create(:canonical_track) }

  it "is idempotent: same (playlist, track) upsert does not duplicate" do
    CanonicalPlaylistTrack.create!(canonical_playlist: playlist, canonical_track: track, source_service: "spotify")
    expect {
      CanonicalPlaylistTrack.create!(canonical_playlist: playlist, canonical_track: track, source_service: "spotify")
    }.to raise_error { |e| expect(e).to be_a(ActiveRecord::RecordNotUnique).or be_a(ActiveRecord::RecordInvalid) }
  end
end

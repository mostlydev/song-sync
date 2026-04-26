require "rails_helper"

RSpec.describe CanonicalTrack, type: :model do
  it "computes normalized_key from title + artist" do
    track = CanonicalTrack.create!(title: "Wonderwall", artist: "Oasis", duration_ms: 258_000)
    expect(track.normalized_key).to eq("wonderwall|oasis")
  end

  it "normalizes away parentheticals, remaster tags, unicode, and case" do
    track = CanonicalTrack.create!(title: "Wônderwall (Remastered 2011)", artist: "OASIS", duration_ms: 258_000)
    expect(track.normalized_key).to eq("wonderwall|oasis")
  end

  it "allows duplicate normalized_keys (identity is not enforced by key alone)" do
    CanonicalTrack.create!(title: "Wonderwall", artist: "Oasis", duration_ms: 258_000)
    expect {
      CanonicalTrack.create!(title: "Wonderwall", artist: "Oasis", duration_ms: 300_000)
    }.not_to raise_error
  end
end

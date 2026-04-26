require "rails_helper"

RSpec.describe CanonicalTrackResolver do
  it "returns the canonical track for an existing service mapping" do
    canonical = create(:canonical_track, title: "Existing", artist: "Artist", isrc: "USRC17607839")
    TrackMapping.create!(canonical_track: canonical, service: "spotify", external_id: "sp:1")

    result = described_class.call(service: "spotify", track_hash: track_hash(external_id: "sp:1", title: "Changed"))

    expect(result).to eq(canonical)
    expect(CanonicalTrack.count).to eq(1)
  end

  it "resolves an unmapped track to an existing canonical track by ISRC and creates a mapping" do
    canonical = create(:canonical_track, title: "Wonderwall", artist: "Oasis", duration_ms: 258_000,
                                         isrc: "GBQCP1400108")

    result = described_class.call(service: "spotify",
                                  track_hash: track_hash(external_id: "sp:2", title: "Wonderwall (Remastered 2011)",
                                                         artist: "Oasis", isrc: "GBQCP1400108"))

    expect(result).to eq(canonical)
    mapping = TrackMapping.find_by!(service: "spotify", external_id: "sp:2")
    expect(mapping.canonical_track).to eq(canonical)
  end

  it "resolves an unmapped track to an existing canonical track by deterministic fuzzy match" do
    canonical = create(:canonical_track, title: "Sweet Child O Mine", artist: "Guns N Roses",
                                         album: "Appetite for Destruction", duration_ms: 356_000)

    result = described_class.call(service: "spotify",
                                  track_hash: track_hash(external_id: "sp:3", title: "Sweet Child O Mine 1987",
                                                         artist: "Guns N Roses",
                                                         album: "Appetite for Destruction",
                                                         duration_ms: 357_000))

    expect(result).to eq(canonical)
    expect(TrackMapping.find_by!(service: "spotify", external_id: "sp:3").canonical_track).to eq(canonical)
  end

  it "creates a canonical track and mapping when no confident match exists" do
    result = described_class.call(service: "spotify",
                                  track_hash: track_hash(external_id: "sp:4", title: "New Song",
                                                         artist: "New Artist", isrc: nil))

    expect(result).to be_persisted
    expect(result.title).to eq("New Song")
    expect(result.artist).to eq("New Artist")
    expect(TrackMapping.find_by!(service: "spotify", external_id: "sp:4").canonical_track).to eq(result)
  end

  it "is idempotent and stores raw service metadata on the mapping" do
    hash = track_hash(external_id: "sp:5", raw: { "id" => "sp:5", "popularity" => 99 })

    first = described_class.call(service: "spotify", track_hash: hash)
    second = described_class.call(service: "spotify", track_hash: hash)

    expect(second).to eq(first)
    expect(CanonicalTrack.count).to eq(1)
    expect(TrackMapping.count).to eq(1)
    expect(TrackMapping.first.raw_metadata).to eq({ "id" => "sp:5", "popularity" => 99 })
  end

  it "creates a new canonical track for ambiguous matches without writing review or match cache rows" do
    create(:canonical_track, title: "Sweet Child O Mine 1987", artist: "Guns N Roses",
                             album: "Appetite for Destruction", duration_ms: 356_000)
    create(:canonical_track, title: "Sweet Child O Mine 1988", artist: "Guns N Roses",
                             album: "Appetite for Destruction", duration_ms: 356_000)

    result = described_class.call(service: "spotify",
                                  track_hash: track_hash(external_id: "sp:6", title: "Sweet Child O Mine",
                                                         artist: "Guns N Roses",
                                                         album: "Appetite for Destruction",
                                                         duration_ms: 356_000,
                                                         isrc: nil))

    expect(result.title).to eq("Sweet Child O Mine")
    expect(CanonicalTrack.count).to eq(3)
    expect(MatchReview.count).to eq(0)
    expect(MatchCache.count).to eq(0)
  end

  def track_hash(external_id:, title: "Wonderwall", artist: "Oasis", album: "Morning Glory",
                 duration_ms: 258_000, isrc: "GBQCP1400108", raw: nil)
    {
      external_id: external_id,
      title: title,
      artist: artist,
      album: album,
      duration_ms: duration_ms,
      isrc: isrc,
      raw: raw || { "id" => external_id, "name" => title }
    }
  end
end

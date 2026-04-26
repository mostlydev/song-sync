require "rails_helper"

RSpec.describe Matching::FuzzyMatcher do
  let(:source) do
    track(external_id: "source", title: "Sweet Child O Mine", artist: "Guns N Roses",
          album: "Appetite for Destruction", duration_ms: 356_000)
  end

  it "returns same with high confidence for similar title, overlapping artist, and near duration" do
    candidate = track(external_id: "candidate", title: "Sweet Child O Mine 1987", artist: "Guns N Roses",
                      album: "Appetite for Destruction", duration_ms: 357_000)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("same")
    expect(result.confidence).to be >= 0.92
    expect(result.method).to eq("fuzzy")
    expect(result.candidate).to eq(candidate)
  end

  it "returns substitute for a remaster or deluxe release when exact is unavailable" do
    candidate = track(external_id: "candidate", title: "Sweet Child O Mine (Deluxe Remaster)",
                      artist: "Guns N Roses", album: "Appetite for Destruction", duration_ms: 356_500)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("substitute")
    expect(result.confidence).to be >= 0.95
    expect(result).to be_auto_apply
  end

  it "counts release hints on the source side when matching against canonical candidates" do
    source_with_year = track(external_id: "source", title: "Sweet Child O Mine 1987", artist: "Guns N Roses",
                             album: "Appetite for Destruction", duration_ms: 356_000)
    candidate = track(external_id: "candidate", title: "Sweet Child O Mine", artist: "Guns N Roses",
                      album: "Appetite for Destruction", duration_ms: 356_000)

    result = described_class.call(source: source_with_year, candidates: [ candidate ])

    expect(result.decision).to eq("same")
    expect(result.confidence).to be >= 0.92
  end

  it "rejects live, karaoke, sped-up, nightcore, and remix variants when source lacks those markers" do
    candidate = track(external_id: "candidate",
                      title: "Sweet Child O Mine (Live Karaoke Sped Up Nightcore Remix)",
                      artist: "Guns N Roses", album: "Appetite for Destruction", duration_ms: 356_000)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("negative")
    expect(result.confidence).to be < 0.75
  end

  it "returns ambiguous when top candidates have insufficient margin" do
    first = track(external_id: "first", title: "Sweet Child O Mine 1987", artist: "Guns N Roses",
                  album: "Appetite for Destruction", duration_ms: 356_000)
    second = track(external_id: "second", title: "Sweet Child O Mine 1988", artist: "Guns N Roses",
                   album: "Appetite for Destruction", duration_ms: 356_000)

    result = described_class.call(source: source, candidates: [ first, second ])

    expect(result.decision).to eq("ambiguous")
    expect(result.features[:top_candidate_margin]).to be < 0.08
    expect(result).not_to be_auto_apply
  end

  it "does not let an album hint override poor title, artist, and duration" do
    candidate = track(external_id: "candidate", title: "Yesterday", artist: "The Beatles",
                      album: "Appetite for Destruction", duration_ms: 125_000)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("negative")
    expect(result.confidence).to be < 0.75
  end

  def track(external_id:, title:, artist:, album:, duration_ms:)
    Matching::TrackPayload.new(
      service: "spotify",
      external_id: external_id,
      title: title,
      artist: artist,
      album: album,
      duration_ms: duration_ms
    )
  end
end

require "rails_helper"

RSpec.describe Matching::MatcherCascade do
  describe "TIER_ORDER" do
    it "exposes ISRC, normalized, and fuzzy in order without an LLM tier" do
      expect(described_class::TIER_ORDER).to eq([ Matching::IsrcMatcher, Matching::NormalizedMatcher, Matching::FuzzyMatcher ])
    end
  end

  it "stops at the ISRC tier when an exact ISRC match auto-applies" do
    source = track(external_id: "source", title: "Wonderwall", artist: "Oasis", duration_ms: 258_000, isrc: "GBQ123")
    candidate = track(external_id: "candidate", title: "Wonderwall (Remastered 2011)", artist: "Oasis",
                      duration_ms: 259_000, isrc: "GBQ123")

    expect(Matching::NormalizedMatcher).not_to receive(:call)
    expect(Matching::FuzzyMatcher).not_to receive(:call)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.method).to eq("isrc")
    expect(result.decision).to eq("same")
    expect(result).to be_auto_apply
  end

  it "falls through to the normalized tier when source has no ISRC" do
    source = track(external_id: "source", title: "Wonderwall", artist: "Oasis", duration_ms: 258_000)
    candidate = track(external_id: "candidate", title: "Wonderwall", artist: "Oasis", duration_ms: 258_500)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.method).to eq("normalized")
    expect(result.decision).to eq("same")
  end

  it "falls through to fuzzy when normalized is inconclusive" do
    source = track(external_id: "source", title: "Sweet Child O Mine", artist: "Guns N Roses",
                   album: "Appetite for Destruction", duration_ms: 356_000)
    candidate = track(external_id: "candidate", title: "Sweet Child O Mine 1987", artist: "Guns N Roses",
                      album: "Appetite for Destruction", duration_ms: 357_000)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.method).to eq("fuzzy")
    expect(result.decision).to eq("same")
  end

  it "returns ambiguous when fuzzy is inconclusive" do
    source = track(external_id: "source", title: "Sweet Child O Mine", artist: "Guns N Roses",
                   album: "Appetite for Destruction", duration_ms: 356_000)
    first = track(external_id: "first", title: "Sweet Child O Mine 1987", artist: "Guns N Roses",
                  album: "Appetite for Destruction", duration_ms: 356_000)
    second = track(external_id: "second", title: "Sweet Child O Mine 1988", artist: "Guns N Roses",
                   album: "Appetite for Destruction", duration_ms: 356_000)

    result = described_class.call(source: source, candidates: [ first, second ])

    expect(result.method).to eq("fuzzy")
    expect(result.decision).to eq("ambiguous")
  end

  it "returns negative when no tier produces a confident result" do
    source = track(external_id: "source", title: "Wonderwall", artist: "Oasis", duration_ms: 258_000)
    candidate = track(external_id: "candidate", title: "Yesterday", artist: "The Beatles", duration_ms: 125_000)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("negative")
  end

  def track(external_id:, title:, artist:, duration_ms:, album: nil, isrc: nil)
    Matching::TrackPayload.new(
      service: "spotify",
      external_id: external_id,
      title: title,
      artist: artist,
      album: album,
      duration_ms: duration_ms,
      isrc: isrc
    )
  end
end

require "rails_helper"

RSpec.describe Matching::CandidateRanker do
  let(:source) do
    track(external_id: "source", title: "Sweet Child O Mine", artist: "Guns N Roses",
          album: "Appetite for Destruction", duration_ms: 356_000)
  end

  it "scores high-confidence same-recording candidates like FuzzyMatcher" do
    candidate = track(external_id: "candidate", title: "Sweet Child O Mine 1987", artist: "Guns N Roses",
                      album: "Appetite for Destruction", duration_ms: 357_000)

    ranked = described_class.rank(source: source, candidates: [ candidate ])

    expect(ranked.first[:payload]).to eq(candidate)
    expect(ranked.first[:score]).to be >= Matching::MatchResult::AUTO_APPLY_FUZZY
    expect(ranked.first[:features]).to include(:components, :source_variants, :variant_penalty)
  end

  it "scores remaster and deluxe candidates as acceptable substitutes" do
    candidate = track(external_id: "candidate", title: "Sweet Child O Mine (Deluxe Remaster)",
                      artist: "Guns N Roses", album: "Appetite for Destruction", duration_ms: 356_500)

    ranked = described_class.rank(source: source, candidates: [ candidate ])

    expect(ranked.first[:score]).to be >= Matching::MatchResult::AUTO_APPLY_SUBSTITUTE
    expect(ranked.first[:features].dig(:variants, :deluxe)).to be(true)
  end

  it "preserves source-side release hints in the score" do
    source_with_year = track(external_id: "source", title: "Sweet Child O Mine 1987", artist: "Guns N Roses",
                             album: "Appetite for Destruction", duration_ms: 356_000)
    candidate = track(external_id: "candidate", title: "Sweet Child O Mine", artist: "Guns N Roses",
                      album: "Appetite for Destruction", duration_ms: 356_000)

    ranked = described_class.rank(source: source_with_year, candidates: [ candidate ])

    expect(ranked.first[:score]).to be >= Matching::MatchResult::AUTO_APPLY_FUZZY
    expect(ranked.first[:features].dig(:components, :release_hint)).to eq(1.0)
  end

  it "penalizes live, karaoke, sped-up, nightcore, and remix variants when source lacks those markers" do
    candidate = track(external_id: "candidate",
                      title: "Sweet Child O Mine (Live Karaoke Sped Up Nightcore Remix)",
                      artist: "Guns N Roses", album: "Appetite for Destruction", duration_ms: 356_000)

    ranked = described_class.rank(source: source, candidates: [ candidate ])

    expect(ranked.first[:score]).to be < Matching::MatchResult::REVIEW_FLOOR
    expect(ranked.first[:features][:variant_penalty]).to be > 0
  end

  it "sorts equal scores by external_id ascending" do
    first = track(external_id: "b", title: "Sweet Child O Mine 1987", artist: "Guns N Roses",
                  album: "Appetite for Destruction", duration_ms: 356_000)
    second = track(external_id: "a", title: "Sweet Child O Mine 1987", artist: "Guns N Roses",
                   album: "Appetite for Destruction", duration_ms: 356_000)

    ranked = described_class.rank(source: source, candidates: [ first, second ])

    expect(ranked.map { |entry| entry[:payload].external_id }).to eq(%w[a b])
  end

  it "honors top-N truncation after ranking" do
    excellent = track(external_id: "1", title: "Sweet Child O Mine 1987", artist: "Guns N Roses",
                      album: "Appetite for Destruction", duration_ms: 356_000)
    good = track(external_id: "2", title: "Sweet Child O Mine", artist: "Guns N Roses",
                 album: "Greatest Hits", duration_ms: 356_000)
    poor = track(external_id: "3", title: "Yesterday", artist: "The Beatles",
                 album: "Help!", duration_ms: 125_000)

    ranked = described_class.rank(source: source, candidates: [ poor, good, excellent ], limit: 2)

    expect(ranked.map { |entry| entry[:payload] }).to eq([ excellent, good ])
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

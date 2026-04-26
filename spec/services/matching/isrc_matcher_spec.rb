require "rails_helper"

RSpec.describe Matching::IsrcMatcher do
  let(:source) { track(external_id: "source", title: "Wonderwall", artist: "Oasis", isrc: "GBQCP1400108") }

  it "returns a same decision with confidence 1.0 for exact ISRC matches" do
    candidate = track(external_id: "candidate", title: "Wonderwall (Remastered 2011)",
                      artist: "Oasis", isrc: "GBQCP1400108")

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("same")
    expect(result.confidence).to eq(1.0)
    expect(result.method).to eq("isrc")
    expect(result.candidate).to eq(candidate)
    expect(result).to be_auto_apply
  end

  it "returns a negative result when the source or candidates have no ISRC match" do
    missing_source_isrc = track(external_id: "source", title: "Wonderwall", artist: "Oasis", isrc: nil)
    candidate = track(external_id: "candidate", title: "Wonderwall", artist: "Oasis", isrc: nil)

    expect(described_class.call(source: missing_source_isrc, candidates: [ candidate ]).decision).to eq("negative")
    expect(described_class.call(source: source, candidates: [ candidate ]).decision).to eq("negative")
  end

  it "does not auto-apply matching ISRC when metadata is obviously contradictory" do
    candidate = track(external_id: "candidate", title: "Yesterday", artist: "The Beatles", isrc: "GBQCP1400108")

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("ambiguous")
    expect(result.candidate).to eq(candidate)
    expect(result).not_to be_auto_apply
  end

  it "picks the least contradictory candidate when multiple candidates share the ISRC" do
    contradictory = track(external_id: "bad", title: "Yesterday", artist: "The Beatles", isrc: "GBQCP1400108")
    matching = track(external_id: "good", title: "Wonderwall", artist: "Oasis", isrc: "GBQCP1400108")

    result = described_class.call(source: source, candidates: [ contradictory, matching ])

    expect(result.decision).to eq("same")
    expect(result.candidate).to eq(matching)
  end

  def track(external_id:, title:, artist:, isrc:)
    Matching::TrackPayload.new(
      service: "spotify",
      external_id: external_id,
      title: title,
      artist: artist,
      duration_ms: 258_000,
      isrc: isrc
    )
  end
end

require "rails_helper"

RSpec.describe Matching::NormalizedMatcher do
  let(:source) { track(external_id: "source", title: "Wonderwall", artist: "Oasis", duration_ms: 258_000) }

  it "returns same with confidence 0.98 for matching key + artist + duration within 3s" do
    candidate = track(external_id: "candidate", title: "Wonderwall", artist: "Oasis", duration_ms: 259_500)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("same")
    expect(result.confidence).to eq(0.98)
    expect(result.method).to eq("normalized")
    expect(result).to be_auto_apply
  end

  it "treats remastered and deluxe parentheticals as the same key" do
    candidate = track(external_id: "candidate", title: "Wonderwall (Remastered 2011)", artist: "Oasis",
                       duration_ms: 258_500)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("same")
    expect(result.candidate).to eq(candidate)
  end

  it "rejects when normalized key matches but artist primary does not overlap" do
    candidate = track(external_id: "candidate", title: "Wonderwall", artist: "The Beatles", duration_ms: 258_000)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("negative")
  end

  it "returns ambiguous when key matches but duration delta exceeds 3 seconds" do
    candidate = track(external_id: "candidate", title: "Wonderwall", artist: "Oasis", duration_ms: 270_000)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("ambiguous")
    expect(result).not_to be_auto_apply
  end

  it "returns negative when no candidate normalized key matches" do
    candidate = track(external_id: "candidate", title: "Yesterday", artist: "The Beatles", duration_ms: 125_000)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("negative")
  end

  it "exposes the explicit/clean variant flag in features when otherwise exact" do
    candidate = track(external_id: "candidate", title: "Wonderwall (Clean)", artist: "Oasis", duration_ms: 258_000)

    result = described_class.call(source: source, candidates: [ candidate ])

    expect(result.decision).to eq("same")
    expect(result.features.dig(:variants, :clean)).to eq(true)
  end

  def track(external_id:, title:, artist:, duration_ms:)
    Matching::TrackPayload.new(
      service: "spotify",
      external_id: external_id,
      title: title,
      artist: artist,
      duration_ms: duration_ms,
      isrc: nil
    )
  end
end

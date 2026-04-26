require "rails_helper"

RSpec.describe Matching::MatchCacheWriter do
  let(:source) { track(service: "spotify", external_id: "sp:1") }
  let(:candidate) { track(service: "ytm", external_id: "yt:1") }

  it "persists a match decision with confidence, method, timestamp, and features" do
    result = Matching::MatchResult.new(
      decision: "same",
      confidence: 0.99,
      method: "isrc",
      source: source,
      candidate: candidate,
      features: { "isrc" => "GBQCP1400108" }
    )

    entry = described_class.call(result: result)

    expect(entry).to be_persisted
    expect(entry.service_a).to eq("spotify")
    expect(entry.external_id_a).to eq("sp:1")
    expect(entry.service_b).to eq("ytm")
    expect(entry.external_id_b).to eq("yt:1")
    expect(entry.decision).to eq("same")
    expect(entry.confidence).to eq(0.99)
    expect(entry.method).to eq("isrc")
    expect(entry.resolved_at).to be_present
    expect(entry.features).to eq({ "isrc" => "GBQCP1400108" })
  end

  it "persists ambiguous and negative decisions when a candidate exists" do
    ambiguous = result_for(decision: "ambiguous", confidence: 0.8, candidate: candidate)
    negative = result_for(decision: "negative", confidence: 0.1, candidate: track(service: "ytm", external_id: "yt:2"))

    described_class.call(result: ambiguous)
    described_class.call(result: negative)

    expect(MatchCache.pluck(:decision)).to contain_exactly("ambiguous", "negative")
  end

  it "updates an existing unordered pair instead of duplicating it" do
    described_class.call(result: result_for(decision: "ambiguous", confidence: 0.8, candidate: candidate))
    reversed = Matching::MatchResult.new(
      decision: "same",
      confidence: 0.98,
      method: "normalized",
      source: candidate,
      candidate: source,
      features: { "updated" => true }
    )

    entry = described_class.call(result: reversed)

    expect(MatchCache.count).to eq(1)
    expect(entry.decision).to eq("same")
    expect(entry.confidence).to eq(0.98)
    expect(entry.method).to eq("normalized")
    expect(entry.features).to eq({ "updated" => true })
  end

  it "ignores results without a candidate" do
    result = result_for(decision: "negative", confidence: 0.0, candidate: nil)

    expect(described_class.call(result: result)).to be_nil
    expect(MatchCache.count).to eq(0)
  end

  def result_for(decision:, confidence:, candidate:)
    Matching::MatchResult.new(
      decision: decision,
      confidence: confidence,
      method: "fuzzy",
      source: source,
      candidate: candidate,
      features: { "score" => confidence }
    )
  end

  def track(service:, external_id:)
    Matching::TrackPayload.new(
      service: service,
      external_id: external_id,
      title: "Song",
      artist: "Artist"
    )
  end
end

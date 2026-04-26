require "rails_helper"

RSpec.describe Matching::TrackPayload do
  let(:track_hash) do
    {
      external_id: "spotify-track-1",
      title: "Wônderwall (Remastered 2011)",
      artist: "Oasis, Noel Gallagher",
      album: "Morning Glory",
      duration_ms: 258_000,
      isrc: "GBQCP1400108",
      raw: { "id" => "spotify-track-1", "name" => "Wônderwall (Remastered 2011)" }
    }
  end

  it "builds a payload from a normalized service track hash" do
    payload = described_class.from_hash(service: "spotify", hash: track_hash)

    expect(payload.service).to eq("spotify")
    expect(payload.external_id).to eq("spotify-track-1")
    expect(payload.title).to eq("Wônderwall (Remastered 2011)")
    expect(payload.artist).to eq("Oasis, Noel Gallagher")
    expect(payload.album).to eq("Morning Glory")
    expect(payload.duration_ms).to eq(258_000)
    expect(payload.isrc).to eq("GBQCP1400108")
    expect(payload.raw).to eq({ "id" => "spotify-track-1", "name" => "Wônderwall (Remastered 2011)" })
  end

  it "computes normalized key and primary artist" do
    payload = described_class.from_hash(service: "spotify", hash: track_hash)

    expect(payload.normalized_key).to eq("wonderwall|oasis, noel gallagher")
    expect(payload.primary_artist).to eq("oasis")
  end
end

RSpec.describe Matching::MatchResult do
  let(:source) { Matching::TrackPayload.new(service: "spotify", external_id: "source", title: "Song", artist: "Artist") }
  let(:candidate) { Matching::TrackPayload.new(service: "ytm", external_id: "candidate", title: "Song", artist: "Artist") }

  it "auto-applies same decisions at the exact threshold" do
    result = described_class.new(decision: "same", confidence: 0.97, method: "isrc", source: source, candidate: candidate)

    expect(result).to be_auto_apply
  end

  it "does not auto-apply same decisions below the exact threshold" do
    result = described_class.new(decision: "same", confidence: 0.96, method: "normalized", source: source, candidate: candidate)

    expect(result).not_to be_auto_apply
  end

  it "auto-applies substitute decisions at the substitute threshold" do
    result = described_class.new(decision: "substitute", confidence: 0.95, method: "fuzzy", source: source, candidate: candidate)

    expect(result).to be_auto_apply
  end

  it "auto-applies fuzzy same decisions at the fuzzy threshold (0.92)" do
    result = described_class.new(decision: "same", confidence: 0.92, method: "fuzzy", source: source, candidate: candidate)

    expect(result).to be_auto_apply
  end

  it "does not auto-apply fuzzy same decisions below 0.92" do
    result = described_class.new(decision: "same", confidence: 0.91, method: "fuzzy", source: source, candidate: candidate)

    expect(result).not_to be_auto_apply
  end

  it "never auto-applies ambiguous or negative decisions" do
    ambiguous = described_class.new(decision: "ambiguous", confidence: 0.99, method: "fuzzy",
                                   source: source, candidate: candidate)
    negative = described_class.new(decision: "negative", confidence: 1.0, method: "fuzzy",
                                  source: source, candidate: candidate)

    expect(ambiguous).not_to be_auto_apply
    expect(negative).not_to be_auto_apply
  end
end

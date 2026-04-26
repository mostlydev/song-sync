require "rails_helper"

RSpec.describe Matching::StringSimilarity do
  describe ".token_similarity" do
    it "returns 1.0 for identical normalized strings" do
      expect(described_class.token_similarity("Wonderwall", "Wonderwall")).to eq(1.0)
    end

    it "stays high for parenthetical/remaster variants after normalization" do
      score = described_class.token_similarity("Wonderwall (Remastered 2011)", "Wonderwall")
      expect(score).to be >= 0.9
    end

    it "ignores accents and case" do
      expect(described_class.token_similarity("Wônderwall", "wonderwall")).to eq(1.0)
    end

    it "scores different songs low" do
      expect(described_class.token_similarity("Wonderwall", "Yesterday")).to be < 0.3
    end
  end

  describe ".artist_overlap" do
    it "is 1.0 when primary artist matches" do
      expect(described_class.artist_overlap("Oasis", "Oasis")).to eq(1.0)
    end

    it "stays high when source primary appears in candidate's artist list" do
      score = described_class.artist_overlap("Oasis", "Oasis, Noel Gallagher")
      expect(score).to be >= 0.5
    end

    it "is low when artists do not overlap" do
      expect(described_class.artist_overlap("Oasis", "Beatles")).to be < 0.3
    end
  end
end

RSpec.describe Matching::FeatureExtractor do
  let(:source) do
    Matching::TrackPayload.new(service: "spotify", external_id: "s1", title: "Wonderwall",
                                artist: "Oasis", duration_ms: 258_000)
  end

  it "computes title similarity, artist overlap, duration delta, and within-3s flag" do
    candidate = Matching::TrackPayload.new(service: "ytm", external_id: "y1", title: "Wonderwall (Remastered 2011)",
                                            artist: "Oasis", duration_ms: 259_500)
    features = described_class.call(source: source, candidate: candidate)

    expect(features[:title_similarity]).to be >= 0.9
    expect(features[:artist_overlap]).to eq(1.0)
    expect(features[:duration_delta_ms]).to eq(1500)
    expect(features[:duration_within_3s]).to eq(true)
  end

  it "flags duration deltas over 3 seconds" do
    candidate = Matching::TrackPayload.new(service: "ytm", external_id: "y1", title: "Wonderwall",
                                            artist: "Oasis", duration_ms: 270_000)
    features = described_class.call(source: source, candidate: candidate)

    expect(features[:duration_within_3s]).to eq(false)
  end

  it "detects variant flags on the candidate title" do
    candidate = Matching::TrackPayload.new(service: "ytm", external_id: "y1",
                                            title: "Wonderwall (Live at Wembley) [Karaoke - Sped Up Nightcore Remix - Remastered Deluxe Explicit Clean]",
                                            artist: "Oasis", duration_ms: 258_000)
    features = described_class.call(source: source, candidate: candidate)

    expect(features.dig(:variants, :live)).to eq(true)
    expect(features.dig(:variants, :karaoke)).to eq(true)
    expect(features.dig(:variants, :sped_up)).to eq(true)
    expect(features.dig(:variants, :nightcore)).to eq(true)
    expect(features.dig(:variants, :remix)).to eq(true)
    expect(features.dig(:variants, :remaster)).to eq(true)
    expect(features.dig(:variants, :deluxe)).to eq(true)
    expect(features.dig(:variants, :explicit)).to eq(true)
    expect(features.dig(:variants, :clean)).to eq(true)
  end

  it "returns no variant flags when title is plain" do
    candidate = Matching::TrackPayload.new(service: "ytm", external_id: "y1", title: "Wonderwall",
                                            artist: "Oasis", duration_ms: 258_000)
    features = described_class.call(source: source, candidate: candidate)

    expect(features[:variants].values).to all(eq(false))
  end
end

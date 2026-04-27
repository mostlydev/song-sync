require "rails_helper"

RSpec.describe Matching::MatchResult do
  let(:source) { track(service: "spotify", external_id: "sp:1") }
  let(:candidate) { track(service: "ytm", external_id: "yt:1") }

  describe "#auto_apply?" do
    context "with method 'isrc' (deterministic exact)" do
      it "auto-applies same at AUTO_APPLY_EXACT (0.97) but not below" do
        expect(result_for(method: "isrc", decision: "same", confidence: 0.97).auto_apply?).to be true
        expect(result_for(method: "isrc", decision: "same", confidence: 0.96).auto_apply?).to be false
      end
    end

    context "with method 'normalized' (deterministic exact)" do
      it "auto-applies same at AUTO_APPLY_EXACT (0.97) but not below" do
        expect(result_for(method: "normalized", decision: "same", confidence: 0.97).auto_apply?).to be true
        expect(result_for(method: "normalized", decision: "same", confidence: 0.96).auto_apply?).to be false
      end
    end

    context "with method 'fuzzy'" do
      it "auto-applies same at AUTO_APPLY_FUZZY (0.92) but not below" do
        expect(result_for(method: "fuzzy", decision: "same", confidence: 0.92).auto_apply?).to be true
        expect(result_for(method: "fuzzy", decision: "same", confidence: 0.91).auto_apply?).to be false
      end
    end

    context "with method 'llm'" do
      it "auto-applies same at AUTO_APPLY_FUZZY (0.92) but not below" do
        expect(result_for(method: "llm", decision: "same", confidence: 0.92).auto_apply?).to be true
        expect(result_for(method: "llm", decision: "same", confidence: 0.91).auto_apply?).to be false
      end

      it "auto-applies substitute at AUTO_APPLY_SUBSTITUTE (0.95) but not below" do
        expect(result_for(method: "llm", decision: "substitute", confidence: 0.95).auto_apply?).to be true
        expect(result_for(method: "llm", decision: "substitute", confidence: 0.94).auto_apply?).to be false
      end
    end

    it "never auto-applies negative or ambiguous decisions" do
      expect(result_for(method: "llm", decision: "negative", confidence: 1.0).auto_apply?).to be false
      expect(result_for(method: "llm", decision: "ambiguous", confidence: 1.0).auto_apply?).to be false
    end
  end

  def track(service:, external_id:)
    Matching::TrackPayload.new(
      service: service, external_id: external_id,
      title: "Title", artist: "Artist", duration_ms: 240_000, isrc: nil
    )
  end

  def result_for(method:, decision:, confidence:)
    described_class.new(method: method, decision: decision, confidence: confidence,
                        source: source, candidate: candidate)
  end
end

require "rails_helper"

RSpec.describe MatchReview, type: :model do
  let(:user) { create(:user) }

  it "is valid with required fields" do
    review = MatchReview.new(
      user: user,
      source_service: "spotify", source_external_id: "sp:1",
      target_service: "ytm", candidate_payload: { candidates: [] },
      status: "open"
    )
    expect(review).to be_valid
  end

  it "persists decision_features as JSON with string keys" do
    review = MatchReview.create!(
      user: user,
      source_service: "spotify",
      source_external_id: "sp:1",
      target_service: "ytm",
      candidate_payload: { candidates: [] },
      decision_features: {
        cascade: { method: "fuzzy", confidence: 0.81 },
        skipped_reason: nil
      }
    )

    expect(review.reload.decision_features).to eq(
      "cascade" => { "method" => "fuzzy", "confidence" => 0.81 },
      "skipped_reason" => nil
    )
  end

  it "exposes plural candidate_payload helpers" do
    review = MatchReview.create!(
      user: user,
      source_service: "canonical",
      source_external_id: "track-1",
      target_service: "ytm",
      candidate_payload: {
        source: { service: "canonical", external_id: "track-1", title: "Wonderwall" },
        candidates: [
          { external_id: "yt1", title: "Wonderwall 1995" },
          { external_id: "yt2", title: "Wonderwall 1996" }
        ],
        recommended_candidate_id: "yt2",
        method: "fuzzy",
        confidence: 0.81
      }
    ).reload

    expect(review.source).to eq("service" => "canonical", "external_id" => "track-1", "title" => "Wonderwall")
    expect(review.candidates.map { |candidate| candidate.fetch("external_id") }).to eq(%w[yt1 yt2])
    expect(review.recommended_candidate).to eq("external_id" => "yt2", "title" => "Wonderwall 1996")
    expect(review.candidate_id_present?("yt1")).to be(true)
    expect(review.candidate_id_present?("missing")).to be(false)
  end
end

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
end

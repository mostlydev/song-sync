require "rails_helper"

RSpec.describe ReviewQueue::Show do
  let(:user) { create(:user) }

  def make_review(status:)
    MatchReview.create!(
      user: user,
      source_service: "canonical",
      source_external_id: "1",
      target_service: "ytm",
      candidate_payload: { "candidates" => [], "recommended_candidate_id" => nil },
      status: status
    )
  end

  it "returns the review for an open id" do
    review = make_review(status: "open")

    expect(described_class.call(id: review.id)).to eq(review)
  end

  it "returns nil for a closed review by default" do
    review = make_review(status: "resolved")

    expect(described_class.call(id: review.id)).to be_nil
  end

  it "returns the review for a closed id when include_closed is true" do
    review = make_review(status: "rejected")

    expect(described_class.call(id: review.id, include_closed: true)).to eq(review)
  end

  it "returns nil for a missing id" do
    expect(described_class.call(id: 999_999)).to be_nil
  end
end

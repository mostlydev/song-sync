require "rails_helper"

RSpec.describe ReviewQueue::List do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }

  def review(user:, status: "open", target_service: "ytm", source_external_id: "1")
    MatchReview.create!(
      user: user,
      source_service: "canonical",
      source_external_id: source_external_id,
      target_service: target_service,
      candidate_payload: { "candidates" => [], "recommended_candidate_id" => nil },
      status: status
    )
  end

  it "returns only open reviews scoped to the user, newest first" do
    older = review(user: user, source_external_id: "1")
    newer = review(user: user, source_external_id: "2")
    review(user: user, source_external_id: "3", status: "resolved")
    review(user: user, source_external_id: "4", status: "rejected")
    review(user: other_user, source_external_id: "5")

    expect(described_class.call(user: user)).to eq([ newer, older ])
  end

  it "returns an empty array when there are no open reviews" do
    review(user: user, status: "resolved")

    expect(described_class.call(user: user)).to eq([])
  end
end

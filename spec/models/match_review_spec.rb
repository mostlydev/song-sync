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
end

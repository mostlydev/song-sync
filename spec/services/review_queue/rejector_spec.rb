require "rails_helper"

RSpec.describe ReviewQueue::Rejector do
  let(:user) { create(:user) }
  let(:canonical_track) { create(:canonical_track, title: "Wonderwall", artist: "Oasis") }

  def open_review(recommended_id: "yt1")
    MatchReview.create!(
      user: user,
      source_service: "canonical",
      source_external_id: canonical_track.id.to_s,
      target_service: "ytm",
      candidate_payload: {
        "candidates" => [ { "external_id" => recommended_id, "title" => "Wonderwall", "artist" => "Oasis" } ],
        "recommended_candidate_id" => recommended_id
      },
      status: "open"
    )
  end

  it "marks the review rejected and writes a manual negative match_cache row scoped to the recommended candidate" do
    review = open_review(recommended_id: "yt1")

    described_class.call(review_id: review.id)

    expect(review.reload.status).to eq("rejected")
    cache_row = MatchCache.find_decision(
      service_a: "canonical", external_id_a: canonical_track.id.to_s,
      service_b: "ytm", external_id_b: "yt1"
    )
    expect(cache_row).to be_present
    expect(cache_row.decision).to eq("negative")
    expect(cache_row.method).to eq("manual")
    expect(cache_row.resolved_at).to be_present
  end

  it "raises AlreadyClosed when the review is not open" do
    review = open_review
    review.update!(status: "resolved", chosen_external_id: "yt1")

    expect { described_class.call(review_id: review.id) }
      .to raise_error(described_class::AlreadyClosed)
  end

  it "is a no-op for an already-rejected review (raises rather than double-writing)" do
    review = open_review
    described_class.call(review_id: review.id)
    cache_count = MatchCache.count

    expect { described_class.call(review_id: review.id) }
      .to raise_error(described_class::AlreadyClosed)
    expect(MatchCache.count).to eq(cache_count)
  end

  it "raises NoRecommendedCandidate when the review has no recommended candidate to negate" do
    review = MatchReview.create!(
      user: user,
      source_service: "canonical",
      source_external_id: canonical_track.id.to_s,
      target_service: "ytm",
      candidate_payload: { "candidates" => [], "recommended_candidate_id" => nil },
      status: "open"
    )

    expect { described_class.call(review_id: review.id) }
      .to raise_error(described_class::NoRecommendedCandidate)
    expect(review.reload.status).to eq("open")
  end
end

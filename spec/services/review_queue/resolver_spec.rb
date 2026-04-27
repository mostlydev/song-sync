require "rails_helper"

RSpec.describe ReviewQueue::Resolver do
  let(:user) { create(:user) }
  let(:canonical_track) { create(:canonical_track, title: "Wonderwall", artist: "Oasis", duration_ms: 258_000) }
  let(:review) { make_review }

  it "resolves an open review by writing the mapping, cache row, and status" do
    result = described_class.call(review_id: review.id, chosen_external_id: "yt2")

    expect(result).to eq(review.reload)
    expect(review.status).to eq("resolved")
    expect(review.chosen_external_id).to eq("yt2")
    mapping = TrackMapping.find_by!(canonical_track: canonical_track, service: "ytm", external_id: "yt2")
    expect(mapping).to be_persisted
    cache = MatchCache.last
    expect(cache).to have_attributes(
      service_a: "canonical",
      external_id_a: canonical_track.id.to_s,
      service_b: "ytm",
      external_id_b: "yt2",
      method: "manual",
      decision: "same",
      confidence: 1.0
    )
  end

  it "raises AlreadyClosed when resolving a closed review" do
    review.update!(status: "resolved", chosen_external_id: "yt2")

    expect do
      described_class.call(review_id: review.id, chosen_external_id: "yt2")
    end.to raise_error(described_class::AlreadyClosed)
  end

  it "raises InvalidCandidate when chosen_external_id is not in the candidate payload" do
    expect do
      described_class.call(review_id: review.id, chosen_external_id: "missing")
    end.to raise_error(described_class::InvalidCandidate)

    expect(review.reload.status).to eq("open")
    expect(TrackMapping.count).to eq(0)
    expect(MatchCache.count).to eq(0)
  end

  it "raises Conflict when the chosen external id already belongs to another canonical track" do
    other_track = create(:canonical_track, title: "Champagne Supernova", artist: "Oasis")
    TrackMapping.create!(canonical_track: other_track, service: "ytm", external_id: "yt2")

    expect do
      described_class.call(review_id: review.id, chosen_external_id: "yt2")
    end.to raise_error(described_class::Conflict)

    expect(review.reload.status).to eq("open")
    expect(MatchCache.count).to eq(0)
  end

  it "treats an existing same-canonical mapping as a no-op mapping write" do
    existing = TrackMapping.create!(canonical_track: canonical_track, service: "ytm", external_id: "yt2")

    expect do
      described_class.call(review_id: review.id, chosen_external_id: "yt2")
    end.not_to change(TrackMapping, :count)

    expect(review.reload.status).to eq("resolved")
    expect(TrackMapping.find_by(service: "ytm", external_id: "yt2")).to eq(existing)
    expect(MatchCache.last.decision).to eq("same")
  end

  it "rolls back review changes and cache writes when mapping creation fails" do
    allow(TrackMapping).to receive(:find_by).and_return(nil)
    allow(TrackMapping).to receive(:find_or_create_by!).and_raise(ActiveRecord::RecordInvalid)

    expect do
      described_class.call(review_id: review.id, chosen_external_id: "yt2")
    end.to raise_error(ActiveRecord::RecordInvalid)

    expect(review.reload.status).to eq("open")
    expect(review.chosen_external_id).to be_nil
    expect(MatchCache.count).to eq(0)
  end

  def make_review(status: "open")
    MatchReview.create!(
      user: user,
      source_service: "canonical",
      source_external_id: canonical_track.id.to_s,
      target_service: "ytm",
      candidate_payload: {
        "source" => {
          "service" => "canonical",
          "external_id" => canonical_track.id.to_s,
          "title" => canonical_track.title,
          "artist" => canonical_track.artist,
          "duration_ms" => canonical_track.duration_ms
        },
        "candidates" => [
          { "external_id" => "yt1", "title" => "Wonderwall 1995", "artist" => "Oasis" },
          { "external_id" => "yt2", "title" => "Wonderwall 1996", "artist" => "Oasis" }
        ],
        "recommended_candidate_id" => "yt2",
        "method" => "llm",
        "confidence" => 0.81
      },
      status: status
    )
  end
end

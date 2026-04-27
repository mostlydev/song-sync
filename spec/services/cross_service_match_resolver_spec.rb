require "rails_helper"

RSpec.describe CrossServiceMatchResolver do
  let(:user) { create(:user) }
  let(:canonical_track) { create(:canonical_track, title: "Wonderwall", artist: "Oasis", duration_ms: 258_000) }
  let(:target_client) { instance_double("YtmClient", service_name: "ytm") }
  let(:sync_run) { SyncRun.create!(user: user, trigger: "manual", status: "running", started_at: Time.current) }

  def call(**overrides)
    described_class.call(
      user: user,
      canonical_track: canonical_track,
      target_service: "ytm",
      target_client: target_client,
      sync_run: sync_run,
      **overrides
    )
  end

  it "returns the existing target track_mapping without searching" do
    existing = TrackMapping.create!(canonical_track: canonical_track, service: "ytm", external_id: "yt1")
    expect(target_client).not_to receive(:search_tracks)

    result = call

    expect(result.mapping).to eq(existing)
    expect(result.reason).to eq(:existing_mapping)
  end

  it "creates a track_mapping when the cascade auto-applies" do
    allow(target_client).to receive(:search_tracks).and_return([
      { external_id: "yt1", title: "Wonderwall", artist: "Oasis", duration_ms: 258_500, isrc: nil }
    ])

    result = call

    expect(result.reason).to eq(:auto_applied)
    expect(result.mapping).to be_persisted
    expect(result.mapping.service).to eq("ytm")
    expect(result.mapping.external_id).to eq("yt1")
    expect(result.mapping.canonical_track).to eq(canonical_track)
  end

  it "materializes a track_mapping from the best cached positive without searching" do
    MatchCache.create!(
      service_a: "canonical", external_id_a: canonical_track.id.to_s,
      service_b: "ytm", external_id_b: "yt-low",
      decision: "same", confidence: 0.93, method: "llm", resolved_at: 1.hour.ago
    )
    MatchCache.create!(
      service_a: "canonical", external_id_a: canonical_track.id.to_s,
      service_b: "ytm", external_id_b: "yt-high",
      decision: "substitute", confidence: 0.98, method: "llm", resolved_at: 2.hours.ago
    )
    expect(target_client).not_to receive(:search_tracks)

    result = call

    expect(result.reason).to eq(:cached_positive)
    expect(result.mapping).to be_persisted
    expect(result.mapping.external_id).to eq("yt-high")
    expect(result.mapping.canonical_track).to eq(canonical_track)
  end

  it "returns an existing mapping before consulting a cached positive" do
    existing = TrackMapping.create!(canonical_track: canonical_track, service: "ytm", external_id: "yt-existing")
    MatchCache.create!(
      service_a: "canonical", external_id_a: canonical_track.id.to_s,
      service_b: "ytm", external_id_b: "yt-cached",
      decision: "same", confidence: 1.0, method: "manual", resolved_at: Time.current
    )
    expect(target_client).not_to receive(:search_tracks)

    result = call

    expect(result.reason).to eq(:existing_mapping)
    expect(result.mapping).to eq(existing)
  end

  it "upserts a review from cached ambiguous verdicts without creating a mapping or searching" do
    MatchCache.create!(
      service_a: "canonical", external_id_a: canonical_track.id.to_s,
      service_b: "ytm", external_id_b: "yt-review",
      decision: "ambiguous", confidence: 0.81, method: "llm", resolved_at: Time.current,
      features: { "model" => "claude-haiku", "prompt_hash" => "abc123" }
    )
    expect(target_client).not_to receive(:search_tracks)

    expect { @result = call }.to change(MatchReview, :count).by(1)

    review = MatchReview.last
    expect(@result.reason).to eq(:review)
    expect(@result.mapping).to be_nil
    expect(TrackMapping.count).to eq(0)
    expect(review.status).to eq("open")
    expect(review.candidate_payload).to include(
      "recommended_candidate_id" => "yt-review",
      "method" => "llm",
      "confidence" => 0.81
    )
    expect(review.candidates.map { |candidate| candidate.fetch("external_id") }).to eq([ "yt-review" ])
  end

  it "preserves the existing review's full candidate_payload when a cached ambiguous row touches it" do
    full_payload = {
      "source" => { "service" => "canonical", "external_id" => canonical_track.id.to_s },
      "candidates" => [
        { "external_id" => "yt1", "title" => "Wonderwall", "artist" => "Oasis" },
        { "external_id" => "yt2", "title" => "Wonderwall (Live)", "artist" => "Oasis" },
        { "external_id" => "yt3", "title" => "Wonderwall (Cover)", "artist" => "Other" }
      ],
      "recommended_candidate_id" => "yt2",
      "method" => "llm",
      "confidence" => 0.83
    }
    MatchReview.create!(
      user: user,
      source_service: "canonical",
      source_external_id: canonical_track.id.to_s,
      target_service: "ytm",
      candidate_payload: full_payload,
      status: "open"
    )
    MatchCache.create!(
      service_a: "canonical", external_id_a: canonical_track.id.to_s,
      service_b: "ytm", external_id_b: "yt2",
      decision: "ambiguous", confidence: 0.83, method: "llm", resolved_at: Time.current
    )

    result = call

    expect(result.reason).to eq(:review)
    review = MatchReview.last
    expect(review.candidates.size).to eq(3)
    expect(review.recommended_candidate&.fetch("external_id")).to eq("yt2")
  end

  it "does not reopen a resolved review when cached ambiguous verdicts are seen again" do
    review = MatchReview.create!(
      user: user,
      source_service: "canonical",
      source_external_id: canonical_track.id.to_s,
      target_service: "ytm",
      candidate_payload: { candidates: [ { external_id: "yt-review" } ], recommended_candidate_id: "yt-review" },
      status: "resolved",
      chosen_external_id: "yt-review"
    )
    MatchCache.create!(
      service_a: "canonical", external_id_a: canonical_track.id.to_s,
      service_b: "ytm", external_id_b: "yt-review",
      decision: "ambiguous", confidence: 0.81, method: "llm", resolved_at: Time.current
    )
    expect(target_client).not_to receive(:search_tracks)

    result = call

    expect(result.reason).to eq(:review)
    expect(result.mapping).to be_nil
    expect(review.reload.status).to eq("resolved")
    expect(MatchReview.count).to eq(1)
    expect(TrackMapping.count).to eq(0)
  end

  it "falls through to remote search when no cache row exists" do
    expect(target_client).to receive(:search_tracks).at_least(:once).and_return([
      { external_id: "yt1", title: "Wonderwall", artist: "Oasis", duration_ms: 258_500, isrc: nil }
    ])

    result = call

    expect(result.reason).to eq(:auto_applied)
    expect(result.mapping.external_id).to eq("yt1")
  end

  it "writes a MatchReview when the cascade returns ambiguous" do
    allow(target_client).to receive(:search_tracks).and_return([
      { external_id: "yt1", title: "Wonderwall 1995", artist: "Oasis", duration_ms: 258_000, isrc: nil },
      { external_id: "yt2", title: "Wonderwall 1996", artist: "Oasis", duration_ms: 258_000, isrc: nil }
    ])

    expect { call }.to change(MatchReview, :count).by(1)
    review = MatchReview.last
    expect(review.user).to eq(user)
    expect(review.target_service).to eq("ytm")
    expect(review.status).to eq("open")
    expect(review.source).to include(
      "service" => "canonical",
      "external_id" => canonical_track.id.to_s,
      "title" => "Wonderwall",
      "artist" => "Oasis",
      "duration_ms" => 258_000
    )
    expect(review.candidates.map { |candidate| candidate.fetch("external_id") }).to eq(%w[yt1 yt2])
    expect(review.recommended_candidate).to include(
      "external_id" => "yt1",
      "title" => "Wonderwall 1995",
      "artist" => "Oasis",
      "duration_ms" => 258_000
    )
    expect(review.candidate_payload).to include(
      "recommended_candidate_id" => "yt1",
      "method" => "fuzzy"
    )
    expect(review.candidate_payload.fetch("confidence")).to be >= Matching::MatchResult::REVIEW_FLOOR
    expect(MatchCache.count).to eq(0)
    expect(TrackMapping.count).to eq(0)
  end

  it "writes a pair-level negative match_cache when a candidate exists but is rejected" do
    allow(target_client).to receive(:search_tracks).and_return([
      { external_id: "yt1", title: "Yesterday", artist: "The Beatles", duration_ms: 125_000, isrc: nil }
    ])

    result = call

    expect(result.reason).to eq(:no_match)
    expect(MatchCache.count).to eq(1)
    cache = MatchCache.last
    expect(cache.decision).to eq("negative")
    expect(cache.service_a).to eq("canonical")
    expect(cache.external_id_a).to eq(canonical_track.id.to_s)
    expect(cache.service_b).to eq("ytm")
    expect(cache.external_id_b).to eq("yt1")
  end

  it "returns :no_candidates without writing anything when search returns empty" do
    allow(target_client).to receive(:search_tracks).and_return([])

    result = call

    expect(result.reason).to eq(:no_candidates)
    expect(result.mapping).to be_nil
    expect(MatchCache.count).to eq(0)
    expect(MatchReview.count).to eq(0)
  end

  it "drops candidates with fresh negative match_cache rows before running cascade" do
    MatchCache.create!(
      service_a: "canonical", external_id_a: canonical_track.id.to_s,
      service_b: "ytm", external_id_b: "stale-yt",
      decision: "negative", confidence: 0.0, method: "fuzzy", resolved_at: 1.day.ago
    )
    allow(target_client).to receive(:search_tracks).and_return([
      { external_id: "stale-yt", title: "Wrong Song", artist: "Wrong", duration_ms: 0, isrc: nil },
      { external_id: "yt-good", title: "Wonderwall", artist: "Oasis", duration_ms: 258_500, isrc: nil }
    ])

    result = call

    expect(result.reason).to eq(:auto_applied)
    expect(result.mapping.external_id).to eq("yt-good")
  end

  it "treats expired negatives as eligible (older than 30 days)" do
    MatchCache.create!(
      service_a: "canonical", external_id_a: canonical_track.id.to_s,
      service_b: "ytm", external_id_b: "yt-good",
      decision: "negative", confidence: 0.0, method: "fuzzy", resolved_at: 31.days.ago
    )
    allow(target_client).to receive(:search_tracks).and_return([
      { external_id: "yt-good", title: "Wonderwall", artist: "Oasis", duration_ms: 258_500, isrc: nil }
    ])

    result = call

    expect(result.reason).to eq(:auto_applied)
    expect(result.mapping.external_id).to eq("yt-good")
  end
end

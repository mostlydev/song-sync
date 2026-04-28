class CrossServiceMatchResolver < ApplicationService
  CANONICAL_SERVICE = "canonical"
  NEGATIVE_FRESHNESS = 30.days

  Result = Struct.new(:mapping, :reason, :match_result, keyword_init: true)

  def initialize(user:, canonical_track:, target_service:, target_client:, sync_run: nil,
                 llm_client: AnthropicClient.from_env, llm_budget: nil)
    @user = user
    @canonical_track = canonical_track
    @target_service = target_service.to_s
    @target_client = target_client
    @sync_run = sync_run
    @llm_client = llm_client
    @llm_budget = llm_budget || LlmBudget.new(max: Rails.configuration.anthropic.max_calls_per_sync)
  end

  def call
    existing = TrackMapping.find_by(canonical_track: canonical_track, service: target_service)
    return Result.new(mapping: existing, reason: :existing_mapping) if existing

    cached = cached_positive_mapping
    return Result.new(mapping: cached, reason: :cached_positive) if cached.is_a?(TrackMapping)
    return Result.new(mapping: nil, reason: :mapping_conflict) if cached == :conflict

    return Result.new(mapping: nil, reason: :review) if cached_ambiguous_review

    candidates = RemoteCandidateSearch.call(target_client: target_client, source_payload: source_payload)
    candidates = filter_fresh_negatives(candidates)
    return Result.new(mapping: nil, reason: :no_candidates) if candidates.empty?

    cascade_match = Matching::MatcherCascade.call(source: source_payload, candidates: candidates)
    match = consult_llm(cascade_match, candidates)
    if match == :budget_exhausted
      upsert_review(cascade_match, candidates, decision_features: { "skipped_reason" => "budget_exhausted" })
      return Result.new(mapping: nil, reason: :review, match_result: cascade_match)
    end
    match ||= cascade_match

    if match.auto_apply? && match.candidate
      mapping = materialize_mapping(external_id: match.candidate.external_id, raw_metadata: match.candidate.raw)
      if mapping == :conflict
        features = decision_features(cascade_match, match) || {}
        upsert_review(match, candidates, decision_features: features.merge(
          "skipped_reason" => "external_id_already_mapped"
        ))
        return Result.new(mapping: nil, reason: :mapping_conflict, match_result: match)
      end
      cache_positive(match) if match.method == "llm"
      Result.new(mapping: mapping, reason: :auto_applied, match_result: match)
    elsif review_tier?(match)
      upsert_review(match, candidates, decision_features: decision_features(cascade_match, match))
      cache_ambiguous(match) if match.method == "llm"
      Result.new(mapping: nil, reason: :review, match_result: match)
    else
      cache_negative(match, candidates: candidates, fallback_candidate: cascade_match.candidate)
      Result.new(mapping: nil, reason: :no_match, match_result: match)
    end
  end

  private

  attr_reader :user, :canonical_track, :target_service, :target_client, :sync_run, :llm_client, :llm_budget

  def source_payload
    @source_payload ||= Matching::TrackPayload.new(
      service: CANONICAL_SERVICE,
      external_id: canonical_track.id.to_s,
      title: canonical_track.title,
      artist: canonical_track.artist,
      album: canonical_track.album,
      duration_ms: canonical_track.duration_ms,
      isrc: canonical_track.isrc,
      raw: canonical_track.metadata || {}
    )
  end

  def filter_fresh_negatives(candidates)
    return candidates if candidates.empty?

    fresh_negatives = MatchCache
      .where(decision: "negative")
      .where(service_a: CANONICAL_SERVICE, external_id_a: canonical_track.id.to_s, service_b: target_service,
             external_id_b: candidates.map(&:external_id))
      .where("resolved_at >= ?", NEGATIVE_FRESHNESS.ago)
      .pluck(:external_id_b)
      .to_set

    candidates.reject { |c| fresh_negatives.include?(c.external_id) }
  end

  def cached_positive_mapping
    row = cached_positive_row
    return nil unless row

    TrackMapping.find_by(canonical_track: canonical_track, service: target_service) ||
      materialize_mapping(external_id: row.external_id_b, raw_metadata: {})
  end

  def materialize_mapping(external_id:, raw_metadata:)
    existing = TrackMapping.find_by(service: target_service, external_id: external_id)
    return existing if existing&.canonical_track_id == canonical_track.id
    return :conflict if existing

    TrackMapping.create!(
      canonical_track: canonical_track,
      service: target_service,
      external_id: external_id,
      raw_metadata: raw_metadata
    )
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
    existing = TrackMapping.find_by(service: target_service, external_id: external_id)
    return existing if existing&.canonical_track_id == canonical_track.id

    :conflict
  end

  def cached_positive_row
    MatchCache
      .where(service_a: CANONICAL_SERVICE, external_id_a: canonical_track.id.to_s, service_b: target_service)
      .where(decision: %w[same substitute])
      .order(confidence: :desc, resolved_at: :desc)
      .first
  end

  def cached_ambiguous_review
    row = MatchCache
      .where(service_a: CANONICAL_SERVICE, external_id_a: canonical_track.id.to_s, service_b: target_service,
             decision: "ambiguous")
      .order(resolved_at: :desc)
      .first
    return nil unless row

    review = find_review
    return review if review.persisted? && review.status != "open"

    attrs = { status: review.status.presence || "open", sync_run_id: sync_run&.id }
    attrs[:candidate_payload] = cached_ambiguous_payload(row) unless review.persisted?
    review.assign_attributes(attrs)
    review.save!
    review
  end

  def review_tier?(match)
    return false if match.candidate.nil?
    return false if match.decision == "negative"

    match.confidence >= Matching::MatchResult::REVIEW_FLOOR && !match.auto_apply?
  end

  def consult_llm(cascade_match, candidates)
    return nil if cascade_match.auto_apply?
    return nil if cascade_match.candidate.nil?
    return nil if cascade_match.confidence < 0.50
    return nil if cascade_match.confidence >= Matching::MatchResult::AUTO_APPLY_FUZZY
    return nil unless llm_client
    return :budget_exhausted unless llm_budget.try_consume

    LlmMatcher.call(source: source_payload, candidates: candidates, client: llm_client)
  end

  def upsert_review(match, candidates, decision_features: nil)
    review = find_review
    attrs = {
      candidate_payload: review_candidate_payload(match, candidates),
      status: review.status.presence || "open",
      sync_run_id: sync_run&.id
    }
    attrs[:decision_features] = decision_features unless decision_features.nil?
    review.assign_attributes(attrs)
    review.save!
  end

  def find_review
    MatchReview.find_or_initialize_by(
      user: user,
      source_service: source_payload.service,
      source_external_id: source_payload.external_id,
      target_service: target_service
    )
  end

  def review_candidate_payload(match, candidates)
    {
      "source" => track_payload_hash(source_payload),
      "candidates" => candidates.map { |candidate| track_payload_hash(candidate) },
      "recommended_candidate_id" => match.candidate.external_id,
      "confidence" => match.confidence,
      "method" => match.method
    }
  end

  def cached_ambiguous_payload(row)
    {
      "source" => track_payload_hash(source_payload),
      "candidates" => [ cached_candidate_payload(row) ],
      "recommended_candidate_id" => row.external_id_b,
      "confidence" => row.confidence,
      "method" => row.method
    }
  end

  def cached_candidate_payload(row)
    {
      "service" => row.service_b,
      "external_id" => row.external_id_b,
      "title" => nil,
      "artist" => nil,
      "album" => nil,
      "duration_ms" => nil,
      "isrc" => nil
    }
  end

  def track_payload_hash(payload)
    {
      "service" => payload.service,
      "external_id" => payload.external_id,
      "title" => payload.title,
      "artist" => payload.artist,
      "album" => payload.album,
      "duration_ms" => payload.duration_ms,
      "isrc" => payload.isrc
    }
  end

  def decision_features(cascade_match, match)
    return nil unless match.method == "llm"

    {
      "cascade" => match_summary(cascade_match),
      "llm" => {
        "model" => match.features["model"],
        "prompt_version" => match.features["prompt_version"],
        "prompt_hash" => match.features["prompt_hash"],
        "response" => match.features["llm_response"]
      }
    }
  end

  def match_summary(match)
    {
      "method" => match.method,
      "confidence" => match.confidence,
      "decision" => match.decision
    }
  end

  def cache_positive(match)
    Matching::MatchCacheWriter.call(result: match)
  end

  def cache_ambiguous(match)
    result = Matching::MatchResult.new(
      decision: "ambiguous",
      confidence: match.confidence,
      method: match.method,
      source: match.source,
      candidate: match.candidate,
      features: match.features,
      reason: match.reason
    )
    Matching::MatchCacheWriter.call(result: result)
  end

  def cache_negative(match, candidates: [], fallback_candidate: nil)
    candidate = match.candidate || llm_response_candidate(match, candidates) || fallback_candidate
    return if candidate.nil?

    result = Matching::MatchResult.new(
      decision: "negative",
      confidence: match.confidence,
      method: match.method,
      source: match.source,
      candidate: candidate,
      features: match.features,
      reason: match.reason
    )
    Matching::MatchCacheWriter.call(result: result)
  end

  def llm_response_candidate(match, candidates)
    candidate_id = match.features.dig("llm_response", "candidate_id")
    return nil if candidate_id.blank?

    candidates.find { |candidate| candidate.external_id == candidate_id.to_s }
  end
end

class CrossServiceMatchResolver < ApplicationService
  CANONICAL_SERVICE = "canonical"
  NEGATIVE_FRESHNESS = 30.days

  Result = Struct.new(:mapping, :reason, :match_result, keyword_init: true)

  def initialize(user:, canonical_track:, target_service:, target_client:, sync_run: nil)
    @user = user
    @canonical_track = canonical_track
    @target_service = target_service.to_s
    @target_client = target_client
    @sync_run = sync_run
  end

  def call
    existing = TrackMapping.find_by(canonical_track: canonical_track, service: target_service)
    return Result.new(mapping: existing, reason: :existing_mapping) if existing

    cached = cached_positive_mapping
    return Result.new(mapping: cached, reason: :cached_positive) if cached

    return Result.new(mapping: nil, reason: :review) if cached_ambiguous_review

    candidates = RemoteCandidateSearch.call(target_client: target_client, source_payload: source_payload)
    candidates = filter_fresh_negatives(candidates)
    return Result.new(mapping: nil, reason: :no_candidates) if candidates.empty?

    match = Matching::MatcherCascade.call(source: source_payload, candidates: candidates)

    if match.auto_apply? && match.candidate
      mapping = TrackMapping.create!(
        canonical_track: canonical_track,
        service: target_service,
        external_id: match.candidate.external_id,
        raw_metadata: match.candidate.raw
      )
      Result.new(mapping: mapping, reason: :auto_applied, match_result: match)
    elsif review_tier?(match)
      upsert_review(match, candidates)
      Result.new(mapping: nil, reason: :review, match_result: match)
    else
      cache_negative(match)
      Result.new(mapping: nil, reason: :no_match, match_result: match)
    end
  end

  private

  attr_reader :user, :canonical_track, :target_service, :target_client, :sync_run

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
      TrackMapping.create!(
        canonical_track: canonical_track,
        service: target_service,
        external_id: row.external_id_b,
        raw_metadata: {}
      )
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

  def upsert_review(match, candidates)
    review = find_review
    review.assign_attributes(
      candidate_payload: review_candidate_payload(match, candidates),
      status: review.status.presence || "open",
      sync_run_id: sync_run&.id
    )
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

  def cache_negative(match)
    return if match.candidate.nil?

    Matching::MatchCacheWriter.call(result: match)
  end
end

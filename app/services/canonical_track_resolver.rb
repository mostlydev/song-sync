class CanonicalTrackResolver < ApplicationService
  FUZZY_CANDIDATE_LIMIT = 50
  CANONICAL_SERVICE = "canonical"

  def initialize(service:, track_hash:)
    @service = service.to_s
    @track_hash = track_hash
  end

  def call
    existing_mapping = TrackMapping.find_by(service: @service, external_id: payload.external_id)
    return existing_mapping.canonical_track if existing_mapping

    match = Matching::MatcherCascade.call(source: payload, candidates: candidate_payloads)
    canonical_track = match.auto_apply? && match.candidate ? canonical_track_for(match.candidate) : create_canonical_track
    create_mapping!(canonical_track)
    canonical_track
  end

  private

  def payload
    @payload ||= Matching::TrackPayload.from_hash(service: @service, hash: @track_hash)
  end

  def candidate_payloads
    candidate_tracks.map { |track| payload_for(track) }
  end

  def candidate_tracks
    tracks = []
    tracks.concat(CanonicalTrack.where(isrc: payload.isrc).to_a) if payload.isrc.present?
    tracks.concat(CanonicalTrack.where(normalized_key: payload.normalized_key).to_a)
    tracks.concat(fuzzy_candidate_tracks)
    tracks.uniq(&:id)
  end

  def fuzzy_candidate_tracks
    first_token = TrackNormalization.normalize_title(payload.title).split.first
    return [] if first_token.blank?

    CanonicalTrack
      .where("normalized_key LIKE ?", "#{CanonicalTrack.sanitize_sql_like(first_token)}%")
      .limit(FUZZY_CANDIDATE_LIMIT)
      .to_a
  end

  def payload_for(track)
    Matching::TrackPayload.new(
      service: CANONICAL_SERVICE,
      external_id: track.id.to_s,
      title: track.title,
      artist: track.artist,
      album: track.album,
      duration_ms: track.duration_ms,
      isrc: track.isrc,
      raw: track.metadata || {}
    )
  end

  def canonical_track_for(candidate)
    CanonicalTrack.find(candidate.external_id)
  end

  def create_canonical_track
    CanonicalTrack.create!(
      title: payload.title,
      artist: payload.artist,
      album: payload.album,
      duration_ms: payload.duration_ms,
      isrc: payload.isrc
    )
  end

  def create_mapping!(canonical_track)
    TrackMapping.create!(
      canonical_track: canonical_track,
      service: @service,
      external_id: payload.external_id,
      raw_metadata: payload.raw
    )
  end
end

module ReviewQueue
  class Resolver < ApplicationService
    class AlreadyClosed < StandardError; end
    class InvalidCandidate < StandardError; end
    class Conflict < StandardError; end

    def initialize(review_id:, chosen_external_id:)
      @review_id = review_id
      @chosen_external_id = chosen_external_id.to_s
    end

    def call
      review = MatchReview.find(review_id)
      review.with_lock do
        raise AlreadyClosed, "match_review #{review.id} is #{review.status}" unless review.status == "open"
        raise InvalidCandidate, "#{chosen_external_id} is not a candidate for match_review #{review.id}" unless review.candidate_id_present?(chosen_external_id)

        canonical_track = CanonicalTrack.find(review.source_external_id)
        existing = TrackMapping.find_by(service: review.target_service, external_id: chosen_external_id)
        if existing && existing.canonical_track_id != canonical_track.id
          raise Conflict, "#{review.target_service}:#{chosen_external_id} already maps to canonical_track #{existing.canonical_track_id}"
        end

        TrackMapping.find_or_create_by!(
          canonical_track: canonical_track,
          service: review.target_service,
          external_id: chosen_external_id
        ) do |mapping|
          mapping.raw_metadata = chosen_candidate(review)
        end
        Matching::MatchCacheWriter.call(result: match_result(review: review, canonical_track: canonical_track))
        review.update!(status: "resolved", chosen_external_id: chosen_external_id)
      end
      review
    end

    private

    attr_reader :review_id, :chosen_external_id

    def match_result(review:, canonical_track:)
      Matching::MatchResult.new(
        decision: "same",
        confidence: 1.0,
        method: "manual",
        source: source_payload(canonical_track),
        candidate: candidate_payload(review),
        features: {}
      )
    end

    def source_payload(canonical_track)
      Matching::TrackPayload.new(
        service: "canonical",
        external_id: canonical_track.id.to_s,
        title: canonical_track.title,
        artist: canonical_track.artist,
        album: canonical_track.album,
        duration_ms: canonical_track.duration_ms,
        isrc: canonical_track.isrc,
        raw: canonical_track.metadata || {}
      )
    end

    def candidate_payload(review)
      candidate = chosen_candidate(review)
      Matching::TrackPayload.new(
        service: review.target_service,
        external_id: chosen_external_id,
        title: candidate["title"],
        artist: candidate["artist"],
        album: candidate["album"],
        duration_ms: candidate["duration_ms"],
        isrc: candidate["isrc"],
        raw: candidate
      )
    end

    def chosen_candidate(review)
      review.candidates.find { |candidate| candidate["external_id"].to_s == chosen_external_id } || {}
    end
  end
end

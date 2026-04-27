module ReviewQueue
  class Rejector < ApplicationService
    class AlreadyClosed < StandardError; end
    class NoRecommendedCandidate < StandardError; end

    def initialize(review_id:)
      @review_id = review_id
    end

    def call
      review = MatchReview.find(review_id)
      review.with_lock do
        raise AlreadyClosed, "match_review #{review.id} is #{review.status}" unless review.status == "open"

        recommended = review.recommended_candidate
        raise NoRecommendedCandidate, "match_review #{review.id} has no recommended candidate to reject" if recommended.nil?

        canonical_track = CanonicalTrack.find(review.source_external_id)
        Matching::MatchCacheWriter.call(result: match_result(review: review, canonical_track: canonical_track,
                                                              recommended: recommended))
        review.update!(status: "rejected")
      end
      review
    end

    private

    attr_reader :review_id

    def match_result(review:, canonical_track:, recommended:)
      Matching::MatchResult.new(
        decision: "negative",
        confidence: 0.0,
        method: "manual",
        source: source_payload(canonical_track),
        candidate: candidate_payload(review.target_service, recommended),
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

    def candidate_payload(target_service, recommended)
      Matching::TrackPayload.new(
        service: target_service,
        external_id: recommended["external_id"],
        title: recommended["title"],
        artist: recommended["artist"],
        album: recommended["album"],
        duration_ms: recommended["duration_ms"],
        isrc: recommended["isrc"],
        raw: recommended
      )
    end
  end
end

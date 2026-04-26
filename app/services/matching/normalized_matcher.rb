module Matching
  module NormalizedMatcher
    SAME_CONFIDENCE = 0.98
    AMBIGUOUS_CONFIDENCE = 0.85
    ARTIST_OVERLAP_FLOOR = 0.5

    module_function

    def call(source:, candidates:)
      key_matches = candidates.select { |candidate| candidate.normalized_key == source.normalized_key }
      return no_match(source: source, reason: "no normalized key match") if key_matches.empty?

      candidate, features = best_match(source, key_matches)

      if features[:artist_overlap] < ARTIST_OVERLAP_FLOOR
        MatchResult.new(
          decision: "negative",
          confidence: 0.0,
          method: "normalized",
          source: source,
          candidate: candidate,
          features: features,
          reason: "normalized key matched but primary artist did not overlap"
        )
      elsif !features[:duration_within_3s]
        MatchResult.new(
          decision: "ambiguous",
          confidence: AMBIGUOUS_CONFIDENCE,
          method: "normalized",
          source: source,
          candidate: candidate,
          features: features,
          reason: "normalized key matched but duration delta exceeded 3s"
        )
      else
        MatchResult.new(
          decision: "same",
          confidence: SAME_CONFIDENCE,
          method: "normalized",
          source: source,
          candidate: candidate,
          features: features,
          reason: "normalized title/artist match within duration tolerance"
        )
      end
    end

    def best_match(source, candidates)
      candidates
        .map { |candidate| [ candidate, FeatureExtractor.call(source: source, candidate: candidate) ] }
        .max_by { |_candidate, features| [ features[:artist_overlap], features[:duration_within_3s] ? 1 : 0, -features[:duration_delta_ms] ] }
    end

    def no_match(source:, reason:)
      MatchResult.new(
        decision: "negative",
        confidence: 0.0,
        method: "normalized",
        source: source,
        features: {},
        reason: reason
      )
    end
    private_class_method :best_match, :no_match
  end
end

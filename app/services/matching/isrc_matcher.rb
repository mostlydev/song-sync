module Matching
  module IsrcMatcher
    module_function

    def call(source:, candidates:)
      return no_match(source: source, reason: "missing source ISRC") if source.isrc.blank?

      matches = candidates.select { |candidate| same_isrc?(source, candidate) }
      return no_match(source: source, reason: "no candidate ISRC match") if matches.empty?

      candidate, features = best_match(source, matches)
      if contradictory?(features)
        MatchResult.new(
          decision: "ambiguous",
          confidence: 0.8,
          method: "isrc",
          source: source,
          candidate: candidate,
          features: features,
          reason: "matching ISRC with contradictory metadata"
        )
      else
        MatchResult.new(
          decision: "same",
          confidence: 1.0,
          method: "isrc",
          source: source,
          candidate: candidate,
          features: features,
          reason: "exact ISRC match"
        )
      end
    end

    def best_match(source, candidates)
      candidates
        .map { |candidate| [ candidate, FeatureExtractor.call(source: source, candidate: candidate) ] }
        .max_by { |_candidate, features| [ features[:artist_overlap], features[:title_similarity] ] }
    end

    def same_isrc?(source, candidate)
      candidate.isrc.present? && normalize_isrc(candidate.isrc) == normalize_isrc(source.isrc)
    end

    def contradictory?(features)
      features[:artist_overlap].to_f.zero? && features[:title_similarity].to_f < 0.5
    end

    def no_match(source:, reason:)
      MatchResult.new(
        decision: "negative",
        confidence: 0.0,
        method: "isrc",
        source: source,
        features: {},
        reason: reason
      )
    end

    def normalize_isrc(isrc)
      isrc.to_s.upcase.strip
    end
    private_class_method :best_match, :same_isrc?, :contradictory?, :no_match, :normalize_isrc
  end
end

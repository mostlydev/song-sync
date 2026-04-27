module Matching
  module FuzzyMatcher
    TOP_CANDIDATE_MARGIN = CandidateRanker::TOP_CANDIDATE_MARGIN
    SUBSTITUTE_VARIANTS = CandidateRanker::SUBSTITUTE_VARIANTS

    module_function

    def call(source:, candidates:)
      return no_match(source: source, reason: "no candidates") if candidates.empty?

      ranked = CandidateRanker.rank(source: source, candidates: candidates)
      best = ranked.first
      margin = best[:score] - ranked.fetch(1, { score: 0.0 })[:score]
      features = best[:features].merge(score: best[:score], top_candidate_margin: margin)
      decision = decision_for(score: best[:score], margin: margin, features: features)

      MatchResult.new(
        decision: decision,
        confidence: best[:score],
        method: "fuzzy",
        source: source,
        candidate: best[:payload],
        features: features,
        reason: reason_for(decision)
      )
    end

    def decision_for(score:, margin:, features:)
      return "negative" if score < MatchResult::REVIEW_FLOOR
      return "ambiguous" if margin < TOP_CANDIDATE_MARGIN
      return "substitute" if substitute?(features) && score >= MatchResult::AUTO_APPLY_SUBSTITUTE
      return "same" if score >= MatchResult::AUTO_APPLY_FUZZY

      "ambiguous"
    end

    def substitute?(features)
      SUBSTITUTE_VARIANTS.any? { |variant| features.dig(:variants, variant) }
    end

    def reason_for(decision)
      case decision
      when "same" then "fuzzy score above auto-apply threshold"
      when "substitute" then "fuzzy score supports acceptable substitute"
      when "ambiguous" then "fuzzy score requires review"
      else "fuzzy score below reject threshold"
      end
    end

    def no_match(source:, reason:)
      MatchResult.new(
        decision: "negative",
        confidence: 0.0,
        method: "fuzzy",
        source: source,
        features: {},
        reason: reason
      )
    end
    private_class_method :decision_for, :substitute?, :reason_for, :no_match
  end
end

module Matching
  module MatcherCascade
    TIER_ORDER = [ IsrcMatcher, NormalizedMatcher, FuzzyMatcher ].freeze

    module_function

    def call(source:, candidates:)
      last_result = nil
      TIER_ORDER.each do |tier|
        result = tier.call(source: source, candidates: candidates)
        return result if result.auto_apply?

        last_result = result if interesting?(result, last_result)
      end
      last_result || negative_result(source: source)
    end

    def interesting?(result, current)
      return true if current.nil?
      return true if result.decision == "ambiguous" && current.decision == "negative"
      return true if result.candidate && current.candidate.nil?

      false
    end

    def negative_result(source:)
      MatchResult.new(
        decision: "negative",
        confidence: 0.0,
        method: "fuzzy",
        source: source,
        features: {},
        reason: "no tier produced a confident match"
      )
    end
    private_class_method :interesting?, :negative_result
  end
end

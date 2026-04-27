module Matching
  class MatchResult
    AUTO_APPLY_EXACT = 0.97
    AUTO_APPLY_FUZZY = 0.92
    AUTO_APPLY_SUBSTITUTE = 0.95
    REVIEW_FLOOR = 0.75

    attr_reader :decision, :confidence, :method, :source, :candidate, :features, :reason

    def initialize(decision:, confidence:, method:, source:, candidate: nil, features: {}, reason: nil)
      @decision = decision.to_s
      @confidence = confidence.to_f
      @method = method.to_s
      @source = source
      @candidate = candidate
      @features = features || {}
      @reason = reason
      freeze
    end

    def auto_apply?
      case decision
      when "same"
        threshold = (method == "fuzzy" || method == "llm") ? AUTO_APPLY_FUZZY : AUTO_APPLY_EXACT
        confidence >= threshold
      when "substitute"
        confidence >= AUTO_APPLY_SUBSTITUTE
      else
        false
      end
    end
  end
end

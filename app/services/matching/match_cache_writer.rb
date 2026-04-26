module Matching
  module MatchCacheWriter
    module_function

    def call(result:)
      return nil if result.candidate.nil?

      entry = MatchCache.find_decision(
        service_a: result.source.service,
        external_id_a: result.source.external_id,
        service_b: result.candidate.service,
        external_id_b: result.candidate.external_id
      )
      attributes = attributes_for(result)

      if entry
        entry.update!(attributes)
        entry
      else
        MatchCache.create!(attributes)
      end
    end

    def attributes_for(result)
      {
        service_a: result.source.service,
        external_id_a: result.source.external_id,
        service_b: result.candidate.service,
        external_id_b: result.candidate.external_id,
        decision: result.decision,
        confidence: result.confidence,
        method: result.method,
        resolved_at: Time.current,
        features: result.features
      }
    end
    private_class_method :attributes_for
  end
end

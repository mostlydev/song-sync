class MatchCache < ApplicationRecord
  DECISIONS = %w[same substitute negative ambiguous].freeze
  METHODS = %w[isrc normalized fuzzy llm manual].freeze

  serialize :features, coder: JSON

  validates :decision, inclusion: { in: DECISIONS }
  validates :method, inclusion: { in: METHODS }

  def self.find_decision(service_a:, external_id_a:, service_b:, external_id_b:)
    where(service_a: service_a, external_id_a: external_id_a,
          service_b: service_b, external_id_b: external_id_b)
      .or(where(service_a: service_b, external_id_a: external_id_b,
                service_b: service_a, external_id_b: external_id_a))
      .first
  end
end

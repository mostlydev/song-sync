class MatchReview < ApplicationRecord
  STATUSES = %w[open resolved rejected].freeze

  belongs_to :user

  serialize :candidate_payload, coder: JSON
  serialize :decision_features, coder: JSON

  validates :status, inclusion: { in: STATUSES }
  validates :source_service, :source_external_id, :target_service, presence: true

  def source
    payload.fetch("source", {})
  end

  def candidates
    Array(payload["candidates"])
  end

  def recommended_candidate
    recommended_id = payload["recommended_candidate_id"].to_s
    candidates.find { |candidate| candidate["external_id"].to_s == recommended_id }
  end

  def candidate_id_present?(external_id)
    candidates.any? { |candidate| candidate["external_id"].to_s == external_id.to_s }
  end

  private

  def payload
    candidate_payload || {}
  end
end

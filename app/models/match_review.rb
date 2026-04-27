class MatchReview < ApplicationRecord
  STATUSES = %w[open resolved rejected].freeze

  belongs_to :user

  serialize :candidate_payload, coder: JSON
  serialize :decision_features, coder: JSON

  validates :status, inclusion: { in: STATUSES }
  validates :source_service, :source_external_id, :target_service, presence: true
end

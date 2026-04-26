class SyncRunService < ApplicationRecord
  STATUSES = %w[running success skipped failure].freeze

  belongs_to :sync_run

  validates :status, inclusion: { in: STATUSES }
  validates :service, presence: true
end

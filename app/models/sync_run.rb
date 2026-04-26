class SyncRun < ApplicationRecord
  STATUSES = %w[running success partial_failure failure].freeze
  TRIGGERS = %w[manual scheduled api].freeze

  belongs_to :user
  has_many :sync_run_services, dependent: :destroy
  has_many :sync_actions, dependent: :destroy

  serialize :summary, coder: JSON

  validates :status, inclusion: { in: STATUSES }
  validates :trigger, inclusion: { in: TRIGGERS }
end

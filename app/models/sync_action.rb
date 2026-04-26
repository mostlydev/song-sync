class SyncAction < ApplicationRecord
  STATUSES = %w[pending success failure skipped].freeze

  belongs_to :sync_run
  belongs_to :user
  belongs_to :canonical_playlist, optional: true
  belongs_to :canonical_track, optional: true

  validates :status, inclusion: { in: STATUSES }
  validates :action_type, presence: true
end

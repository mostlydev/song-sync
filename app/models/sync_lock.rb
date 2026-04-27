class SyncLock < ApplicationRecord
  belongs_to :user

  validates :holder_id, :acquired_at, :expires_at, presence: true
end

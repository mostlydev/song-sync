class PlaylistMapping < ApplicationRecord
  belongs_to :user
  belongs_to :canonical_playlist
  serialize :metadata, coder: JSON

  validates :service, :external_id, presence: true
  validate :user_matches_canonical_playlist

  private

  def user_matches_canonical_playlist
    return if canonical_playlist.nil? || user_id == canonical_playlist.user_id
    errors.add(:user_id, "must match canonical_playlist.user_id")
  end
end

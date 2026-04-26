class User < ApplicationRecord
  has_many :service_accounts, dependent: :destroy
  has_many :canonical_playlists, dependent: :destroy
  has_many :playlist_mappings, dependent: :destroy
  has_many :match_reviews, dependent: :destroy
  has_many :sync_runs, dependent: :destroy
  has_many :sync_actions, dependent: :destroy

  validates :email, presence: true, uniqueness: true

  def self.local
    find_or_create_by!(email: "local@song-sync.invalid") { |user| user.local_only = true }
  end
end

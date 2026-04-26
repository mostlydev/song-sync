class CanonicalPlaylist < ApplicationRecord
  belongs_to :user
  has_many :playlist_mappings, dependent: :destroy
  has_many :canonical_playlist_tracks, dependent: :destroy
  has_many :canonical_tracks, through: :canonical_playlist_tracks

  serialize :metadata, coder: JSON

  validates :name, presence: true
end

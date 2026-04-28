class CanonicalTrack < ApplicationRecord
  has_many :track_mappings, dependent: :destroy
  has_many :canonical_playlist_tracks, dependent: :destroy

  serialize :metadata, coder: JSON

  before_validation :compute_normalized_key

  validates :title, :artist, presence: true

  private

  def compute_normalized_key
    self.normalized_key = TrackNormalization.key_for(title: title, artist: artist)
  end
end

class CanonicalPlaylistTrack < ApplicationRecord
  belongs_to :canonical_playlist
  belongs_to :canonical_track
  validates :source_service, presence: true
end

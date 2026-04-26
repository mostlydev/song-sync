class TrackMapping < ApplicationRecord
  belongs_to :canonical_track

  serialize :raw_metadata, coder: JSON

  validates :service, :external_id, presence: true
  validates :external_id, uniqueness: { scope: :service }
end

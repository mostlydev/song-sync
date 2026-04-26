FactoryBot.define do
  factory :canonical_playlist do
    user
    sequence(:name) { |n| "Playlist #{n}" }
    is_liked { false }
    sync_enabled { true }
  end
end

FactoryBot.define do
  factory :canonical_track do
    sequence(:title) { |n| "Track #{n}" }
    artist { "Artist" }
    duration_ms { 200_000 }
  end
end

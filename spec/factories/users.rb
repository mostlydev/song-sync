FactoryBot.define do
  factory :user do
    sequence(:email) { |n| "user#{n}@example.com" }
    local_only { false }
  end
end

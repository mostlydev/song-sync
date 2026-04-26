FactoryBot.define do
  factory :service_account do
    user
    service { "spotify" }
    credentials { { access_token: "test", refresh_token: "test", expires_at: 1.hour.from_now.to_i } }
    status { "active" }
    external_user_id { "spotify_user_123" }
  end
end

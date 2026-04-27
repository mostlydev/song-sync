require "rails_helper"

RSpec.describe RateLimiter do
  before { described_class.reset! }

  describe "token bucket throttling" do
    it "permits up to rate_per_second calls without sleeping, then sleeps to maintain rate" do
      sleep_durations = []
      bucket = described_class.for(user_id: 1, service: "spotify", rate_per_second: 5)
      bucket.instance_variable_set(:@sleep_proc, ->(d) { sleep_durations << d })

      6.times { bucket.throttle { } }

      expect(sleep_durations.compact.sum).to be_within(0.01).of(0.2).or be >= 0.2
    end

    it "isolates buckets per (user, service)" do
      a = described_class.for(user_id: 1, service: "spotify")
      b = described_class.for(user_id: 1, service: "ytm")
      c = described_class.for(user_id: 2, service: "spotify")

      expect(a).not_to eq(b)
      expect(a).not_to eq(c)
      expect(a).to eq(described_class.for(user_id: 1, service: "spotify"))
    end

    it "yields and returns the block's value" do
      bucket = described_class.for(user_id: 99, service: "x", rate_per_second: 1000)
      bucket.instance_variable_set(:@sleep_proc, ->(_d) { })

      expect(bucket.throttle { 42 }).to eq(42)
    end
  end

  describe "client integration" do
    it "is invoked by SpotifyClient on outgoing requests" do
      user = create(:user)
      account = create(:service_account, user: user, service: "spotify",
                        credentials: { access_token: "tok", refresh_token: "ref",
                                       expires_at: 1.hour.from_now.to_i })
      stub_request(:get, %r{api.spotify.com/v1/me/playlists}).to_return(
        status: 200, body: { items: [], next: nil }.to_json,
        headers: { "Content-Type" => "application/json" }
      )

      bucket = described_class.for(user_id: user.id, service: "spotify")
      expect(bucket).to receive(:throttle).at_least(:once).and_call_original

      SpotifyClient.new(service_account: account).list_playlists
    end

    it "is invoked by SpotifyClient on search and write requests" do
      user = create(:user)
      account = create(:service_account, user: user, service: "spotify",
                        credentials: { access_token: "tok", refresh_token: "ref",
                                       expires_at: 1.hour.from_now.to_i })
      stub_request(:get, %r{api.spotify.com/v1/search}).to_return(
        status: 200, body: { tracks: { items: [] } }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      stub_request(:get, "https://api.spotify.com/v1/me").to_return(
        status: 200, body: { id: "spotify-user" }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      stub_request(:post, "https://api.spotify.com/v1/users/spotify-user/playlists").to_return(
        status: 201, body: { id: "playlist-1", name: "New" }.to_json,
        headers: { "Content-Type" => "application/json" }
      )

      bucket = described_class.for(user_id: user.id, service: "spotify")
      expect(bucket).to receive(:throttle).at_least(3).times.and_call_original

      client = SpotifyClient.new(service_account: account)
      client.search_tracks(query: "needle")
      client.create_playlist(name: "New")
    end

    it "is invoked by YtmClient via the helper runner" do
      user = create(:user)
      account = create(:service_account, user: user, service: "ytm",
                        credentials: { auth_type: "browser", auth_json: "{}", fixture: true })

      bucket = described_class.for(user_id: user.id, service: "ytm")
      expect(bucket).to receive(:throttle).at_least(:once).and_call_original

      YtmClient.new(service_account: account).list_playlists
    end
  end
end

require "rails_helper"

RSpec.describe SpotifyClient, vcr: true do
  let(:user) { create(:user) }
  let(:account) do
    create(:service_account, user: user, service: "spotify",
                             credentials: {
                               access_token: ENV.fetch("SPOTIFY_ACCESS_TOKEN", "test-access"),
                               refresh_token: ENV.fetch("SPOTIFY_REFRESH_TOKEN", "test-refresh"),
                               expires_at: 1.hour.from_now.to_i
                             })
  end

  subject(:client) { described_class.new(service_account: account) }

  describe "#list_playlists", vcr: { cassette_name: "spotify/list_playlists" } do
    it "returns normalized playlist hashes and follows pagination" do
      stub_spotify_get("/me/playlists?limit=50", {
        items: [
          playlist_payload(id: "playlist-1", name: "Road songs", track_count: 12)
        ],
        next: "https://api.spotify.com/v1/me/playlists?offset=50&limit=50"
      })
      stub_spotify_url("https://api.spotify.com/v1/me/playlists?offset=50&limit=50", {
        items: [
          playlist_payload(id: "playlist-2", name: "Kitchen songs", track_count: 8)
        ],
        next: nil
      })

      result = client.list_playlists

      expect(result).to contain_exactly(
        include(external_id: "playlist-1", name: "Road songs", track_count: 12, owner_id: "owner-1"),
        include(external_id: "playlist-2", name: "Kitchen songs", track_count: 8, owner_id: "owner-1")
      )
    end
  end

  describe "#list_playlist_tracks", vcr: { cassette_name: "spotify/list_playlist_tracks" } do
    it "returns normalized track hashes with external_id, title, artist, duration_ms, and isrc" do
      stub_spotify_get("/playlists/playlist-1/items?limit=50", {
        items: [
          { item: track_payload(id: "track-1", name: "Song One", isrc: "USRC17607839") },
          { track: nil }
        ],
        next: nil
      })

      tracks = client.list_playlist_tracks(playlist_external_id: "playlist-1")

      expect(tracks).to contain_exactly(
        include(
          external_id: "track-1",
          title: "Song One",
          artist: "First Artist, Second Artist",
          album: "First Album",
          duration_ms: 241_000,
          isrc: "USRC17607839"
        )
      )
    end
  end

  describe "#liked_tracks", vcr: { cassette_name: "spotify/liked_tracks" } do
    it "returns the user's saved tracks as normalized track hashes" do
      stub_spotify_get("/me/tracks?limit=50", {
        items: [
          { track: track_payload(id: "liked-1", name: "Liked Song") }
        ],
        next: nil
      })

      tracks = client.liked_tracks

      expect(tracks).to contain_exactly(
        include(external_id: "liked-1", title: "Liked Song")
      )
    end
  end

  describe "#search_tracks", vcr: false do
    it "returns normalized track candidates from Spotify search" do
      stub_request(:get, "https://api.spotify.com/v1/search")
        .with(query: hash_including("q" => "Wonderwall Oasis", "type" => "track", "limit" => "20"),
              headers: { "Authorization" => "Bearer test-access" })
        .to_return(status: 200, body: {
          tracks: {
            items: [ track_payload(id: "track-search-1", name: "Wonderwall") ]
          }
        }.to_json, headers: { "Content-Type" => "application/json" })

      results = client.search_tracks(query: "Wonderwall Oasis", limit: 20)

      expect(results).to contain_exactly(include(external_id: "track-search-1", title: "Wonderwall"))
    end

    it "backs off and retries 429 responses using Retry-After" do
      sleeps = []
      progress = []
      request = stub_request(:get, "https://api.spotify.com/v1/search")
        .with(query: hash_including("q" => "Wonderwall Oasis", "type" => "track", "limit" => "20"),
              headers: { "Authorization" => "Bearer test-access" })
        .to_return(
          { status: 429, body: "Too many requests", headers: { "Retry-After" => "2" } },
          { status: 200, body: {
            tracks: { items: [ track_payload(id: "track-search-1", name: "Wonderwall") ] }
          }.to_json, headers: { "Content-Type" => "application/json" } }
        )

      retrying_client = described_class.new(
        service_account: account,
        sleep_proc: ->(duration) { sleeps << duration },
        progress: ->(message) { progress << message }
      )
      results = retrying_client.search_tracks(query: "Wonderwall Oasis", limit: 20)

      expect(results).to contain_exactly(include(external_id: "track-search-1", title: "Wonderwall"))
      expect(sleeps).to eq([ 2.0 ])
      expect(progress).to eq([ "    spotify: rate limited; retrying in 2s (attempt 1/3)" ])
      expect(request).to have_been_requested.twice
    end

    it "caps excessive Retry-After values before sleeping" do
      sleeps = []
      progress = []
      request = stub_request(:get, "https://api.spotify.com/v1/search")
        .with(query: hash_including("q" => "Wonderwall Oasis", "type" => "track", "limit" => "20"),
              headers: { "Authorization" => "Bearer test-access" })
        .to_return(
          { status: 429, body: "Too many requests", headers: { "Retry-After" => "38469" } },
          { status: 429, body: "Too many requests", headers: { "Retry-After" => "38469" } },
          { status: 429, body: "Too many requests", headers: { "Retry-After" => "38469" } },
          { status: 429, body: "Too many requests", headers: { "Retry-After" => "38469" } }
        )

      retrying_client = described_class.new(
        service_account: account,
        sleep_proc: ->(duration) { sleeps << duration },
        progress: ->(message) { progress << message }
      )

      expect {
        retrying_client.search_tracks(query: "Wonderwall Oasis", limit: 20)
      }.to raise_error(SpotifyClient::ApiError) { |error| expect(error.status).to eq(429) }
      expect(sleeps).to eq([ 5.0, 5.0, 5.0 ])
      expect(progress.first).to eq("    spotify: rate limited; retrying in 5s; Spotify requested 38469s (attempt 1/3)")
      expect(request).to have_been_requested.times(4)
    end
  end

  describe "token refresh", vcr: false do
    it "refreshes expired credentials before a request" do
      expired = create(:service_account, user: user, service: "spotify",
        credentials: { access_token: "old", refresh_token: "refresh", expires_at: 1.hour.ago.to_i })

      stub_request(:post, "https://accounts.spotify.com/api/token")
        .to_return(status: 200, body: { access_token: "new", expires_in: 3600 }.to_json,
                   headers: { "Content-Type" => "application/json" })
      stub_request(:get, "https://api.spotify.com/v1/me/playlists?limit=50")
        .with(headers: { "Authorization" => "Bearer new" })
        .to_return(status: 200, body: { items: [], next: nil }.to_json,
                   headers: { "Content-Type" => "application/json" })

      SpotifyClient.new(service_account: expired, client_id: "cid").list_playlists
      expect(expired.reload.credentials["access_token"]).to eq("new")
    end
  end

  def stub_spotify_get(path, body)
    stub_spotify_url("https://api.spotify.com/v1#{path}", body)
  end

  def stub_spotify_url(url, body)
    stub_request(:get, url)
      .with(headers: { "Authorization" => "Bearer test-access" })
      .to_return(status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" })
  end

  def playlist_payload(id:, name:, track_count:)
    {
      id: id,
      name: name,
      description: "#{name} description",
      items: { total: track_count },
      owner: { id: "owner-1" }
    }
  end

  def track_payload(id:, name:, isrc: "USRC17607840")
    {
      id: id,
      name: name,
      artists: [ { name: "First Artist" }, { name: "Second Artist" } ],
      album: { name: "First Album" },
      duration_ms: 241_000,
      external_ids: { isrc: isrc }
    }
  end
end

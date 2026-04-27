require "rails_helper"

RSpec.describe SpotifyClient, "write endpoints" do
  let(:user) { create(:user) }
  let(:account) do
    create(:service_account, user: user, service: "spotify",
                              credentials: { access_token: "tok", refresh_token: "ref",
                                             expires_at: 1.hour.from_now.to_i })
  end
  subject(:client) { described_class.new(service_account: account) }

  describe "#create_playlist" do
    it "calls POST /users/{user_id}/playlists and returns the new external_id" do
      stub_request(:get, "https://api.spotify.com/v1/me")
        .with(headers: { "Authorization" => "Bearer tok" })
        .to_return(status: 200, body: { id: "spotify-user-1" }.to_json,
                   headers: { "Content-Type" => "application/json" })
      stub_request(:post, "https://api.spotify.com/v1/users/spotify-user-1/playlists")
        .with(headers: { "Authorization" => "Bearer tok" },
              body: hash_including("name" => "Road Trip", "public" => false, "description" => "Drive"))
        .to_return(status: 201, body: { id: "new-playlist-id", name: "Road Trip" }.to_json,
                   headers: { "Content-Type" => "application/json" })

      result = client.create_playlist(name: "Road Trip", description: "Drive")

      expect(result).to eq(external_id: "new-playlist-id", name: "Road Trip")
    end

    it "caches the /me lookup across multiple create_playlist calls" do
      me_stub = stub_request(:get, "https://api.spotify.com/v1/me")
        .to_return(status: 200, body: { id: "spotify-user-1" }.to_json,
                   headers: { "Content-Type" => "application/json" })
      stub_request(:post, %r{https://api.spotify.com/v1/users/spotify-user-1/playlists})
        .to_return(status: 201, body: { id: "p1" }.to_json,
                   headers: { "Content-Type" => "application/json" })

      client.create_playlist(name: "First")
      client.create_playlist(name: "Second")

      expect(me_stub).to have_been_requested.once
    end

    it "accepts the uniform privacy keyword used by the orchestrator" do
      stub_request(:get, "https://api.spotify.com/v1/me")
        .to_return(status: 200, body: { id: "spotify-user-1" }.to_json,
                   headers: { "Content-Type" => "application/json" })
      stub_request(:post, "https://api.spotify.com/v1/users/spotify-user-1/playlists")
        .with(body: hash_including("name" => "Private List", "public" => false))
        .to_return(status: 201, body: { id: "private-playlist", name: "Private List" }.to_json,
                   headers: { "Content-Type" => "application/json" })

      result = client.create_playlist(name: "Private List", privacy: "PRIVATE")

      expect(result).to include(external_id: "private-playlist")
    end
  end

  describe "#add_tracks_to_playlist" do
    it "POSTs uris in batches of at most 100" do
      ids = Array.new(250) { |i| "track#{i}" }
      stub = stub_request(:post, "https://api.spotify.com/v1/playlists/pl1/tracks")
        .to_return(status: 201, body: { snapshot_id: "snap" }.to_json,
                   headers: { "Content-Type" => "application/json" })

      client.add_tracks_to_playlist(playlist_external_id: "pl1", track_external_ids: ids)

      expect(stub).to have_been_requested.times(3)
    end

    it "no-ops when track ids are empty" do
      stub = stub_request(:post, "https://api.spotify.com/v1/playlists/pl1/tracks")
      expect {
        client.add_tracks_to_playlist(playlist_external_id: "pl1", track_external_ids: [])
      }.not_to raise_error
      expect(stub).not_to have_been_requested
    end

    it "raises SpotifyClient::ApiError on non-2xx response" do
      stub_request(:post, "https://api.spotify.com/v1/playlists/pl1/tracks")
        .to_return(status: 403, body: %({"error":{"status":403}}))

      expect {
        client.add_tracks_to_playlist(playlist_external_id: "pl1", track_external_ids: [ "t1" ])
      }.to raise_error(SpotifyClient::ApiError) { |e| expect(e.status).to eq(403) }
    end
  end

  describe "#add_to_liked" do
    it "PUTs ids in batches of at most 50" do
      ids = Array.new(125) { |i| "track#{i}" }
      stub = stub_request(:put, %r{https://api.spotify.com/v1/me/tracks})
        .to_return(status: 200, body: "")

      client.add_to_liked(track_external_ids: ids)

      expect(stub).to have_been_requested.times(3)
    end

    it "no-ops when ids are empty" do
      stub = stub_request(:put, %r{https://api.spotify.com/v1/me/tracks})
      client.add_to_liked(track_external_ids: [])
      expect(stub).not_to have_been_requested
    end
  end
end

require "rails_helper"

RSpec.describe SpotifyCanonicalizer do
  let(:user) { create(:user) }
  let(:service_account) { create(:service_account, user: user, service: "spotify") }

  let(:road_trip_playlist) { { external_id: "sp:pl:1", name: "Road Trip", description: "drive", track_count: 2, owner_id: "owner" } }
  let(:road_trip_tracks) do
    [
      { external_id: "sp:t:1", title: "Wonderwall", artist: "Oasis", album: "Morning Glory", duration_ms: 258_000, isrc: "GBQCP1400108", raw: { "id" => "sp:t:1" } },
      { external_id: "sp:t:2", title: "Yesterday", artist: "Beatles", album: "Help!", duration_ms: 125_000, isrc: nil, raw: { "id" => "sp:t:2" } }
    ]
  end
  let(:liked_tracks) do
    [
      { external_id: "sp:t:3", title: "Imagine", artist: "John Lennon", album: "Imagine", duration_ms: 183_000, isrc: nil, raw: { "id" => "sp:t:3" } }
    ]
  end

  let(:fake_client) do
    instance_double("SpotifyClient",
      list_playlists: [ road_trip_playlist ],
      list_playlist_tracks: road_trip_tracks,
      liked_tracks: liked_tracks)
  end

  it "creates canonical playlist + mapping for each Spotify playlist" do
    described_class.call(user: user, service_account: service_account, client: fake_client)

    playlist = CanonicalPlaylist.find_by(user: user, name: "Road Trip")
    expect(playlist).to be_present
    expect(playlist.is_liked).to eq(false)
    mapping = PlaylistMapping.find_by!(canonical_playlist: playlist, service: "spotify")
    expect(mapping.external_id).to eq("sp:pl:1")
  end

  it "creates a single liked pseudo-playlist with external_id 'liked' and name 'Liked Songs'" do
    described_class.call(user: user, service_account: service_account, client: fake_client)

    liked = CanonicalPlaylist.find_by!(user: user, is_liked: true)
    expect(liked.name).to eq("Liked Songs")
    mapping = PlaylistMapping.find_by!(canonical_playlist: liked, service: "spotify")
    expect(mapping.external_id).to eq("liked")
  end

  it "resolves tracks through CanonicalTrackResolver and inserts playlist-track rows" do
    described_class.call(user: user, service_account: service_account, client: fake_client)

    playlist = CanonicalPlaylist.find_by!(user: user, name: "Road Trip")
    expect(playlist.canonical_tracks.pluck(:title)).to contain_exactly("Wonderwall", "Yesterday")
    cpt = CanonicalPlaylistTrack.find_by!(canonical_playlist: playlist, canonical_track: CanonicalTrack.find_by(title: "Wonderwall"))
    expect(cpt.source_service).to eq("spotify")
    expect(cpt.source_external_id).to eq("sp:t:1")
    expect(cpt.first_seen_at).to be_present
    expect(cpt.source_sync_run_id).to be_present
  end

  it "is idempotent across repeated runs" do
    described_class.call(user: user, service_account: service_account, client: fake_client)
    described_class.call(user: user, service_account: service_account, client: fake_client)

    expect(CanonicalPlaylist.where(user: user).count).to eq(2) # Road Trip + Liked
    expect(PlaylistMapping.where(user: user).count).to eq(2)
    expect(CanonicalTrack.count).to eq(3)
    expect(TrackMapping.count).to eq(3)
    expect(CanonicalPlaylistTrack.count).to eq(3)  # 2 in Road Trip + 1 in Liked
  end

  it "existing playlist mapping wins over name matching" do
    pre_existing = create(:canonical_playlist, user: user, name: "Different Name")
    PlaylistMapping.create!(user: user, canonical_playlist: pre_existing, service: "spotify",
                             external_id: "sp:pl:1", remote_name: "Old Name")

    described_class.call(user: user, service_account: service_account, client: fake_client)

    expect(CanonicalPlaylist.where(user: user, name: "Road Trip")).to be_empty
    expect(pre_existing.reload.playlist_mappings.first.remote_name).to eq("Road Trip")
  end

  it "does not auto-merge same-name canonical playlists without an existing mapping" do
    create(:canonical_playlist, user: user, name: "Road Trip", sync_enabled: true)

    described_class.call(user: user, service_account: service_account, client: fake_client)

    expect(CanonicalPlaylist.where(user: user, name: "Road Trip").count).to eq(2)
  end

  it "stores SHA-256 last_seen_snapshot_hash of sorted external track ids" do
    described_class.call(user: user, service_account: service_account, client: fake_client)

    mapping = PlaylistMapping.find_by!(service: "spotify", external_id: "sp:pl:1")
    expected_hash = Digest::SHA256.hexdigest(%w[sp:t:1 sp:t:2].sort.join("\n"))
    expect(mapping.last_seen_snapshot_hash).to eq(expected_hash)
    expect(mapping.last_synced_at).to be_present
  end

  it "creates a SyncRun + SyncRunService with success status when no errors" do
    expect { described_class.call(user: user, service_account: service_account, client: fake_client) }
      .to change(SyncRun, :count).by(1)
      .and change(SyncRunService, :count).by(1)

    run = SyncRun.last
    expect(run.user).to eq(user)
    expect(run.status).to eq("success")
    expect(run.trigger).to eq("manual")
    expect(run.sync_run_services.first.service).to eq("spotify")
    expect(run.sync_run_services.first.status).to eq("success")
  end

  it "skips playlists that return 403 Forbidden and continues" do
    forbidden_playlist = { external_id: "sp:pl:forbidden", name: "Editorial", description: nil, track_count: 0, owner_id: "spotify" }
    partial_client = instance_double("SpotifyClient", list_playlists: [ forbidden_playlist, road_trip_playlist ], liked_tracks: [])
    allow(partial_client).to receive(:list_playlist_tracks).with(playlist_external_id: "sp:pl:forbidden")
      .and_raise(SpotifyClient::ApiError.new(status: 403, body: %({"error":{"status":403}})))
    allow(partial_client).to receive(:list_playlist_tracks).with(playlist_external_id: "sp:pl:1")
      .and_return(road_trip_tracks)
    progress = []

    expect {
      described_class.call(user: user, service_account: service_account, client: partial_client,
                           progress: ->(message) { progress << message })
    }.not_to raise_error

    expect(CanonicalPlaylist.where(user: user, name: "Editorial")).to be_empty
    expect(CanonicalPlaylist.where(user: user, name: "Road Trip")).to be_present
    expect(SyncRun.last.status).to eq("success")
    expect(progress).to include("    spotify 1/3: Editorial — skipped (inaccessible/followed; 403 Forbidden)")
  end

  it "still re-raises non-403 ApiErrors" do
    failing_client = instance_double("SpotifyClient", list_playlists: [ road_trip_playlist ], liked_tracks: [])
    allow(failing_client).to receive(:list_playlist_tracks)
      .and_raise(SpotifyClient::ApiError.new(status: 500, body: "boom"))

    expect {
      described_class.call(user: user, service_account: service_account, client: failing_client)
    }.to raise_error(SpotifyClient::ApiError)

    expect(SyncRun.last.status).to eq("failure")
  end

  it "marks sync run as failure and re-raises when client errors" do
    failing_client = instance_double("SpotifyClient",
      list_playlists: [ road_trip_playlist ],
      list_playlist_tracks: road_trip_tracks)
    allow(failing_client).to receive(:liked_tracks).and_raise(StandardError, "boom")

    expect {
      described_class.call(user: user, service_account: service_account, client: failing_client)
    }.to raise_error(StandardError, "boom")

    run = SyncRun.last
    expect(run.status).to eq("failure")
    expect(run.error_message).to include("boom")
  end
end

require "rails_helper"

RSpec.describe "Spotify <-> YTM cross-service round-trip", type: :integration do
  # Each track has a unique ISRC so the matcher cascade resolves trivially
  # via the ISRC tier; this lets the integration spec focus on orchestration
  # rather than fuzzy-matching nuance.
  def track(service:, id:, title:, artist:, isrc:, duration_ms: 240_000, album: "Album")
    { external_id: id, title: title, artist: artist, album: album, duration_ms: duration_ms, isrc: isrc }
  end

  let(:user) { create(:user) }
  let!(:spotify_account) { create(:service_account, user: user, service: "spotify") }
  let!(:ytm_account) { create(:service_account, user: user, service: "ytm") }

  # Tracks that exist on each service. Identifiers differ but ISRC matches across services.
  let(:sp_t1) { track(service: "sp", id: "sp:t1", title: "Wonderwall", artist: "Oasis", isrc: "ISRC-T1") }
  let(:sp_t2) { track(service: "sp", id: "sp:t2", title: "Yesterday",  artist: "Beatles", isrc: "ISRC-T2") }
  let(:sp_t3) { track(service: "sp", id: "sp:t3", title: "Imagine",    artist: "Lennon",  isrc: "ISRC-T3") }
  let(:sp_t5) { track(service: "sp", id: "sp:t5", title: "Stairway",   artist: "Zeppelin", isrc: "ISRC-T5") }
  let(:sp_t4) { track(service: "sp", id: "sp:t4", title: "Hey Jude",   artist: "Beatles", isrc: "ISRC-T4") }
  let(:sp_l1) { track(service: "sp", id: "sp:l1", title: "Liked One",  artist: "A1", isrc: "ISRC-L1") }
  let(:sp_l2) { track(service: "sp", id: "sp:l2", title: "Liked Two",  artist: "A2", isrc: "ISRC-L2") }
  let(:sp_l3) { track(service: "sp", id: "sp:l3", title: "Liked Three", artist: "A3", isrc: "ISRC-L3") }

  let(:yt_t1) { track(service: "yt", id: "yt:t1", title: "Wonderwall", artist: "Oasis", isrc: "ISRC-T1") }
  let(:yt_t2) { track(service: "yt", id: "yt:t2", title: "Yesterday",  artist: "Beatles", isrc: "ISRC-T2") }
  let(:yt_t3) { track(service: "yt", id: "yt:t3", title: "Imagine",    artist: "Lennon", isrc: "ISRC-T3") }
  let(:yt_t4) { track(service: "yt", id: "yt:t4", title: "Hey Jude",   artist: "Beatles", isrc: "ISRC-T4") }
  let(:yt_t5) { track(service: "yt", id: "yt:t5", title: "Stairway",   artist: "Zeppelin", isrc: "ISRC-T5") }
  let(:yt_l1) { track(service: "yt", id: "yt:l1", title: "Liked One",  artist: "A1", isrc: "ISRC-L1") }
  let(:yt_l2) { track(service: "yt", id: "yt:l2", title: "Liked Two",  artist: "A2", isrc: "ISRC-L2") }
  let(:yt_l3) { track(service: "yt", id: "yt:l3", title: "Liked Three", artist: "A3", isrc: "ISRC-L3") }

  let(:spotify_client) do
    FakeMusicClient.new(
      service: "spotify",
      playlists: {
        "sp:plRT" => { meta: { external_id: "sp:plRT", name: "Road Trip", description: nil, track_count: 3, owner_id: "me" },
                       tracks: [ sp_t1, sp_t2, sp_t3 ] },
        "sp:plCO" => { meta: { external_id: "sp:plCO", name: "Coding", description: nil, track_count: 1, owner_id: "me" },
                       tracks: [ sp_t5 ] }
      },
      liked: [ sp_l1, sp_l2 ],
      # Spotify must be able to find counterparts of YTM-only tracks
      search_results: {
        "Hey Jude" => [ sp_t4 ],
        "Liked Three" => [ sp_l3 ]
      }
    )
  end

  let(:ytm_client) do
    FakeMusicClient.new(
      service: "ytm",
      playlists: {
        "yt:plCO" => { meta: { external_id: "yt:plCO", name: "Coding", description: nil, track_count: 2, owner_id: "me" },
                       tracks: [ yt_t4, yt_t5 ] }
      },
      liked: [ yt_l2, yt_l3 ],
      # YTM must be able to find counterparts of Spotify-only tracks
      search_results: {
        "Wonderwall" => [ yt_t1 ],
        "Yesterday" => [ yt_t2 ],
        "Imagine" => [ yt_t3 ],
        "Liked One" => [ yt_l1 ]
      }
    )
  end

  it "syncs additions in both directions in a single run, then is idempotent" do
    SyncOrchestrator.call(user: user, clients: { spotify: spotify_client, ytm: ytm_client })

    # Canonical state has each unique song once.
    canonical_titles = CanonicalTrack.pluck(:title)
    %w[Wonderwall Yesterday Imagine Stairway Hey\ Jude Liked\ One Liked\ Two Liked\ Three].each do |t|
      expect(canonical_titles).to include(t)
    end
    expect(CanonicalTrack.count).to eq(8)

    # Road Trip canonicalized from Spotify; YTM mapping created via cross-service write.
    road_trip = CanonicalPlaylist.find_by!(user: user, name: "Road Trip")
    expect(road_trip.playlist_mappings.pluck(:service)).to contain_exactly("spotify", "ytm")
    ytm_road_trip_id = road_trip.playlist_mappings.find_by!(service: "ytm").external_id
    expect(ytm_client.send(:instance_variable_get, :@playlists)[ytm_road_trip_id][:tracks].map { |t| t[:external_id] })
      .to contain_exactly("yt:t1", "yt:t2", "yt:t3")

    # Coding existed on both. Spotify gained Hey Jude (T4); YTM was already complete.
    coding = CanonicalPlaylist.find_by!(user: user, name: "Coding")
    expect(coding.canonical_tracks.pluck(:title)).to contain_exactly("Stairway", "Hey Jude")
    expect(spotify_client.send(:instance_variable_get, :@playlists)["sp:plCO"][:tracks].map { |t| t[:external_id] })
      .to contain_exactly("sp:t5", "sp:t4")

    # Liked: each side gains the track it was missing.
    expect(spotify_client.send(:instance_variable_get, :@liked).map { |t| t[:external_id] })
      .to contain_exactly("sp:l1", "sp:l2", "sp:l3")
    expect(ytm_client.send(:instance_variable_get, :@liked).map { |t| t[:external_id] })
      .to contain_exactly("yt:l1", "yt:l2", "yt:l3")

    # SyncRun status + counts
    run = SyncRun.last
    expect(run.status).to eq("success")
    expect(run.sync_run_services.pluck(:status).uniq).to eq([ "success" ])

    add_actions = SyncAction.where(action_type: [ "add_track", "add_liked_track" ], status: "success")
    expect(add_actions.where(service: "ytm").count).to eq(4) # T1, T2, T3, L1
    expect(add_actions.where(service: "spotify").count).to eq(2) # T4, L3

    # Second run is idempotent: no new playlist creation, no new track adds.
    spotify_calls_before = spotify_client.calls[:add_tracks_to_playlist].size
    ytm_calls_before = ytm_client.calls[:add_tracks_to_playlist].size

    SyncOrchestrator.call(user: user, clients: { spotify: spotify_client, ytm: ytm_client })

    expect(spotify_client.calls[:add_tracks_to_playlist].size).to eq(spotify_calls_before)
    expect(ytm_client.calls[:add_tracks_to_playlist].size).to eq(ytm_calls_before)
    # No new add_to_liked calls either
    expect(spotify_client.calls[:add_to_liked].size).to eq(1)
    expect(ytm_client.calls[:add_to_liked].size).to eq(1)
    # Canonical state unchanged
    expect(CanonicalTrack.count).to eq(8)
    expect(CanonicalPlaylist.where(user: user).count).to eq(3)  # Road Trip + Coding + Liked Songs
  end
end

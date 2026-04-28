require "rails_helper"

RSpec.describe SyncOrchestrator do
  let(:user) { create(:user) }
  let!(:spotify_account) { create(:service_account, user: user, service: "spotify") }
  let!(:ytm_account) { create(:service_account, user: user, service: "ytm") }

  let(:spotify_playlist) { { external_id: "sp:pl:1", name: "Road Trip", description: nil, track_count: 1, owner_id: "owner" } }
  let(:spotify_tracks) do
    [
      { external_id: "sp:t:1", title: "Wonderwall", artist: "Oasis", album: "Morning Glory", duration_ms: 258_000, isrc: "GBQCP1400108", raw: { "id" => "sp:t:1" } }
    ]
  end
  let(:spotify_liked) { [] }
  let(:spotify_client) do
    instance_double(SpotifyClient,
      service_name: "spotify",
      supports_playlist_create?: true,
      supports_liked_tracks?: true,
      supports_batch_add?: true,
      validate!: true,
      list_playlists: [ spotify_playlist ],
      list_playlist_tracks: spotify_tracks,
      liked_tracks: spotify_liked,
      search_tracks: [],
      create_playlist: { external_id: "sp:created", name: "Created" },
      add_tracks_to_playlist: { added: 0, duplicates: 0 },
      add_to_liked: { liked: 0 })
  end

  let(:ytm_playlist) { { external_id: "yt:pl:1", name: "Coding", description: nil, track_count: 1, owner_id: "u" } }
  let(:ytm_tracks) do
    [
      { external_id: "yt:t:1", title: "Imagine", artist: "John Lennon", album: "Imagine", duration_ms: 183_000, isrc: nil, raw: { "id" => "yt:t:1" } }
    ]
  end
  let(:ytm_liked) { [] }
  let(:ytm_client) do
    instance_double(YtmClient,
      service_name: "ytm",
      supports_playlist_create?: true,
      supports_liked_tracks?: true,
      supports_batch_add?: true,
      validate!: true,
      list_playlists: [ ytm_playlist ],
      list_playlist_tracks: ytm_tracks,
      liked_tracks: ytm_liked,
      search_tracks: [],
      create_playlist: { external_id: "yt:created", name: "Created" },
      add_tracks_to_playlist: { added: 0, duplicates: 0 },
      add_to_liked: { liked: 0 })
  end

  def call(**overrides)
    described_class.call(
      user: user,
      clients: { spotify: spotify_client, ytm: ytm_client },
      **overrides
    )
  end

  describe "stages 1-6: read + canonicalize" do
    it "creates one SyncRun per call with a SyncRunService per healthy service" do
      expect { call }.to change(SyncRun, :count).by(1)
        .and change(SyncRunService, :count).by(2)

      run = SyncRun.last
      expect(run.user).to eq(user)
      expect(run.trigger).to eq("manual")
      expect(run.sync_run_services.pluck(:service)).to contain_exactly("spotify", "ytm")
    end

    it "canonicalizes both services into a unified canonical state" do
      call

      expect(CanonicalPlaylist.where(user: user).pluck(:name)).to include("Road Trip", "Coding", "Liked Songs")
      expect(CanonicalTrack.pluck(:title)).to include("Wonderwall", "Imagine")
      expect(TrackMapping.where(service: "spotify").count).to eq(1)
      expect(TrackMapping.where(service: "ytm").count).to eq(1)
    end

    it "marks SyncRun success when all services succeed" do
      call

      expect(SyncRun.last.status).to eq("success")
      expect(SyncRunService.pluck(:status).uniq).to eq([ "success" ])
    end

    it "isolates per-service failures and marks the run partial_failure" do
      allow(ytm_client).to receive(:list_playlists).and_raise(StandardError, "ytm boom")

      call

      run = SyncRun.last
      expect(run.status).to eq("partial_failure")
      ytm_record = run.sync_run_services.find_by(service: "ytm")
      spotify_record = run.sync_run_services.find_by(service: "spotify")
      expect(ytm_record.status).to eq("failure")
      expect(ytm_record.error_message).to include("ytm boom")
      expect(spotify_record.status).to eq("success")
    end

    it "marks the run failure when every service fails" do
      allow(spotify_client).to receive(:list_playlists).and_raise(StandardError, "sp boom")
      allow(ytm_client).to receive(:list_playlists).and_raise(StandardError, "ytm boom")

      call

      expect(SyncRun.last.status).to eq("failure")
    end

    it "marks running records failed when the process is interrupted" do
      allow(spotify_client).to receive(:list_playlists).and_raise(Interrupt)

      expect { call }.to raise_error(Interrupt)

      run = SyncRun.last
      expect(run.status).to eq("failure")
      expect(run.error_message).to eq("interrupted")
      expect(run.finished_at).to be_present
      expect(run.sync_run_services.pluck(:status).uniq).to eq([ "failure" ])
    end

    it "skips a service whose validate! raises and marks the account reauth_required" do
      allow(spotify_client).to receive(:validate!).and_raise(StandardError, "401")
      expect(spotify_client).not_to receive(:list_playlists)

      call

      expect(spotify_account.reload.status).to eq("reauth_required")
      sp_record = SyncRunService.find_by(service: "spotify")
      expect(sp_record.status).to eq("skipped")
      expect(sp_record.error_message).to match(/auth/i)
      expect(SyncRun.last.status).to eq("partial_failure")
    end

    it "skips an account already marked reauth_required without calling validate!" do
      spotify_account.update!(status: "reauth_required")
      expect(spotify_client).not_to receive(:validate!)
      expect(spotify_client).not_to receive(:list_playlists)

      call

      sp_record = SyncRunService.find_by(service: "spotify")
      expect(sp_record.status).to eq("skipped")
    end

    it "serializes per-user via SyncLockManager and refuses concurrent runs for the same user" do
      SyncLock.create!(user: user, holder_id: "other-holder",
                        acquired_at: Time.current, expires_at: 30.minutes.from_now)

      expect { call }.to raise_error(SyncLockManager::Held)
      expect(SyncRun.count).to eq(0)
    end

    it "does not infer deletes from a failed source fetch (canonical state survives)" do
      allow(ytm_client).to receive(:list_playlists).and_raise(StandardError, "boom")

      # Pre-populate canonical state from a prior successful run
      pre = create(:canonical_playlist, user: user, name: "Pre-existing")
      PlaylistMapping.create!(user: user, canonical_playlist: pre, service: "ytm",
                               external_id: "yt:pre", remote_name: "Pre-existing")

      expect { call }.not_to change { CanonicalPlaylist.exists?(pre.id) }
      expect(PlaylistMapping.exists?(service: "ytm", external_id: "yt:pre")).to eq(true)
    end
  end

  describe "stages 7-10: write + safety controls" do
    let(:ytm_wonderwall) do
      { external_id: "yt:t:wonderwall", title: "Wonderwall", artist: "Oasis", album: "Morning Glory",
        duration_ms: 258_500, isrc: "GBQCP1400108" }
    end

    before do
      allow(spotify_client).to receive(:create_playlist).and_return({ external_id: "sp:created", name: "Created" })
      allow(ytm_client).to receive(:create_playlist).and_return({ external_id: "yt:created", name: "Created" })
    end

    it "creates missing target playlists and writes resolved missing tracks" do
      allow(ytm_client).to receive(:search_tracks).and_return([ ytm_wonderwall ])
      expect(ytm_client).to receive(:create_playlist)
        .with(name: "Road Trip", description: nil, privacy: "PRIVATE")
        .and_return({ external_id: "yt:road", name: "Road Trip" })
      expect(ytm_client).to receive(:add_tracks_to_playlist)
        .with(playlist_external_id: "yt:road", track_external_ids: [ "yt:t:wonderwall" ])
        .and_return({ added: 1, duplicates: 0 })

      call

      mapping = PlaylistMapping.find_by!(service: "ytm", external_id: "yt:road")
      expect(mapping.canonical_playlist.name).to eq("Road Trip")
      action = SyncAction.find_by!(service: "ytm", canonical_track: CanonicalTrack.find_by!(title: "Wonderwall"))
      expect(action.status).to eq("success")
      expect(action.action_type).to eq("add_track")
    end

    it "dry-runs missing playlist creation and track additions without remote writes" do
      allow(ytm_client).to receive(:search_tracks).and_return([ ytm_wonderwall ])
      expect(ytm_client).not_to receive(:create_playlist)
      expect(ytm_client).not_to receive(:add_tracks_to_playlist)

      call(dry_run: true)

      expect(SyncAction.where(service: "ytm", status: "skipped", error_message: "dry_run")).to exist
      expect(PlaylistMapping.where(service: "ytm", external_id: "yt:road")).to be_empty
    end

    it "supports directional source-to-target writes without writing target-origin tracks back to itself" do
      ytm_road_trip = { external_id: "yt:road-existing", name: "Road Trip", description: nil, track_count: 1, owner_id: "u" }
      ytm_existing_track = { external_id: "yt:t:imagine", title: "Imagine", artist: "John Lennon", album: "Imagine",
                             duration_ms: 183_000, isrc: nil, raw: { "id" => "yt:t:imagine" } }
      allow(ytm_client).to receive(:list_playlists).and_return([ ytm_road_trip ])
      allow(ytm_client).to receive(:list_playlist_tracks)
        .with(playlist_external_id: "yt:road-existing")
        .and_return([ ytm_existing_track ], [])
      allow(ytm_client).to receive(:search_tracks) do |query:, **|
        query.include?("Wonderwall") ? [ ytm_wonderwall ] : []
      end
      expect(spotify_client).not_to receive(:create_playlist)
      expect(spotify_client).not_to receive(:add_tracks_to_playlist)
      expect(spotify_client).not_to receive(:add_to_liked)
      expect(ytm_client).not_to receive(:create_playlist)
      expect(ytm_client).to receive(:add_tracks_to_playlist)
        .with(playlist_external_id: "yt:road-existing", track_external_ids: [ "yt:t:wonderwall" ])
        .and_return({ added: 1, duplicates: 0 })

      call(source_services: [ "spotify" ], target_services: [ "ytm" ])

      action = SyncAction.find_by!(service: "ytm", action_type: "add_track", status: "success")
      expect(action.canonical_track.title).to eq("Wonderwall")
      expect(SyncAction.where(service: "spotify")).to be_empty
      expect(SyncRun.last.summary).to include(
        "source_services" => [ "spotify" ],
        "target_services" => [ "ytm" ]
      )
    end

    it "enforces max_additions_per_run per target service" do
      second_spotify_track = { external_id: "sp:t:2", title: "Live Forever", artist: "Oasis", album: "Definitely Maybe",
                               duration_ms: 276_000, isrc: nil, raw: { "id" => "sp:t:2" } }
      allow(spotify_client).to receive(:list_playlist_tracks).and_return([ spotify_tracks.first, second_spotify_track ])
      ytm_queries = []
      allow(ytm_client).to receive(:search_tracks) do |query:, **|
        ytm_queries << query
        if query.include?("Live Forever")
          [ { external_id: "yt:t:live", title: "Live Forever", artist: "Oasis", duration_ms: 276_000, isrc: nil } ]
        else
          [ ytm_wonderwall ]
        end
      end
      allow(ytm_client).to receive(:create_playlist).and_return({ external_id: "yt:road", name: "Road Trip" })
      expect(ytm_client).to receive(:add_tracks_to_playlist)
        .with(playlist_external_id: "yt:road", track_external_ids: [ "yt:t:wonderwall" ])
        .and_return({ added: 1, duplicates: 0 })

      call(max_additions_per_run: 1)

      capped = SyncAction.find_by!(service: "ytm", status: "skipped", error_message: "max_additions_per_run cap reached")
      expect(capped.canonical_track.title).to eq("Live Forever")
      expect(ytm_queries.none? { |query| query.include?("Live Forever") }).to be(true)
    end

    it "allows uncapped writes when max_additions_per_run is nil" do
      second_spotify_track = { external_id: "sp:t:2", title: "Live Forever", artist: "Oasis", album: "Definitely Maybe",
                               duration_ms: 276_000, isrc: nil, raw: { "id" => "sp:t:2" } }
      allow(spotify_client).to receive(:list_playlist_tracks).and_return([ spotify_tracks.first, second_spotify_track ])
      allow(ytm_client).to receive(:search_tracks) do |query:, **|
        if query.include?("Live Forever")
          [ { external_id: "yt:t:live", title: "Live Forever", artist: "Oasis", duration_ms: 276_000, isrc: nil } ]
        else
          [ ytm_wonderwall ]
        end
      end
      allow(ytm_client).to receive(:create_playlist).and_return({ external_id: "yt:road", name: "Road Trip" })
      expect(ytm_client).to receive(:add_tracks_to_playlist)
        .with(playlist_external_id: "yt:road", track_external_ids: [ "yt:t:wonderwall", "yt:t:live" ])
        .and_return({ added: 2, duplicates: 0 })

      call(max_additions_per_run: nil, source_services: [ "spotify" ], target_services: [ "ytm" ])

      expect(SyncAction.where(service: "ytm", action_type: "add_track", status: "success").count).to eq(2)
      expect(SyncAction.where(error_message: "max_additions_per_run cap reached")).to be_empty
    end

    it "uses max_additions_per_run as a dry-run lookup cap before remote resolution" do
      second_spotify_track = { external_id: "sp:t:2", title: "Live Forever", artist: "Oasis", album: "Definitely Maybe",
                               duration_ms: 276_000, isrc: nil, raw: { "id" => "sp:t:2" } }
      allow(spotify_client).to receive(:list_playlist_tracks).and_return([ spotify_tracks.first, second_spotify_track ])
      ytm_queries = []
      allow(ytm_client).to receive(:search_tracks) do |query:, **|
        ytm_queries << query
        []
      end

      call(dry_run: true, max_additions_per_run: 1)

      expect(ytm_queries).not_to be_empty
      expect(ytm_queries.all? { |query| query.include?("Wonderwall") }).to be(true)
      expect(ytm_queries.none? { |query| query.include?("Live Forever") }).to be(true)
    end

    it "skips remaining dry-run lookups for a service after a 429 rate limit" do
      progress = []
      expect(spotify_client).to receive(:search_tracks).once
        .and_raise(SpotifyClient::ApiError.new(status: 429, body: "Too many requests"))

      call(dry_run: true, max_additions_per_run: 10, progress: ->(message) { progress << message })

      action = SyncAction.find_by!(service: "spotify", action_type: "resolve_track", status: "skipped")
      expect(action.error_message).to include("rate_limited")
      expect(progress).to include("    spotify: rate limited during dry-run lookup; remaining lookups skipped")
      expect(SyncRun.last.status).to eq("success")
    end

    it "uses the liked-track write endpoint for liked pseudo-playlists" do
      spotify_like = { external_id: "sp:t:like1", title: "Hey Jude", artist: "The Beatles", album: "Single",
                       duration_ms: 431_000, isrc: nil, raw: { "id" => "sp:t:like1" } }
      ytm_like = { external_id: "yt:t:like1", title: "Hey Jude", artist: "The Beatles", album: "Single",
                   duration_ms: 431_000, isrc: nil }
      allow(spotify_client).to receive(:liked_tracks).and_return([ spotify_like ])
      allow(ytm_client).to receive(:liked_tracks).and_return([])
      allow(ytm_client).to receive(:search_tracks) do |query:, **|
        query.include?("Hey Jude") ? [ ytm_like ] : []
      end
      expect(ytm_client).to receive(:add_to_liked)
        .with(track_external_ids: [ "yt:t:like1" ])
        .and_return({ liked: 1 })

      call

      action = SyncAction.find_by!(service: "ytm", action_type: "add_liked_track", status: "success")
      expect(action.canonical_track.title).to eq("Hey Jude")
    end

    it "keeps canonical state when a remote write fails after canonicalization" do
      allow(ytm_client).to receive(:search_tracks).and_return([ ytm_wonderwall ])
      allow(ytm_client).to receive(:create_playlist).and_return({ external_id: "yt:road", name: "Road Trip" })
      allow(ytm_client).to receive(:add_tracks_to_playlist).and_raise(StandardError, "remote write boom")

      expect { call }.not_to raise_error

      playlist = CanonicalPlaylist.find_by!(user: user, name: "Road Trip")
      track = CanonicalTrack.find_by!(title: "Wonderwall")
      expect(CanonicalPlaylistTrack.where(canonical_playlist: playlist, canonical_track: track)).to exist
      expect(SyncAction.where(service: "ytm", status: "failure", error_message: "remote write boom")).to exist
      expect(SyncRun.last.status).to eq("partial_failure")
    end

    it "uses separate LlmBudget instances per target service and records consumed calls" do
      budgets = {}
      allow(CrossServiceMatchResolver).to receive(:call) do |**args|
        budget = args.fetch(:llm_budget)
        budgets[args.fetch(:target_service)] = budget
        budget.try_consume
        CrossServiceMatchResolver::Result.new(mapping: nil, reason: :review)
      end

      call(dry_run: true)

      expect(budgets.keys).to contain_exactly("spotify", "ytm")
      expect(budgets.fetch("spotify")).not_to eq(budgets.fetch("ytm"))
      counts = SyncRun.last.sync_run_services.pluck(:service, :llm_calls_count).to_h
      expect(counts).to include("spotify" => 1, "ytm" => 1)
    end

    context "when every target already has track mappings" do
      let(:ytm_playlist) { { external_id: "yt:pl:1", name: "Road Trip", description: nil, track_count: 1, owner_id: "u" } }
      let(:ytm_tracks) do
        [
          { external_id: "yt:t:wonderwall", title: "Wonderwall", artist: "Oasis", album: "Morning Glory",
            duration_ms: 258_500, isrc: "GBQCP1400108", raw: { "id" => "yt:t:wonderwall" } }
        ]
      end

      it "keeps llm_calls_count at zero for services with no resolver calls" do
        expect(CrossServiceMatchResolver).not_to receive(:call)

        call

        counts = SyncRun.last.sync_run_services.pluck(:service, :llm_calls_count).to_h
        expect(counts).to include("spotify" => 0, "ytm" => 0)
      end
    end
  end
end

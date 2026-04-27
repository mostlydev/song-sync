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
      validate!: true,
      list_playlists: [ spotify_playlist ],
      list_playlist_tracks: spotify_tracks,
      liked_tracks: spotify_liked)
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
      validate!: true,
      list_playlists: [ ytm_playlist ],
      list_playlist_tracks: ytm_tracks,
      liked_tracks: ytm_liked)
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
end

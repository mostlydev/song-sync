require "digest"

class YtmCanonicalizer < ApplicationService
  SERVICE = "ytm"
  LIKED_EXTERNAL_ID = "liked"
  LIKED_NAME = "Liked Songs"

  def initialize(user:, service_account:, client: YtmClient.new(service_account: service_account), trigger: "manual", progress: nil)
    @user = user
    @service_account = service_account
    @client = client
    @trigger = trigger
    @progress = progress || ->(_msg) { }
  end

  def call
    sync_run = SyncRun.create!(user: @user, trigger: @trigger, status: "running", started_at: Time.current)
    sync_run_service = sync_run.sync_run_services.create!(service: SERVICE, status: "running")

    begin
      counts = perform(sync_run: sync_run)
      sync_run_service.update!(status: "success", **counts)
      sync_run.update!(status: "success", finished_at: Time.current, summary: counts)
      sync_run
    rescue => e
      sync_run_service.update!(status: "failure", error_message: e.message)
      sync_run.update!(status: "failure", finished_at: Time.current, error_message: e.message)
      raise
    end
  end

  # Orchestrator entry point. Caller owns SyncRun + SyncRunService lifecycle.
  def perform_within(sync_run:)
    perform(sync_run: sync_run)
  end

  private

  def perform(sync_run:)
    fetched_playlists = 0
    fetched_tracks = 0
    added_tracks = 0
    created_playlists = 0

    playlists = @client.list_playlists
    total = playlists.size + 1
    playlists.each_with_index do |playlist_hash, idx|
      fetched_playlists += 1
      tracks =
        begin
          @client.list_playlist_tracks(playlist_external_id: playlist_hash[:external_id])
        rescue YtmHelperRunner::HelperError => e
          raise unless skippable_playlist_error?(e)

          reason = describe_skip(e)
          Rails.logger.warn("Skipping YTM playlist #{playlist_hash[:external_id]} (#{playlist_hash[:name].inspect}) - #{reason}: #{e.message[0, 160]}")
          @progress.call("    ytm #{idx + 1}/#{total}: #{playlist_hash[:name]} — skipped (#{reason})")
          next
        end
      fetched_tracks += tracks.size
      @progress.call("    ytm #{idx + 1}/#{total}: #{playlist_hash[:name]} (#{tracks.size} tracks)")

      mapping, created = upsert_playlist(playlist_hash: playlist_hash, is_liked: false)
      created_playlists += 1 if created
      added_tracks += sync_playlist_tracks(mapping: mapping, tracks: tracks, sync_run: sync_run)
      update_snapshot!(mapping: mapping, tracks: tracks)
    end

    liked = @client.liked_tracks
    fetched_tracks += liked.size
    @progress.call("    ytm #{total}/#{total}: Liked Songs (#{liked.size} tracks)")
    mapping, created = upsert_playlist(
      playlist_hash: { external_id: LIKED_EXTERNAL_ID, name: LIKED_NAME },
      is_liked: true
    )
    created_playlists += 1 if created
    added_tracks += sync_playlist_tracks(mapping: mapping, tracks: liked, sync_run: sync_run)
    update_snapshot!(mapping: mapping, tracks: liked)

    {
      fetched_playlists_count: fetched_playlists,
      fetched_tracks_count: fetched_tracks,
      added_tracks_count: added_tracks,
      created_playlists_count: created_playlists
    }
  end

  def upsert_playlist(playlist_hash:, is_liked:)
    existing = PlaylistMapping.find_by(user: @user, service: SERVICE, external_id: playlist_hash[:external_id])
    if existing
      existing.update!(remote_name: playlist_hash[:name])
      [ existing, false ]
    elsif is_liked && (canonical = CanonicalPlaylist.find_by(user: @user, is_liked: true))
      mapping = PlaylistMapping.create!(
        user: @user,
        canonical_playlist: canonical,
        service: SERVICE,
        external_id: playlist_hash[:external_id],
        remote_name: playlist_hash[:name]
      )
      [ mapping, false ]
    elsif !is_liked && (canonical = match_canonical_by_name(playlist_hash))
      mapping = PlaylistMapping.create!(
        user: @user,
        canonical_playlist: canonical,
        service: SERVICE,
        external_id: playlist_hash[:external_id],
        remote_name: playlist_hash[:name]
      )
      [ mapping, false ]
    else
      canonical = CanonicalPlaylist.create!(
        user: @user,
        name: playlist_hash[:name],
        description: playlist_hash[:description],
        is_liked: is_liked,
        sync_enabled: true
      )
      mapping = PlaylistMapping.create!(
        user: @user,
        canonical_playlist: canonical,
        service: SERVICE,
        external_id: playlist_hash[:external_id],
        remote_name: playlist_hash[:name]
      )
      [ mapping, true ]
    end
  end

  def match_canonical_by_name(playlist_hash)
    return nil if playlist_hash[:name].blank?

    key = PlaylistNormalization.key_for(playlist_hash[:name])
    CanonicalPlaylist.where(user: @user, is_liked: false).find do |cp|
      next false if cp.playlist_mappings.exists?(service: SERVICE)
      next false if cp.playlist_mappings.empty?

      PlaylistNormalization.key_for(cp.name) == key
    end
  end

  def sync_playlist_tracks(mapping:, tracks:, sync_run:)
    added = 0
    tracks.each do |track_hash|
      canonical_track = CanonicalTrackResolver.call(service: SERVICE, track_hash: track_hash)
      cpt = CanonicalPlaylistTrack.find_or_initialize_by(
        canonical_playlist: mapping.canonical_playlist,
        canonical_track: canonical_track
      )
      next if cpt.persisted?

      cpt.assign_attributes(
        first_seen_at: Time.current,
        source_service: SERVICE,
        source_external_id: track_hash[:external_id],
        source_sync_run_id: sync_run.id
      )
      cpt.save!
      added += 1
    end
    added
  end

  def update_snapshot!(mapping:, tracks:)
    sorted_ids = tracks.map { |t| t[:external_id] }.sort
    mapping.update!(
      last_seen_snapshot_hash: Digest::SHA256.hexdigest(sorted_ids.join("\n")),
      last_synced_at: Time.current
    )
  end

  def skippable_playlist_error?(error)
    payload = error.payload || {}
    status = payload["status"].to_i
    code = payload["error"].to_s
    message = payload["message"].to_s

    return true if status == 403 || %w[forbidden permission_denied].include?(code) || message.match?(/403|forbidden|permission/i)
    return true if message.match?(/Unable to find|musicPlaylistShelfRenderer|musicShelfRenderer/i)

    false
  end

  def describe_skip(error)
    payload = error.payload || {}
    status = payload["status"].to_i
    code = payload["error"].to_s
    message = payload["message"].to_s

    return "403 forbidden" if status == 403 || %w[forbidden permission_denied].include?(code) || message.match?(/403|forbidden|permission/i)
    return "ytmusicapi parse error" if message.match?(/Unable to find|musicPlaylistShelfRenderer|musicShelfRenderer/i)

    "helper error"
  end
end

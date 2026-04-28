class YtmClient
  include ClientCapabilities

  SERVICE = "ytm"
  SUPPORTS_LIKED_TRACKS = true
  SUPPORTS_PLAYLIST_CREATE = true
  SUPPORTS_BATCH_ADD = true
  # YTM exposes the liked-songs library tab as a synthetic "LM" playlist in
  # get_library_playlists(). It overlaps with get_liked_songs(), so we filter
  # it here to avoid creating a duplicate non-liked canonical playlist;
  # liked_tracks is the single source of truth for the liked surface.
  LIBRARY_LIKED_ID = "LM"

  def initialize(service_account:, runner: YtmHelperRunner)
    @service_account = service_account
    @runner = runner
  end

  def service_name
    SERVICE
  end

  def list_playlists
    response = call_helper(command: "list_playlists")
    Array(response["playlists"])
      .reject { |p| p["external_id"] == LIBRARY_LIKED_ID }
      .map { |p| symbolize_playlist(p) }
  end

  def list_playlist_tracks(playlist_external_id:)
    response = call_helper(command: "list_playlist_tracks", args: { playlist_id: playlist_external_id })
    drop_unsyncable(Array(response["tracks"]).map { |t| symbolize_track(t) }, source: "playlist=#{playlist_external_id}")
  end

  def liked_tracks
    response = call_helper(command: "liked_tracks")
    drop_unsyncable(Array(response["tracks"]).map { |t| symbolize_track(t) }, source: "liked")
  end

  def validate!
    response = call_helper(command: "validate_auth")
    raise invalid_bundle(response) unless response["ok"]

    true
  end

  def search_tracks(query:, limit: 20)
    response = call_helper(command: "search_tracks", args: { query: query, limit: limit })
    Array(response["tracks"]).map { |t| symbolize_track(t) }
  end

  def create_playlist(name:, description: nil, privacy: "PRIVATE")
    response = call_helper(command: "create_playlist", args: { name: name, description: description, privacy: privacy })
    { external_id: response["external_id"], name: name }
  end

  def add_tracks_to_playlist(playlist_external_id:, track_external_ids:)
    return { added: 0, duplicates: 0 } if track_external_ids.empty?

    response = call_helper(command: "add_tracks",
                            args: { playlist_id: playlist_external_id, track_ids: track_external_ids })
    { added: response["added"].to_i, duplicates: response["duplicates"].to_i }
  end

  def add_to_liked(track_external_ids:)
    return { liked: 0 } if track_external_ids.empty?

    response = call_helper(command: "add_to_liked", args: { track_ids: track_external_ids })
    { liked: response["liked"].to_i }
  end

  private

  def call_helper(command:, args: {})
    rate_limiter.throttle do
      @runner.call(command: command, args: args, auth: auth_bundle)
    end
  end

  def rate_limiter
    @rate_limiter ||= RateLimiter.for(user_id: @service_account.user_id, service: SERVICE)
  end

  def auth_bundle
    @service_account.credentials || {}
  end

  def invalid_bundle(response)
    YtmAuthorization::InvalidBundle.new(
      reason: response["reason"] || response["error"] || "validation failed",
      payload: response
    )
  end

  def symbolize_playlist(p)
    {
      external_id: p["external_id"],
      name: p["name"],
      description: p["description"],
      track_count: p["track_count"],
      owner_id: p["owner_id"],
      raw: p
    }
  end

  def symbolize_track(t)
    {
      external_id: t["external_id"],
      title: t["title"],
      artist: t["artist"],
      album: t["album"],
      duration_ms: t["duration_ms"],
      isrc: t["isrc"],
      raw: t
    }
  end

  def drop_unsyncable(tracks, source:)
    keep, drop = tracks.partition { |t| t[:external_id].present? && t[:title].present? && t[:artist].present? }
    if drop.any?
      reasons = drop.group_by { |t| missing_field(t) }.transform_values(&:size)
      Rails.logger.warn("YtmClient(#{source}) dropped #{drop.size} tracks with missing required fields: #{reasons}")
    end
    keep
  end

  def missing_field(track)
    return "external_id" if track[:external_id].blank?
    return "title" if track[:title].blank?
    return "artist" if track[:artist].blank?

    "unknown"
  end
end

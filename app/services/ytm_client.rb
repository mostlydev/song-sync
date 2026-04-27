class YtmClient
  SERVICE = "ytm"

  def initialize(service_account:, runner: YtmHelperRunner)
    @service_account = service_account
    @runner = runner
  end

  def service_name
    SERVICE
  end

  def list_playlists
    response = call_helper(command: "list_playlists")
    Array(response["playlists"]).map { |p| symbolize_playlist(p) }
  end

  def list_playlist_tracks(playlist_external_id:)
    response = call_helper(command: "list_playlist_tracks", args: { playlist_id: playlist_external_id })
    Array(response["tracks"]).map { |t| symbolize_track(t) }
  end

  def liked_tracks
    response = call_helper(command: "liked_tracks")
    Array(response["tracks"]).map { |t| symbolize_track(t) }
  end

  private

  def call_helper(command:, args: {})
    @runner.call(command: command, args: args, auth: auth_bundle)
  end

  def auth_bundle
    @service_account.credentials || {}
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
end

require "faraday/retry"

class SpotifyClient
  class ApiError < StandardError
    attr_reader :status, :body

    def initialize(status:, body:)
      @status = status
      @body = body
      super("Spotify API error #{status}: #{body}")
    end
  end

  BASE_URL = "https://api.spotify.com/v1"

  def initialize(service_account:, client_id: ENV["SPOTIFY_CLIENT_ID"])
    @service_account = service_account
    @client_id = client_id
  end

  def list_playlists
    page(path: "/me/playlists").map { |playlist| normalize_playlist(playlist) }
  end

  def list_playlist_tracks(playlist_external_id:)
    page(path: "/playlists/#{playlist_external_id}/tracks").filter_map { |item| normalize_track(item["track"]) }
  end

  def liked_tracks
    page(path: "/me/tracks").filter_map { |item| normalize_track(item["track"]) }
  end

  private

  def page(path:)
    items = []
    url = "#{BASE_URL}#{path}?limit=50"

    while url
      response = connection.get(url) do |request|
        request.headers["Authorization"] = "Bearer #{access_token}"
      end

      raise ApiError.new(status: response.status, body: response.body) unless response.success?

      body = JSON.parse(response.body)
      items.concat(body["items"] || [])
      url = body["next"]
    end

    items
  end

  def normalize_playlist(playlist)
    {
      external_id: playlist["id"],
      name: playlist["name"],
      description: playlist["description"],
      track_count: playlist.dig("tracks", "total"),
      owner_id: playlist.dig("owner", "id"),
      raw: playlist
    }
  end

  def normalize_track(track)
    return nil unless track

    {
      external_id: track["id"],
      title: track["name"],
      artist: Array(track["artists"]).map { |artist| artist["name"] }.join(", "),
      album: track.dig("album", "name"),
      duration_ms: track["duration_ms"],
      isrc: track.dig("external_ids", "isrc"),
      raw: track
    }
  end

  def connection
    @connection ||= Faraday.new do |faraday|
      faraday.request :retry, max: 3, interval: 0.5, backoff_factor: 2
    end
  end

  def access_token
    refresh_access_token_if_needed!
    credentials["access_token"]
  end

  def refresh_access_token_if_needed!
    return if credentials["expires_at"].to_i > 5.minutes.from_now.to_i
    return if credentials["refresh_token"].blank? || @client_id.blank?

    refreshed = SpotifyAuthorization.new(client_id: @client_id)
                                   .refresh_access_token(refresh_token: credentials["refresh_token"])
    @credentials = credentials.merge(refreshed.stringify_keys)
    @service_account.credentials = @credentials
    @service_account.save!
  end

  def credentials
    @credentials ||= (@service_account.credentials || {}).stringify_keys
  end
end

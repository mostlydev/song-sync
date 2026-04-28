require "faraday/retry"

class SpotifyClient
  include ClientCapabilities

  class ApiError < StandardError
    attr_reader :status, :body

    def initialize(status:, body:)
      @status = status
      @body = body
      super("Spotify API error #{status}: #{body}")
    end
  end

  SERVICE = "spotify"
  SUPPORTS_LIKED_TRACKS = true
  SUPPORTS_PLAYLIST_CREATE = true
  SUPPORTS_BATCH_ADD = true

  BASE_URL = "https://api.spotify.com/v1"
  MAX_RATE_LIMIT_RETRIES = 3
  MAX_RATE_LIMIT_SLEEP = 5.0

  def initialize(service_account:, client_id: ENV["SPOTIFY_CLIENT_ID"], sleep_proc: ->(duration) { sleep(duration) }, progress: nil)
    @service_account = service_account
    @client_id = client_id
    @sleep_proc = sleep_proc
    @progress = progress
  end

  def list_playlists
    page(path: "/me/playlists").map { |playlist| normalize_playlist(playlist) }
  end

  def list_playlist_tracks(playlist_external_id:)
    page(path: "/playlists/#{playlist_external_id}/items").filter_map { |item| normalize_track(item["track"] || item["item"]) }
  end

  def liked_tracks
    page(path: "/me/tracks").filter_map { |item| normalize_track(item["track"]) }
  end

  def search_tracks(query:, limit: 20)
    response = throttled_request do
      connection.get("#{BASE_URL}/search") do |request|
        request.headers["Authorization"] = "Bearer #{access_token}"
        request.params["q"] = query
        request.params["type"] = "track"
        request.params["limit"] = limit
      end
    end
    raise ApiError.new(status: response.status, body: response.body) unless response.success?

    body = JSON.parse(response.body)
    Array(body.dig("tracks", "items")).filter_map { |track| normalize_track(track) }
  end

  def validate!
    me_id
    true
  end

  def refresh!
    refresh_access_token_if_needed!
    true
  end

  def create_playlist(name:, description: nil, public: false, privacy: nil)
    public = privacy.to_s.upcase == "PUBLIC" unless privacy.nil?
    body = { name: name, public: public }
    body[:description] = description if description

    resp = throttled_request do
      connection.post("#{BASE_URL}/users/#{me_id}/playlists") do |req|
        req.headers["Authorization"] = "Bearer #{access_token}"
        req.headers["Content-Type"] = "application/json"
        req.body = body.to_json
      end
    end
    raise ApiError.new(status: resp.status, body: resp.body) unless resp.success?

    parsed = JSON.parse(resp.body)
    { external_id: parsed["id"], name: parsed["name"] }
  end

  def add_tracks_to_playlist(playlist_external_id:, track_external_ids:)
    return if track_external_ids.empty?

    track_external_ids.each_slice(100) do |batch|
      uris = batch.map { |id| "spotify:track:#{id}" }
      resp = throttled_request do
        connection.post("#{BASE_URL}/playlists/#{playlist_external_id}/tracks") do |req|
          req.headers["Authorization"] = "Bearer #{access_token}"
          req.headers["Content-Type"] = "application/json"
          req.body = { uris: uris }.to_json
        end
      end
      raise ApiError.new(status: resp.status, body: resp.body) unless resp.success?
    end
  end

  def add_to_liked(track_external_ids:)
    return if track_external_ids.empty?

    track_external_ids.each_slice(50) do |batch|
      resp = throttled_request do
        connection.put("#{BASE_URL}/me/tracks?ids=#{batch.join(',')}") do |req|
          req.headers["Authorization"] = "Bearer #{access_token}"
        end
      end
      raise ApiError.new(status: resp.status, body: resp.body) unless resp.success?
    end
  end

  private

  def me_id
    @me_id ||= begin
      resp = throttled_request do
        connection.get("#{BASE_URL}/me") do |req|
          req.headers["Authorization"] = "Bearer #{access_token}"
        end
      end
      raise ApiError.new(status: resp.status, body: resp.body) unless resp.success?

      JSON.parse(resp.body).fetch("id")
    end
  end

  def page(path:)
    items = []
    url = "#{BASE_URL}#{path}?limit=50"

    while url
      response = throttled_request do
        connection.get(url) do |request|
          request.headers["Authorization"] = "Bearer #{access_token}"
        end
      end

      raise ApiError.new(status: response.status, body: response.body) unless response.success?

      body = JSON.parse(response.body)
      items.concat(body["items"] || [])
      url = body["next"]
    end

    items
  end

  def rate_limiter
    @rate_limiter ||= RateLimiter.for(user_id: @service_account.user_id, service: SERVICE)
  end

  def throttled_request(&block)
    attempts = 0

    loop do
      response = rate_limiter.throttle(&block)
      return response unless response.status == 429 && attempts < MAX_RATE_LIMIT_RETRIES

      attempts += 1
      requested_retry_after = retry_after_seconds(response, attempts)
      retry_after = [ requested_retry_after, MAX_RATE_LIMIT_SLEEP ].min
      @progress&.call(rate_limit_message(retry_after: retry_after, requested_retry_after: requested_retry_after,
                                          attempts: attempts))
      @sleep_proc.call(retry_after)
    end
  end

  def retry_after_seconds(response, attempts)
    header = response.headers["retry-after"] || response.headers["Retry-After"]
    return header.to_f if header.to_s.match?(/\A\d+(\.\d+)?\z/)

    attempts
  end

  def format_seconds(seconds)
    seconds = seconds.to_f
    return "#{seconds.to_i}s" if seconds == seconds.to_i

    "#{seconds.round(2)}s"
  end

  def rate_limit_message(retry_after:, requested_retry_after:, attempts:)
    requested = requested_retry_after > retry_after ? "; Spotify requested #{format_seconds(requested_retry_after)}" : ""
    "    spotify: rate limited; retrying in #{format_seconds(retry_after)}#{requested} " \
      "(attempt #{attempts}/#{MAX_RATE_LIMIT_RETRIES})"
  end

  def normalize_playlist(playlist)
    track_summary = playlist["tracks"] || playlist["items"] || {}

    {
      external_id: playlist["id"],
      name: playlist["name"],
      description: playlist["description"],
      track_count: track_summary["total"],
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
      faraday.request :retry, max: 3, interval: 0.5, max_interval: MAX_RATE_LIMIT_SLEEP, backoff_factor: 2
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

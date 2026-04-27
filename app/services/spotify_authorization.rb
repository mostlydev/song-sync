require "securerandom"
require "digest"
require "base64"
require "uri"

class SpotifyAuthorization
  class TokenError < StandardError; end

  AUTHORIZE_URL = "https://accounts.spotify.com/authorize"
  TOKEN_URL     = "https://accounts.spotify.com/api/token"
  SCOPES = %w[
    user-library-read
    user-library-modify
    playlist-read-private
    playlist-read-collaborative
    playlist-modify-private
    playlist-modify-public
  ].freeze

  attr_reader :verifier

  def initialize(client_id:, redirect_uri: nil, scopes: SCOPES)
    @client_id = client_id
    @redirect_uri = redirect_uri
    @scopes = scopes
  end

  def authorize_url
    raise ArgumentError, "redirect_uri is required for authorize_url" if @redirect_uri.blank?

    @verifier ||= SecureRandom.urlsafe_base64(64)
    challenge = Base64.urlsafe_encode64(Digest::SHA256.digest(@verifier)).delete("=")
    params = {
      response_type: "code",
      client_id: @client_id,
      scope: @scopes.join(" "),
      redirect_uri: @redirect_uri,
      code_challenge_method: "S256",
      code_challenge: challenge,
      state: SecureRandom.hex(16)
    }
    "#{AUTHORIZE_URL}?#{URI.encode_www_form(params)}"
  end

  def exchange_code(code:)
    token_request(
      grant_type: "authorization_code",
      code: code,
      redirect_uri: @redirect_uri,
      client_id: @client_id,
      code_verifier: @verifier
    )
  end

  def refresh_access_token(refresh_token:)
    result = token_request(
      grant_type: "refresh_token",
      refresh_token: refresh_token,
      client_id: @client_id
    )
    result[:refresh_token] ||= refresh_token
    result
  end

  private

  def token_request(params)
    response = Faraday.post(TOKEN_URL) do |req|
      req.headers["Content-Type"] = "application/x-www-form-urlencoded"
      req.body = URI.encode_www_form(params)
    end
    raise TokenError, "Spotify token request failed #{response.status}: #{response.body}" unless response.success?

    body = JSON.parse(response.body)
    {
      access_token: body["access_token"],
      refresh_token: body["refresh_token"],
      expires_at: Time.now.to_i + body["expires_in"].to_i,
      scope: body["scope"]
    }.compact
  end
end

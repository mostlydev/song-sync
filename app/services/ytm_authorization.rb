require "json"

class YtmAuthorization
  class InvalidBundle < StandardError
    attr_reader :reason, :payload

    def initialize(reason:, payload: {})
      @reason = reason
      @payload = payload
      super("Invalid YouTube Music auth bundle: #{reason}")
    end
  end

  AUTH_TYPES = %w[browser oauth].freeze

  def self.from_bundle(...)
    new(...).from_bundle
  end

  def initialize(
    auth_type:,
    auth_json:,
    headers_raw: nil,
    oauth_client_id: nil,
    oauth_client_secret: nil,
    runner: YtmHelperRunner
  )
    @auth_type = auth_type.to_s
    @auth_json = auth_json.to_s
    @headers_raw = headers_raw
    @oauth_client_id = oauth_client_id
    @oauth_client_secret = oauth_client_secret
    @runner = runner
  end

  def from_bundle
    validate_shape!
    response = validate_with_helper!
    raise invalid_from_response(response) unless response["ok"]

    {
      credentials: credentials,
      external_user_id: external_user_id_from(response)
    }
  end

  private

  attr_reader :auth_type, :auth_json, :headers_raw, :oauth_client_id, :oauth_client_secret, :runner

  def validate_shape!
    raise InvalidBundle.new(reason: "auth_type must be one of: #{AUTH_TYPES.join(', ')}") unless AUTH_TYPES.include?(auth_type)
    raise InvalidBundle.new(reason: "auth_json must be valid JSON") unless valid_json?(auth_json)

    return unless auth_type == "oauth"

    raise InvalidBundle.new(reason: "oauth_client_id is required for OAuth bundles") if oauth_client_id.blank?
    raise InvalidBundle.new(reason: "oauth_client_secret is required for OAuth bundles") if oauth_client_secret.blank?
  end

  def validate_with_helper!
    runner.call(command: "validate_auth", auth: credentials, args: {})
  rescue YtmHelperRunner::HelperError => e
    raise InvalidBundle.new(reason: reason_from_payload(e.payload), payload: e.payload)
  end

  def credentials
    @credentials ||= {
      "auth_type" => auth_type,
      "auth_json" => auth_json,
      "headers_raw" => headers_raw,
      "oauth_client_id" => oauth_client_id,
      "oauth_client_secret" => oauth_client_secret
    }.compact
  end

  def valid_json?(value)
    JSON.parse(value)
    true
  rescue JSON::ParserError
    false
  end

  def invalid_from_response(response)
    InvalidBundle.new(reason: response["reason"] || response["error"] || "validation failed", payload: response)
  end

  def reason_from_payload(payload)
    payload["reason"] || payload["message"] || payload["error"] || "validation failed"
  end

  def external_user_id_from(response)
    response.dig("account", "external_user_id") || response.dig("account", "id")
  end
end

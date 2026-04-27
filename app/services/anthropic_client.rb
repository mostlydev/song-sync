require "faraday"
require "faraday/retry"
require "json"

class AnthropicClient
  class ApiError < StandardError
    attr_reader :status, :body

    def initialize(status:, body:)
      @status = status
      @body = body.to_s
      super("Anthropic API error #{status}: #{@body}")
    end
  end

  class TimeoutError < StandardError; end

  ANTHROPIC_VERSION = "2023-06-01"
  DEFAULT_BASE_URL = "https://api.anthropic.com"
  DEFAULT_MODEL = "claude-haiku-4-5-20251001"
  DEFAULT_MAX_TOKENS = 1_024
  REQUEST_TIMEOUT_SECONDS = 30
  MAX_ATTEMPTS = 3
  RETRY_STATUSES = [ 429, 500, 502, 503, 504 ].freeze

  attr_reader :api_key, :model, :base_url

  def self.from_env
    api_key = ENV["ANTHROPIC_API_KEY"].to_s.strip
    return nil if api_key.blank?

    config = anthropic_config
    new(
      api_key: api_key,
      model: ENV["ANTHROPIC_MODEL"].presence || config&.default_model || DEFAULT_MODEL,
      base_url: ENV["ANTHROPIC_BASE_URL"].presence || config&.api_base_url || DEFAULT_BASE_URL
    )
  end

  def self.anthropic_config
    return nil unless defined?(Rails) && Rails.respond_to?(:configuration)
    return nil unless Rails.configuration.respond_to?(:anthropic)

    Rails.configuration.anthropic
  end
  private_class_method :anthropic_config

  def initialize(api_key:, model:, base_url: DEFAULT_BASE_URL, http: nil)
    @api_key = api_key
    @model = model
    @base_url = base_url.to_s.delete_suffix("/")
    @http = http
  end

  def complete(system:, user:, tools:, tool_choice:)
    response = connection.post("/v1/messages") do |request|
      request.headers["x-api-key"] = api_key
      request.headers["anthropic-version"] = ANTHROPIC_VERSION
      request.headers["content-type"] = "application/json"
      request.body = request_body(system: system, user: user, tools: tools, tool_choice: tool_choice)
    end
    raise ApiError.new(status: response.status, body: response.body) unless response.success?

    parsed = JSON.parse(response.body)
    {
      content_blocks: parsed.fetch("content", []),
      stop_reason: parsed["stop_reason"],
      usage: parsed.fetch("usage", {})
    }
  rescue Faraday::TimeoutError, Faraday::ConnectionFailed, Timeout::Error => e
    raise TimeoutError, "Anthropic request timed out: #{e.message}"
  end

  private

  def connection
    @http ||=
      Faraday.new(url: base_url, request: request_options) do |faraday|
        faraday.request :retry,
                        max: MAX_ATTEMPTS - 1,
                        interval: 0,
                        backoff_factor: 2,
                        methods: [ :post ],
                        retry_statuses: RETRY_STATUSES,
                        exceptions: [ Faraday::RetriableResponse ]
      end
  end

  def request_options
    {
      timeout: REQUEST_TIMEOUT_SECONDS,
      open_timeout: REQUEST_TIMEOUT_SECONDS
    }
  end

  def request_body(system:, user:, tools:, tool_choice:)
    {
      model: model,
      max_tokens: DEFAULT_MAX_TOKENS,
      system: system,
      messages: [ { role: "user", content: user } ],
      tools: tools,
      tool_choice: tool_choice
    }.to_json
  end
end

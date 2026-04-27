config = Rails.application.config
config.anthropic = ActiveSupport::OrderedOptions.new
config.anthropic.default_model = ENV["ANTHROPIC_MODEL"].presence || "claude-haiku-4-5-20251001"
config.anthropic.prompt_version = "v1"
config.anthropic.max_calls_per_sync = ENV["MAX_LLM_CALLS_PER_SYNC"].presence&.to_i || 50
config.anthropic.api_base_url = ENV["ANTHROPIC_BASE_URL"].presence || "https://api.anthropic.com"

config.after_initialize do
  config.anthropic.default_model = ENV["ANTHROPIC_MODEL"].presence || AnthropicClient::DEFAULT_MODEL
  config.anthropic.prompt_version = LlmMatcher::PROMPT_VERSION
  config.anthropic.api_base_url = ENV["ANTHROPIC_BASE_URL"].presence || AnthropicClient::DEFAULT_BASE_URL
end

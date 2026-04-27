require "rails_helper"

RSpec.describe AnthropicClient do
  let(:url) { "https://api.anthropic.com/v1/messages" }
  let(:client) { described_class.new(api_key: "test-key", model: "claude-test", base_url: "https://api.anthropic.com") }
  let(:tool_schema) do
    [
      {
        name: "match_track",
        input_schema: {
          type: "object",
          properties: {
            candidate_id: { type: "string" }
          }
        }
      }
    ]
  end
  let(:tool_choice) { { type: "tool", name: "match_track" } }
  let(:success_body) do
    {
      id: "msg_123",
      type: "message",
      role: "assistant",
      content: [
        {
          type: "tool_use",
          id: "toolu_123",
          name: "match_track",
          input: { candidate_id: "yt1", confidence: 0.97 }
        }
      ],
      stop_reason: "tool_use",
      usage: { input_tokens: 12, output_tokens: 8 }
    }.to_json
  end

  describe ".from_env" do
    around do |example|
      restore_env("ANTHROPIC_API_KEY", "ANTHROPIC_MODEL", "ANTHROPIC_BASE_URL") { example.run }
    end

    it "returns nil when ANTHROPIC_API_KEY is missing or blank" do
      ENV.delete("ANTHROPIC_API_KEY")
      expect(described_class.from_env).to be_nil

      ENV["ANTHROPIC_API_KEY"] = " "
      expect(described_class.from_env).to be_nil
    end

    it "builds a client from env when ANTHROPIC_API_KEY is present" do
      ENV["ANTHROPIC_API_KEY"] = "env-key"
      ENV["ANTHROPIC_MODEL"] = "claude-env"
      ENV["ANTHROPIC_BASE_URL"] = "https://anthropic.example"

      client = described_class.from_env

      expect(client).to be_a(described_class)
      expect(client.api_key).to eq("env-key")
      expect(client.model).to eq("claude-env")
      expect(client.base_url).to eq("https://anthropic.example")
    end

    it "uses Rails Anthropic config defaults for optional settings" do
      ENV["ANTHROPIC_API_KEY"] = "env-key"
      ENV.delete("ANTHROPIC_MODEL")
      ENV.delete("ANTHROPIC_BASE_URL")

      client = described_class.from_env

      expect(client.model).to eq(Rails.configuration.anthropic.default_model)
      expect(client.base_url).to eq(Rails.configuration.anthropic.api_base_url)
      expect(Rails.configuration.anthropic.prompt_version).to eq(LlmMatcher::PROMPT_VERSION)
    end
  end

  describe "#complete" do
    it "posts a Messages API request and returns parsed content blocks, stop_reason, and usage" do
      request = stub_request(:post, url)
        .with(headers: {
          "x-api-key" => "test-key",
          "anthropic-version" => "2023-06-01",
          "content-type" => /application\/json/
        }) do |req|
          body = JSON.parse(req.body)
          expect(body).to include(
            "model" => "claude-test",
            "system" => "system prompt",
            "messages" => [ { "role" => "user", "content" => "user prompt" } ],
            "tools" => JSON.parse(tool_schema.to_json),
            "tool_choice" => JSON.parse(tool_choice.to_json),
            "max_tokens" => described_class::DEFAULT_MAX_TOKENS
          )
        end
        .to_return(status: 200, body: success_body, headers: { "Content-Type" => "application/json" })

      result = client.complete(system: "system prompt", user: "user prompt", tools: tool_schema, tool_choice: tool_choice)

      expect(request).to have_been_requested
      expect(result[:content_blocks].first.fetch("input")).to eq("candidate_id" => "yt1", "confidence" => 0.97)
      expect(result[:stop_reason]).to eq("tool_use")
      expect(result[:usage]).to eq("input_tokens" => 12, "output_tokens" => 8)
    end

    it "retries retryable 5xx responses for three total attempts" do
      request = stub_request(:post, url)
        .to_return(
          { status: 500, body: "server error" },
          { status: 502, body: "bad gateway" },
          { status: 200, body: success_body, headers: { "Content-Type" => "application/json" } }
        )

      result = client.complete(system: "s", user: "u", tools: tool_schema, tool_choice: tool_choice)

      expect(result[:stop_reason]).to eq("tool_use")
      expect(request).to have_been_requested.times(3)
    end

    it "retries retryable 429 responses for three total attempts" do
      request = stub_request(:post, url)
        .to_return(
          { status: 429, body: "rate limited" },
          { status: 429, body: "rate limited" },
          { status: 200, body: success_body, headers: { "Content-Type" => "application/json" } }
        )

      result = client.complete(system: "s", user: "u", tools: tool_schema, tool_choice: tool_choice)

      expect(result[:stop_reason]).to eq("tool_use")
      expect(request).to have_been_requested.times(3)
    end

    it "raises ApiError on 4xx responses without retrying" do
      request = stub_request(:post, url).to_return(status: 400, body: '{"error":"bad_request"}')

      expect do
        client.complete(system: "s", user: "u", tools: tool_schema, tool_choice: tool_choice)
      end.to raise_error(described_class::ApiError) { |error|
        expect(error.status).to eq(400)
        expect(error.body).to eq('{"error":"bad_request"}')
      }
      expect(request).to have_been_requested.once
    end

    it "raises TimeoutError when the request times out" do
      stub_request(:post, url).to_timeout

      expect do
        client.complete(system: "s", user: "u", tools: tool_schema, tool_choice: tool_choice)
      end.to raise_error(described_class::TimeoutError, /timed out/)
    end
  end

  def restore_env(*keys)
    old_values = keys.to_h { |key| [ key, ENV.fetch(key, nil) ] }
    yield
  ensure
    old_values.each do |key, value|
      value.nil? ? ENV.delete(key) : ENV[key] = value
    end
  end
end

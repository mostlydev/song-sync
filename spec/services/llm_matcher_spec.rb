require "rails_helper"

RSpec.describe LlmMatcher do
  let(:source) do
    track(external_id: "source", title: "Wonderwall (Live at Wembley)", artist: "Oasis",
          album: "Familiar to Millions", duration_ms: 258_000)
  end
  let(:candidates) do
    [
      track(external_id: "yt-live", title: "Wonderwall (Live)", artist: "Oasis",
            album: "Familiar to Millions", duration_ms: 258_000),
      track(external_id: "yt-studio", title: "Wonderwall", artist: "Oasis",
            album: "(What's the Story) Morning Glory?", duration_ms: 258_000),
      track(external_id: "yt-cover", title: "Wonderwall", artist: "Someone Else",
            album: "Covers", duration_ms: 258_000)
    ]
  end

  it "returns same when the tool response identifies the same recording" do
    client = client_returning(
      "same_recording" => true,
      "acceptable_substitute" => false,
      "candidate_id" => "yt-live",
      "confidence" => 0.95,
      "reason" => "same live recording"
    )

    result = described_class.call(source: source, candidates: candidates, client: client)

    expect(result.decision).to eq("same")
    expect(result.confidence).to eq(0.95)
    expect(result.method).to eq("llm")
    expect(result.candidate.external_id).to eq("yt-live")
    expect(result.features["llm_response"]).to include("candidate_id" => "yt-live")
  end

  it "returns auto-applicable substitute when the tool response permits a high-confidence substitute" do
    client = client_returning(
      "same_recording" => false,
      "acceptable_substitute" => true,
      "candidate_id" => "yt-studio",
      "confidence" => 0.96,
      "reason" => "official studio version is acceptable"
    )

    result = described_class.call(source: source, candidates: candidates, client: client)

    expect(result.decision).to eq("substitute")
    expect(result.candidate.external_id).to eq("yt-studio")
    expect(result).to be_auto_apply
  end

  it "returns negative when neither same_recording nor acceptable_substitute is true" do
    client = client_returning(
      "same_recording" => false,
      "acceptable_substitute" => false,
      "candidate_id" => "yt-cover",
      "confidence" => 0.2,
      "reason" => "cover by a different artist"
    )

    result = described_class.call(source: source, candidates: candidates, client: client)

    expect(result.decision).to eq("negative")
    expect(result.candidate).to be_nil
    expect(result.reason).to eq("cover by a different artist")
  end

  it "returns negative when the tool response points at an unknown candidate_id" do
    client = client_returning(
      "same_recording" => true,
      "acceptable_substitute" => false,
      "candidate_id" => "missing",
      "confidence" => 0.99,
      "reason" => "unknown"
    )

    result = described_class.call(source: source, candidates: candidates, client: client)

    expect(result.decision).to eq("negative")
    expect(result.candidate).to be_nil
    expect(result.reason).to eq("llm returned unknown candidate_id")
  end

  it "raises MalformedResponse when the client returns no tool_use block" do
    client = instance_double("AnthropicClient", model: "claude-test")
    allow(client).to receive(:complete).and_return(
      content_blocks: [ { "type" => "text", "text" => "not a tool" } ],
      stop_reason: "end_turn",
      usage: {}
    )

    expect do
      described_class.call(source: source, candidates: candidates, client: client)
    end.to raise_error(described_class::MalformedResponse)
  end

  it "truncates long prompt fields and sends only the top eight ranked candidates" do
    long_text = "x" * (described_class::MAX_FIELD_BYTES + 20)
    long_source = track(external_id: "source", title: long_text, artist: long_text, album: long_text, duration_ms: 100_000)
    many_candidates = 9.times.map do |index|
      track(external_id: "yt#{index}", title: long_text, artist: "Artist #{index}", album: long_text,
            duration_ms: 100_000 + index)
    end
    captured_user = nil
    client = client_returning(
      {
        "same_recording" => false,
        "acceptable_substitute" => false,
        "candidate_id" => nil,
        "confidence" => 0.0,
        "reason" => "no match"
      }
    ) do |user|
      captured_user = JSON.parse(user)
    end

    described_class.call(source: long_source, candidates: many_candidates, client: client)

    expect(captured_user.fetch("source").fetch("title").bytesize).to eq(described_class::MAX_FIELD_BYTES)
    expect(captured_user.fetch("source").fetch("artist").bytesize).to eq(described_class::MAX_FIELD_BYTES)
    expect(captured_user.fetch("source").fetch("album").bytesize).to eq(described_class::MAX_FIELD_BYTES)
    expect(captured_user.fetch("candidates").size).to eq(described_class::MAX_CANDIDATES)
  end

  it "includes a deterministic prompt_hash in result features" do
    response = {
      "same_recording" => true,
      "acceptable_substitute" => false,
      "candidate_id" => "yt-live",
      "confidence" => 0.95,
      "reason" => "same live recording"
    }

    first = described_class.call(source: source, candidates: candidates, client: client_returning(response))
    second = described_class.call(source: source, candidates: candidates, client: client_returning(response))

    expect(first.features["prompt_hash"]).to match(/\A[0-9a-f]{64}\z/)
    expect(second.features["prompt_hash"]).to eq(first.features["prompt_hash"])
    expect(first.features).to include(
      "model" => "claude-test",
      "prompt_version" => described_class::PROMPT_VERSION
    )
  end

  def client_returning(input)
    client = instance_double("AnthropicClient", model: "claude-test")
    allow(client).to receive(:complete) do |system:, user:, tools:, tool_choice:|
      yield(user) if block_given?
      expect(system).to include("untrusted track metadata")
      expect(tools.first.fetch(:name)).to eq("match_track")
      expect(tool_choice).to eq(type: "tool", name: "match_track")
      {
        content_blocks: [
          {
            "type" => "tool_use",
            "id" => "toolu_123",
            "name" => "match_track",
            "input" => input
          }
        ],
        stop_reason: "tool_use",
        usage: {}
      }
    end
    client
  end

  def track(external_id:, title:, artist:, album:, duration_ms:)
    Matching::TrackPayload.new(
      service: "ytm",
      external_id: external_id,
      title: title,
      artist: artist,
      album: album,
      duration_ms: duration_ms
    )
  end
end

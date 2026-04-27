class FakeAnthropicClient
  attr_reader :calls, :model

  def initialize(responses_by_source_title:, model: "claude-fake")
    @responses_by_source_title = responses_by_source_title
    @model = model
    @calls = []
  end

  def complete(system:, user:, tools:, tool_choice:)
    parsed_user = JSON.parse(user)
    title = parsed_user.fetch("source").fetch("title")
    input = @responses_by_source_title.fetch(title)
    @calls << { system: system, user: parsed_user, tools: tools, tool_choice: tool_choice }

    {
      content_blocks: [
        {
          "type" => "tool_use",
          "id" => "toolu_fake_#{calls.size}",
          "name" => "match_track",
          "input" => JSON.parse(JSON.generate(input))
        }
      ],
      stop_reason: "tool_use",
      usage: {}
    }
  end
end

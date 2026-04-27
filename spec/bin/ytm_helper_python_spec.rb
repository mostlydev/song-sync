require "rails_helper"
require "open3"
require "json"

RSpec.describe "bin/ytm_helper.py", type: :integration do
  let(:helper) { Rails.root.join("bin/ytm_helper.py").to_s }
  let(:python) { Rails.root.join(".venv/bin/python").to_s }

  def run(stdin: nil, args: [])
    Open3.capture3(python, helper, *args, stdin_data: stdin || "")
  end

  it "exits 0 with usage on --help" do
    out, _err, status = run(args: [ "--help" ])
    expect(status.exitstatus).to eq(0)
    expect(out).to match(/usage|commands/i)
  end

  it "exits non-zero with JSON error when stdin is empty" do
    out, _err, status = run(stdin: "")
    expect(status.exitstatus).not_to eq(0)
    body = JSON.parse(out)
    expect(body).to include("error" => "missing_input")
  end

  it "exits non-zero with JSON error for unknown commands" do
    payload = { command: "no_such_command", auth: {}, args: {} }.to_json
    out, _err, status = run(stdin: payload)
    expect(status.exitstatus).not_to eq(0)
    body = JSON.parse(out)
    expect(body).to include("error" => "unknown_command")
    expect(body).to include("command" => "no_such_command")
  end

  it "exits non-zero with JSON error when stdin is malformed JSON" do
    out, _err, status = run(stdin: "{not json")
    expect(status.exitstatus).not_to eq(0)
    body = JSON.parse(out)
    expect(body).to include("error" => "invalid_input")
  end

  describe "fixture-mode commands" do
    let(:fixtures_dir) { Rails.root.join("spec/fixtures/ytm_helper") }

    def call(command, args: {})
      payload = {
        command: command,
        auth: { fixture: true },
        args: args
      }.to_json
      out, _err, status = run(stdin: payload)
      [ status.exitstatus, JSON.parse(out) ]
    end

    it "validate_auth returns the fixture's ok+account" do
      code, body = call("validate_auth")
      expect(code).to eq(0)
      expect(body).to eq(JSON.parse(File.read(fixtures_dir.join("validate_auth.json"))))
    end

    it "list_playlists returns normalized playlists from the fixture" do
      code, body = call("list_playlists")
      expect(code).to eq(0)
      expect(body["playlists"].first).to include("external_id", "name", "track_count")
    end

    it "list_playlist_tracks returns normalized tracks for a given playlist_id" do
      code, body = call("list_playlist_tracks", args: { playlist_id: "PLfixture1" })
      expect(code).to eq(0)
      expect(body["tracks"].first).to include("external_id", "title", "artist", "album", "duration_ms")
      expect(body["tracks"].first).to have_key("isrc") # nullable
    end

    it "liked_tracks returns normalized tracks" do
      code, body = call("liked_tracks")
      expect(code).to eq(0)
      expect(body["tracks"]).to be_an(Array)
    end

    it "list_playlist_tracks errors clearly when args.playlist_id is missing" do
      code, body = call("list_playlist_tracks")
      expect(code).not_to eq(0)
      expect(body).to include("error" => "missing_arg", "arg" => "playlist_id")
    end

    it "search_tracks returns normalized track candidates" do
      code, body = call("search_tracks", args: { query: "Wonderwall", limit: 20 })
      expect(code).to eq(0)
      expect(body["tracks"].first).to include("external_id", "title", "artist", "album", "duration_ms")
    end

    it "create_playlist returns the created playlist external id" do
      code, body = call("create_playlist", args: { name: "Road Trip", description: "Drive", privacy: "PRIVATE" })
      expect(code).to eq(0)
      expect(body).to include("external_id" => "PLcreatedfixture")
    end

    it "add_tracks returns added and duplicate counts" do
      code, body = call("add_tracks", args: { playlist_id: "PLfixture1", track_ids: [ "ytmtrack1", "ytmtrack2" ] })
      expect(code).to eq(0)
      expect(body).to include("added" => 2, "duplicates" => 0)
    end

    it "add_to_liked returns liked count" do
      code, body = call("add_to_liked", args: { track_ids: [ "ytmtrack1", "ytmtrack2" ] })
      expect(code).to eq(0)
      expect(body).to include("liked" => 2)
    end

    it "write commands no-op on empty track ids" do
      code, body = call("add_tracks", args: { playlist_id: "PLfixture1", track_ids: [] })
      expect(code).to eq(0)
      expect(body).to include("added" => 0, "duplicates" => 0)

      code, body = call("add_to_liked", args: { track_ids: [] })
      expect(code).to eq(0)
      expect(body).to include("liked" => 0)
    end

    it "write commands validate required args before fixture lookup" do
      code, body = call("search_tracks")
      expect(code).not_to eq(0)
      expect(body).to include("error" => "missing_arg", "arg" => "query")

      code, body = call("create_playlist")
      expect(code).not_to eq(0)
      expect(body).to include("error" => "missing_arg", "arg" => "name")

      code, body = call("add_tracks", args: { playlist_id: "PLfixture1" })
      expect(code).not_to eq(0)
      expect(body).to include("error" => "missing_arg", "arg" => "track_ids")
    end
  end
end

require "rails_helper"

RSpec.describe YtmClient do
  let(:user) { create(:user) }
  let(:service_account) do
    create(:service_account, user: user, service: "ytm",
                              credentials: { auth_type: "browser", auth_json: '{"X-Goog-AuthUser":"0"}', fixture: true })
  end
  subject(:client) { described_class.new(service_account: service_account) }

  describe "#list_playlists" do
    it "returns normalized playlists from the helper" do
      result = client.list_playlists
      expect(result).to be_an(Array)
      first = result.first
      expect(first).to include(:external_id, :name, :track_count)
    end

    it "filters out the synthetic 'LM' library entry (handled separately by liked_tracks)" do
      runner = class_double("YtmHelperRunner")
      allow(runner).to receive(:call).and_return(
        "playlists" => [
          { "external_id" => "PL123", "name" => "Road Trip", "track_count" => 12 },
          { "external_id" => "LM",    "name" => "Liked Music", "track_count" => 1859 },
          { "external_id" => "PL456", "name" => "Coding", "track_count" => 8 }
        ]
      )
      client = described_class.new(service_account: service_account, runner: runner)

      ids = client.list_playlists.map { |p| p[:external_id] }

      expect(ids).to eq(%w[PL123 PL456])
    end
  end

  describe "#list_playlist_tracks" do
    it "returns normalized tracks for a playlist" do
      tracks = client.list_playlist_tracks(playlist_external_id: "PLfixture1")
      expect(tracks).to be_an(Array)
      expect(tracks.first).to include(:external_id, :title, :artist, :album, :duration_ms, :isrc)
    end
  end

  describe "#liked_tracks" do
    it "returns the user's YTM liked songs" do
      tracks = client.liked_tracks
      expect(tracks).to be_an(Array)
    end

    it "drops tracks missing external_id, title, or artist" do
      runner = class_double("YtmHelperRunner")
      allow(runner).to receive(:call).and_return(
        "tracks" => [
          { "external_id" => "vid1", "title" => "Real", "artist" => "A", "album" => nil, "duration_ms" => 1000, "isrc" => nil },
          { "external_id" => nil,    "title" => "NoId", "artist" => "B", "album" => nil, "duration_ms" => 2000, "isrc" => nil },
          { "external_id" => "vid3", "title" => "",     "artist" => "C", "album" => nil, "duration_ms" => 3000, "isrc" => nil },
          { "external_id" => "vid4", "title" => "Anon", "artist" => "",  "album" => nil, "duration_ms" => 4000, "isrc" => nil }
        ]
      )
      client = described_class.new(service_account: service_account, runner: runner)

      tracks = client.liked_tracks

      expect(tracks.map { |t| t[:external_id] }).to eq([ "vid1" ])
    end
  end

  describe "#service_name" do
    it "is 'ytm'" do
      expect(client.service_name).to eq("ytm")
    end
  end

  describe "#search_tracks" do
    it "returns normalized search candidates from the helper" do
      results = client.search_tracks(query: "Wonderwall", limit: 20)
      expect(results).to be_an(Array)
      expect(results.first).to include(:external_id, :title, :artist, :album, :duration_ms, :isrc)
    end
  end

  describe "#create_playlist" do
    it "returns the new external_id with the requested name preserved" do
      result = client.create_playlist(name: "Road Trip", description: "Drive")
      expect(result).to include(external_id: "PLcreatedfixture", name: "Road Trip")
    end

    it "passes name/description/privacy through to the helper" do
      runner = class_double(YtmHelperRunner)
      expect(runner).to receive(:call).with(
        command: "create_playlist",
        args: hash_including(name: "X", description: "Y", privacy: "PRIVATE"),
        auth: anything
      ).and_return({ "external_id" => "PLnew" })

      described_class.new(service_account: service_account, runner: runner)
        .create_playlist(name: "X", description: "Y")
    end
  end

  describe "#add_tracks_to_playlist" do
    it "returns added/duplicates counts and forwards args to helper" do
      result = client.add_tracks_to_playlist(playlist_external_id: "PLfixture1",
                                              track_external_ids: [ "ytmtrack1", "ytmtrack2" ])
      expect(result).to include(added: 2, duplicates: 0)
    end

    it "no-ops on empty ids without calling helper" do
      runner = class_double(YtmHelperRunner)
      expect(runner).not_to receive(:call)

      result = described_class.new(service_account: service_account, runner: runner)
        .add_tracks_to_playlist(playlist_external_id: "PLfixture1", track_external_ids: [])

      expect(result).to include(added: 0, duplicates: 0)
    end
  end

  describe "#add_to_liked" do
    it "returns the liked count" do
      result = client.add_to_liked(track_external_ids: [ "ytmtrack1", "ytmtrack2" ])
      expect(result).to include(liked: 2)
    end

    it "no-ops on empty ids without calling helper" do
      runner = class_double(YtmHelperRunner)
      expect(runner).not_to receive(:call)
      result = described_class.new(service_account: service_account, runner: runner)
        .add_to_liked(track_external_ids: [])
      expect(result).to include(liked: 0)
    end
  end
end

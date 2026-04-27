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
  end

  describe "#service_name" do
    it "is 'ytm'" do
      expect(client.service_name).to eq("ytm")
    end
  end
end

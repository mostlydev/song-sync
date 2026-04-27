require "rails_helper"

RSpec.describe "Review resolve round trip", type: :integration do
  let(:user) { create(:user) }
  let!(:spotify_account) { create(:service_account, user: user, service: "spotify") }
  let!(:ytm_account) { create(:service_account, user: user, service: "ytm") }
  let(:source_title) { "Wonderwall (Live at Wembley)" }
  let(:source_track) { track(id: "spotify-live", title: source_title, album: "Live at Wembley", duration_ms: 258_000) }
  let(:ytm_candidates) do
    [
      track(id: "wonderwall-studio", title: "Wonderwall", album: "Morning Glory", duration_ms: 258_000, isrc: "STUDIO"),
      track(id: "wonderwall-live", title: source_title, album: "Different Live", duration_ms: 278_000),
      track(id: "wonderwall-cover", title: source_title, artist: "Other Artist", album: "Covers", duration_ms: 278_000)
    ]
  end
  let(:spotify_client) do
    FakeMusicClient.new(
      service: "spotify",
      playlists: {
        "spotify-road-trip" => {
          meta: { external_id: "spotify-road-trip", name: "Road Trip", description: nil, track_count: 1, owner_id: "me" },
          tracks: [ source_track ]
        }
      }
    )
  end
  let(:ytm_client) do
    FakeMusicClient.new(
      service: "ytm",
      playlists: {},
      search_results: { "Wonderwall" => ytm_candidates }
    )
  end

  it "uses a resolved review on the next sync and can rebuild the mapping from manual cache" do
    anthropic_client = FakeAnthropicClient.new(
      responses_by_source_title: {
        source_title => {
          "same_recording" => false,
          "acceptable_substitute" => true,
          "candidate_id" => "wonderwall-studio",
          "confidence" => 0.81,
          "reason" => "acceptable substitute but not enough to auto-apply"
        }
      }
    )
    allow(AnthropicClient).to receive(:from_env).and_return(anthropic_client)

    run_sync

    canonical_track = CanonicalTrack.find_by!(title: source_title)
    review = MatchReview.find_by!(
      source_service: "canonical",
      source_external_id: canonical_track.id.to_s,
      target_service: "ytm"
    )
    expect(review.status).to eq("open")
    expect(review.recommended_candidate.fetch("external_id")).to eq("wonderwall-studio")
    expect(review.candidates.map { |candidate| candidate.fetch("external_id") })
      .to contain_exactly("wonderwall-studio", "wonderwall-live", "wonderwall-cover")
    expect(review.decision_features).to include("cascade", "llm")
    expect(TrackMapping.find_by(canonical_track: canonical_track, service: "ytm")).to be_nil
    expect(ytm_client.calls[:add_tracks_to_playlist]).to be_empty
    expect(anthropic_client.calls.size).to eq(1)

    ReviewQueue::Resolver.call(review_id: review.id, chosen_external_id: "wonderwall-studio")

    mapping = TrackMapping.find_by!(canonical_track: canonical_track, service: "ytm", external_id: "wonderwall-studio")
    expect(mapping.raw_metadata.fetch("external_id")).to eq("wonderwall-studio")
    cache = MatchCache.find_by!(
      service_a: "canonical",
      external_id_a: canonical_track.id.to_s,
      service_b: "ytm",
      external_id_b: "wonderwall-studio"
    )
    expect(cache.decision).to eq("same")
    expect(cache.method).to eq("manual")
    expect(review.reload.status).to eq("resolved")
    expect(review.chosen_external_id).to eq("wonderwall-studio")

    run_sync

    expect(MatchReview.count).to eq(1)
    expect(anthropic_client.calls.size).to eq(1)
    expect(ytm_client.calls[:add_tracks_to_playlist].last).to eq([ ytm_playlist_mapping.external_id, [ "wonderwall-studio" ] ])

    clear_ytm_playlist!(ytm_playlist_mapping.external_id)
    mapping.destroy!

    run_sync

    expect(anthropic_client.calls.size).to eq(1)
    expect(TrackMapping.find_by!(canonical_track: canonical_track, service: "ytm").external_id).to eq("wonderwall-studio")
    expect(MatchCache.find_by!(id: cache.id).method).to eq("manual")
    expect(ytm_client.calls[:add_tracks_to_playlist].last).to eq([ ytm_playlist_mapping.external_id, [ "wonderwall-studio" ] ])
  end

  def run_sync
    SyncOrchestrator.call(user: user, clients: { spotify: spotify_client, ytm: ytm_client })
  end

  def track(id:, title:, artist: "Oasis", album:, duration_ms:, isrc: nil)
    { external_id: id, title: title, artist: artist, album: album, duration_ms: duration_ms, isrc: isrc }
  end

  def ytm_playlist_mapping
    CanonicalPlaylist.find_by!(user: user, name: "Road Trip").playlist_mappings.find_by!(service: "ytm")
  end

  def clear_ytm_playlist!(playlist_external_id)
    playlist = ytm_playlists.fetch(playlist_external_id)
    playlist[:tracks].clear
    playlist[:meta][:track_count] = 0
  end

  def ytm_playlists
    ytm_client.send(:instance_variable_get, :@playlists)
  end
end

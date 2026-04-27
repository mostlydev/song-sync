require "rails_helper"

RSpec.describe "LLM matcher review loop", type: :integration do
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

  it "auto-applies an LLM same-recording verdict and reuses the positive cache on rerun" do
    anthropic_client = fake_anthropic_client(
      "same_recording" => true,
      "acceptable_substitute" => false,
      "candidate_id" => "wonderwall-live",
      "confidence" => 0.94,
      "reason" => "same live recording"
    )
    allow(AnthropicClient).to receive(:from_env).and_return(anthropic_client)

    run_sync

    canonical_track = CanonicalTrack.find_by!(title: source_title)
    expect(TrackMapping.find_by!(canonical_track: canonical_track, service: "ytm").external_id).to eq("wonderwall-live")
    cache = MatchCache.find_by!(
      service_a: "canonical",
      external_id_a: canonical_track.id.to_s,
      service_b: "ytm",
      external_id_b: "wonderwall-live"
    )
    expect(cache.decision).to eq("same")
    expect(cache.method).to eq("llm")
    expect(cache.features.fetch("prompt_hash")).to match(/\A[0-9a-f]{64}\z/)
    expect(anthropic_client.calls.size).to eq(1)
    expect(MatchReview.count).to eq(0)
    expect(llm_calls_for_last_run("ytm")).to eq(1)

    mapping_count = TrackMapping.count
    run_sync

    expect(anthropic_client.calls.size).to eq(1)
    expect(TrackMapping.count).to eq(mapping_count)
    expect(MatchReview.count).to eq(0)
    expect(llm_calls_for_last_run("ytm")).to eq(0)

    ytm_playlist_id = ytm_playlist_mapping.external_id
    clear_ytm_playlist!(ytm_playlist_id)
    TrackMapping.find_by!(canonical_track: canonical_track, service: "ytm", external_id: "wonderwall-live").destroy!

    run_sync

    expect(anthropic_client.calls.size).to eq(1)
    expect(TrackMapping.find_by!(canonical_track: canonical_track, service: "ytm").external_id).to eq("wonderwall-live")
    expect(llm_calls_for_last_run("ytm")).to eq(0)
  end

  it "caches review-tier LLM verdicts as ambiguous and never auto-materializes them on rerun" do
    anthropic_client = fake_anthropic_client(
      "same_recording" => false,
      "acceptable_substitute" => true,
      "candidate_id" => "wonderwall-studio",
      "confidence" => 0.81,
      "reason" => "acceptable substitute but not enough to auto-apply"
    )
    allow(AnthropicClient).to receive(:from_env).and_return(anthropic_client)

    run_sync

    canonical_track = CanonicalTrack.find_by!(title: source_title)
    expect(TrackMapping.find_by(canonical_track: canonical_track, service: "ytm")).to be_nil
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
    cache = MatchCache.find_by!(
      service_a: "canonical",
      external_id_a: canonical_track.id.to_s,
      service_b: "ytm",
      external_id_b: "wonderwall-studio"
    )
    expect(cache.decision).to eq("ambiguous")
    expect(cache.method).to eq("llm")
    expect(cache.features.dig("llm_response", "acceptable_substitute")).to be(true)
    expect(anthropic_client.calls.size).to eq(1)
    expect(ytm_client.calls[:add_tracks_to_playlist]).to be_empty
    expect(llm_calls_for_last_run("ytm")).to eq(1)

    run_sync

    expect(anthropic_client.calls.size).to eq(1)
    expect(TrackMapping.find_by(canonical_track: canonical_track, service: "ytm")).to be_nil
    expect(MatchReview.count).to eq(1)
    expect(MatchCache.count).to eq(1)
    expect(ytm_client.calls[:add_tracks_to_playlist]).to be_empty
    expect(llm_calls_for_last_run("ytm")).to eq(0)
  end

  def fake_anthropic_client(response)
    FakeAnthropicClient.new(responses_by_source_title: { source_title => response })
  end

  def run_sync
    SyncOrchestrator.call(user: user, clients: { spotify: spotify_client, ytm: ytm_client })
  end

  def track(id:, title:, artist: "Oasis", album:, duration_ms:, isrc: nil)
    { external_id: id, title: title, artist: artist, album: album, duration_ms: duration_ms, isrc: isrc }
  end

  def llm_calls_for_last_run(service)
    SyncRun.last.sync_run_services.find_by!(service: service).llm_calls_count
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

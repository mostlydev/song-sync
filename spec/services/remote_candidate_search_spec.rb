require "rails_helper"

RSpec.describe RemoteCandidateSearch do
  let(:target_client) { instance_double("YtmClient", service_name: "ytm") }
  let(:source) do
    Matching::TrackPayload.new(service: "spotify", external_id: "sp1", title: "Wonderwall (Remastered 2011)",
                                artist: "Oasis", duration_ms: 258_000, isrc: nil)
  end

  it "queries target with title + primary artist and returns Matching::TrackPayloads" do
    five_results = (1..5).map do |i|
      { external_id: "yt#{i}", title: "Wonderwall", artist: "Oasis", album: "Morning Glory", duration_ms: 258_000, isrc: nil }
    end
    expect(target_client).to receive(:search_tracks).with(query: "Wonderwall (Remastered 2011) Oasis", limit: 20)
      .and_return(five_results)

    results = described_class.call(target_client: target_client, source_payload: source)

    expect(results).to all(be_a(Matching::TrackPayload))
    expect(results.first.service).to eq("ytm")
    expect(results.map(&:external_id)).to eq(%w[yt1 yt2 yt3 yt4 yt5])
  end

  it "falls back to stripped-parenthetical query when initial result count < 5" do
    allow(target_client).to receive(:search_tracks)
      .with(query: "Wonderwall (Remastered 2011) Oasis", limit: 20)
      .and_return([ { external_id: "yt1", title: "Wonderwall", artist: "Oasis", duration_ms: 258_000, isrc: nil } ])
    expect(target_client).to receive(:search_tracks)
      .with(query: a_string_matching(/Wonderwall\s+Oasis/), limit: 20)
      .and_return([ { external_id: "yt2", title: "Wonderwall", artist: "Oasis", duration_ms: 259_000, isrc: nil } ])

    results = described_class.call(target_client: target_client, source_payload: source)

    expect(results.map(&:external_id)).to contain_exactly("yt1", "yt2")
  end

  it "dedupes results by external_id when fallback overlaps with primary" do
    allow(target_client).to receive(:search_tracks)
      .with(query: "Wonderwall (Remastered 2011) Oasis", limit: 20)
      .and_return([ { external_id: "yt1", title: "Wonderwall", artist: "Oasis", duration_ms: 258_000, isrc: nil } ])
    allow(target_client).to receive(:search_tracks)
      .with(query: a_string_matching(/Wonderwall\s+Oasis/), limit: 20)
      .and_return([ { external_id: "yt1", title: "Wonderwall", artist: "Oasis", duration_ms: 258_000, isrc: nil } ])

    results = described_class.call(target_client: target_client, source_payload: source)

    expect(results.map(&:external_id)).to eq([ "yt1" ])
  end

  it "does not call fallback when primary returns >= 5 results" do
    five = (1..5).map { |i| { external_id: "yt#{i}", title: "Wonderwall", artist: "Oasis", duration_ms: 258_000, isrc: nil } }
    expect(target_client).to receive(:search_tracks).once.and_return(five)

    described_class.call(target_client: target_client, source_payload: source)
  end
end

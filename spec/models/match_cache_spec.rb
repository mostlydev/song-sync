require "rails_helper"

RSpec.describe MatchCache, type: :model do
  it "stores a decision with confidence and method" do
    entry = MatchCache.create!(
      service_a: "spotify", external_id_a: "sp:1",
      service_b: "ytm", external_id_b: "yt:1",
      decision: "same", confidence: 0.99, method: "isrc"
    )
    expect(entry).to be_persisted
  end

  it "lookups are order-independent via #find_decision" do
    MatchCache.create!(
      service_a: "spotify", external_id_a: "sp:1",
      service_b: "ytm", external_id_b: "yt:1",
      decision: "same", confidence: 0.99, method: "isrc"
    )
    found = MatchCache.find_decision(service_a: "ytm", external_id_a: "yt:1", service_b: "spotify", external_id_b: "sp:1")
    expect(found&.decision).to eq("same")
  end

  it "accepts the 'manual' method (operator-resolved review writes)" do
    expect(MatchCache::METHODS).to include("manual")

    entry = MatchCache.create!(
      service_a: "canonical", external_id_a: "1",
      service_b: "ytm", external_id_b: "yt:1",
      decision: "same", confidence: 1.0, method: "manual"
    )
    expect(entry).to be_persisted
  end
end

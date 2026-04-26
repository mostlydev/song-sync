require "rails_helper"

RSpec.describe PlaylistNormalization do
  it "lowercases the name" do
    expect(described_class.key_for("Road Trip")).to eq("road trip")
  end

  it "collapses internal whitespace and trims" do
    expect(described_class.key_for("  road   trip  ")).to eq("road trip")
  end

  it "treats accented and composed forms as equivalent" do
    expect(described_class.key_for("Café")).to eq(described_class.key_for("Café"))
  end

  it "strips combining marks so accented letters fold to ASCII base" do
    expect(described_class.key_for("Café")).to eq("cafe")
  end

  it "preserves emoji" do
    expect(described_class.key_for("Road Trip 🚗")).to eq("road trip 🚗")
  end

  it "preserves punctuation" do
    expect(described_class.key_for("Pop, Rock & Roll!")).to eq("pop, rock & roll!")
  end

  it "is idempotent" do
    once = described_class.key_for("Café Set")
    twice = described_class.key_for(once)
    expect(twice).to eq(once)
  end

  it "handles nil and blank gracefully" do
    expect(described_class.key_for(nil)).to eq("")
    expect(described_class.key_for("")).to eq("")
    expect(described_class.key_for("   ")).to eq("")
  end
end

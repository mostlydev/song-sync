require "rails_helper"

RSpec.describe LlmBudget do
  describe "#try_consume" do
    it "returns true while under cap, then false once exhausted" do
      budget = described_class.new(max: 3)

      expect(budget.try_consume).to be true
      expect(budget.try_consume).to be true
      expect(budget.try_consume).to be true
      expect(budget.try_consume).to be false
      expect(budget.try_consume).to be false
    end

    it "honors a zero cap by refusing every call" do
      budget = described_class.new(max: 0)

      expect(budget.try_consume).to be false
    end
  end

  describe "#remaining" do
    it "starts at max and decreases per successful consume" do
      budget = described_class.new(max: 5)

      expect(budget.remaining).to eq(5)
      budget.try_consume
      expect(budget.remaining).to eq(4)
      2.times { budget.try_consume }
      expect(budget.remaining).to eq(2)
    end

    it "stops at zero and does not go negative" do
      budget = described_class.new(max: 1)
      4.times { budget.try_consume }

      expect(budget.remaining).to eq(0)
    end
  end

  describe "#consumed" do
    it "starts at 0 and reflects only successful consumes" do
      budget = described_class.new(max: 2)

      expect(budget.consumed).to eq(0)
      budget.try_consume
      expect(budget.consumed).to eq(1)
      budget.try_consume
      budget.try_consume
      budget.try_consume
      expect(budget.consumed).to eq(2)
    end
  end
end

class LlmBudget
  attr_reader :max

  def initialize(max:)
    @max = max.to_i
    @remaining = @max
  end

  def try_consume
    return false if @remaining <= 0

    @remaining -= 1
    true
  end

  def remaining
    @remaining
  end

  def consumed
    @max - @remaining
  end
end

class RateLimiter
  DEFAULT_RATE = 5

  @buckets = {}
  @mutex = Mutex.new

  class << self
    attr_reader :buckets, :mutex

    def for(user_id:, service:, rate_per_second: DEFAULT_RATE)
      key = [ user_id, service.to_s ]
      mutex.synchronize do
        buckets[key] ||= new(rate_per_second: rate_per_second)
      end
    end

    def reset!
      mutex.synchronize { buckets.clear }
    end
  end

  def initialize(rate_per_second:, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    @rate_per_second = rate_per_second
    @clock = clock
    @sleep_proc = ->(duration) { sleep(duration) }
    @tokens = rate_per_second.to_f
    @last_refill = clock.call
    @local_mutex = Mutex.new
  end

  def throttle
    wait_for_token
    yield
  end

  private

  def wait_for_token
    @local_mutex.synchronize do
      now = @clock.call
      elapsed = now - @last_refill
      @tokens = [ @tokens + elapsed * @rate_per_second, @rate_per_second.to_f ].min
      @last_refill = now

      if @tokens < 1.0
        deficit = 1.0 - @tokens
        wait = deficit / @rate_per_second
        @sleep_proc.call(wait)
        @tokens = 1.0
        @last_refill += wait
      end

      @tokens -= 1.0
    end
  end
end

class SyncLockManager
  class Held < StandardError
    def initialize(user:)
      super("Sync already in progress for user #{user.id}")
    end
  end

  DEFAULT_TTL = 30.minutes

  def self.with_user_lock(user:, holder:, ttl: DEFAULT_TTL)
    new(user: user, holder: holder, ttl: ttl).with_lock { yield }
  end

  def initialize(user:, holder:, ttl: DEFAULT_TTL)
    @user = user
    @holder = holder.to_s
    @ttl = ttl
  end

  def with_lock
    acquire!
    yield
  ensure
    release! if acquired?
  end

  private

  attr_reader :user, :holder, :ttl

  def acquire!
    now = Time.current
    expires_at = now + ttl

    begin
      SyncLock.create!(
        user: user,
        holder_id: holder,
        acquired_at: now,
        expires_at: expires_at
      )
      @acquired = true
    rescue ActiveRecord::RecordNotUnique
      takeover_expired_lock!(now: now, expires_at: expires_at)
    end
  end

  def takeover_expired_lock!(now:, expires_at:)
    updated = SyncLock
      .where(user: user)
      .where("expires_at < ?", now)
      .update_all(
        holder_id: holder,
        acquired_at: now,
        expires_at: expires_at,
        updated_at: now
      )

    raise Held.new(user: user) unless updated == 1

    @acquired = true
  end

  def release!
    SyncLock.where(user: user, holder_id: holder).delete_all
  end

  def acquired?
    @acquired == true
  end
end

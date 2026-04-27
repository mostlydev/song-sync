require "rails_helper"

RSpec.describe SyncLockManager do
  let(:user) { create(:user) }

  it "acquires the lock, yields, and releases it" do
    yielded = false

    described_class.with_user_lock(user: user, holder: "worker-1") do
      yielded = true
      lock = SyncLock.find_by!(user: user)
      expect(lock.holder_id).to eq("worker-1")
      expect(lock.expires_at).to be > Time.current
    end

    expect(yielded).to eq(true)
    expect(SyncLock.where(user: user)).to be_empty
  end

  it "rejects an unexpired lock held by another holder" do
    SyncLock.create!(
      user: user,
      holder_id: "worker-1",
      acquired_at: 1.minute.ago,
      expires_at: 10.minutes.from_now
    )

    expect do
      described_class.with_user_lock(user: user, holder: "worker-2") { :never }
    end.to raise_error(described_class::Held)

    expect(SyncLock.find_by!(user: user).holder_id).to eq("worker-1")
  end

  it "takes over an expired lock and releases the new holder" do
    SyncLock.create!(
      user: user,
      holder_id: "old-worker",
      acquired_at: 1.hour.ago,
      expires_at: 1.minute.ago
    )

    described_class.with_user_lock(user: user, holder: "new-worker") do
      lock = SyncLock.find_by!(user: user)
      expect(lock.holder_id).to eq("new-worker")
      expect(lock.acquired_at).to be > 5.seconds.ago
    end

    expect(SyncLock.where(user: user)).to be_empty
  end

  it "releases the lock when the block raises" do
    expect do
      described_class.with_user_lock(user: user, holder: "worker-1") do
        raise "boom"
      end
    end.to raise_error(RuntimeError, "boom")

    expect(SyncLock.where(user: user)).to be_empty
  end

  it "does not release a lock taken over by a different holder inside the block" do
    described_class.with_user_lock(user: user, holder: "worker-1") do
      SyncLock.find_by!(user: user).update!(holder_id: "worker-2")
    end

    lock = SyncLock.find_by!(user: user)
    expect(lock.holder_id).to eq("worker-2")
  ensure
    SyncLock.where(user: user).delete_all
  end
end

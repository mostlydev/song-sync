require "rails_helper"

RSpec.describe SyncLock do
  let(:user) { create(:user) }

  it "stores a holder and expiration for one user" do
    lock = described_class.create!(
      user: user,
      holder_id: "worker-1",
      acquired_at: Time.current,
      expires_at: 30.minutes.from_now
    )

    expect(lock.user).to eq(user)
    expect(lock.holder_id).to eq("worker-1")
    expect(lock.expires_at).to be_future
  end
end

require "rails_helper"

RSpec.describe User, type: :model do
  it "is valid with an email" do
    expect(build(:user)).to be_valid
  end

  it "defaults local_only to false for new records" do
    expect(User.new.local_only).to eq(false)
  end

  it "requires a unique email" do
    create(:user, email: "w@example.com")
    expect { create(:user, email: "w@example.com") }.to raise_error(ActiveRecord::RecordInvalid)
  end

  it "seeds a local user convenience finder" do
    local = User.local
    expect(local.local_only).to eq(true)
    expect(local.email).to eq("local@song-sync.invalid")
    expect(User.local).to eq(local)
  end

  it "exposes user-scoped associations" do
    user = create(:user)
    expect(user.service_accounts).to be_empty
    expect(user.canonical_playlists).to be_empty
    expect(user.sync_runs).to be_empty
  end
end

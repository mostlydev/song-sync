require "rails_helper"

RSpec.describe ServiceAccount, type: :model do
  let(:user) { create(:user) }

  it "is valid with user, service, credentials" do
    expect(build(:service_account, user: user)).to be_valid
  end

  it "enforces uniqueness on (user, service)" do
    create(:service_account, user: user, service: "spotify")
    expect {
      create(:service_account, user: user, service: "spotify")
    }.to raise_error(ActiveRecord::RecordInvalid)
  end

  it "encrypts credentials at rest" do
    account = create(:service_account, user: user, credentials: { access_token: "secret-123" })
    raw = ServiceAccount.connection.execute(
      "SELECT credentials FROM service_accounts WHERE id = #{account.id}"
    ).first
    serialized = raw.is_a?(Hash) ? raw["credentials"] : raw.first
    expect(serialized.to_s).not_to include("secret-123")
  end

  it "round-trips decrypted credentials" do
    account = create(:service_account, user: user, credentials: { access_token: "abc" })
    expect(account.reload.credentials).to eq("access_token" => "abc")
  end

  it "supports reauth_required? based on status" do
    account = build(:service_account, status: "reauth_required")
    expect(account.reauth_required?).to eq(true)
  end
end

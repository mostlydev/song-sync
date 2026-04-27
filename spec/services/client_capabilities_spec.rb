require "rails_helper"

RSpec.describe ClientCapabilities do
  let(:user) { create(:user) }

  describe SpotifyClient do
    let(:account) do
      create(:service_account, user: user, service: "spotify",
                                credentials: { access_token: "tok", refresh_token: "ref",
                                               expires_at: 1.hour.from_now.to_i })
    end
    subject(:client) { described_class.new(service_account: account) }

    it "declares write and liked-track capabilities" do
      expect(described_class.included_modules).to include(ClientCapabilities)
      expect(described_class::SUPPORTS_LIKED_TRACKS).to eq(true)
      expect(described_class::SUPPORTS_PLAYLIST_CREATE).to eq(true)
      expect(described_class::SUPPORTS_BATCH_ADD).to eq(true)
    end

    it "exposes the uniform lifecycle interface" do
      expect(client.service_name).to eq("spotify")
      expect(client.reauth_required?).to eq(false)
      expect(client.refresh!).to eq(true)

      stub_request(:get, "https://api.spotify.com/v1/me")
        .with(headers: { "Authorization" => "Bearer tok" })
        .to_return(status: 200, body: { id: "spotify-user-1" }.to_json,
                   headers: { "Content-Type" => "application/json" })
      expect(client.validate!).to eq(true)
    end

    it "delegates reauth_required? to the service account" do
      account.update!(status: "reauth_required")
      expect(client.reauth_required?).to eq(true)
    end
  end

  describe YtmClient do
    let(:account) do
      create(:service_account, user: user, service: "ytm",
                                credentials: { auth_type: "browser", auth_json: "{}", fixture: true })
    end
    subject(:client) { described_class.new(service_account: account) }

    it "declares write and liked-track capabilities" do
      expect(described_class.included_modules).to include(ClientCapabilities)
      expect(described_class::SUPPORTS_LIKED_TRACKS).to eq(true)
      expect(described_class::SUPPORTS_PLAYLIST_CREATE).to eq(true)
      expect(described_class::SUPPORTS_BATCH_ADD).to eq(true)
    end

    it "exposes the uniform lifecycle interface" do
      expect(client.service_name).to eq("ytm")
      expect(client.reauth_required?).to eq(false)
      expect(client.refresh!).to eq(true)
      expect(client.validate!).to eq(true)
    end

    it "raises InvalidBundle when validate_auth returns ok false" do
      runner = class_double(YtmHelperRunner)
      allow(runner).to receive(:call).with(command: "validate_auth", args: {}, auth: account.credentials)
        .and_return("ok" => false, "reason" => "expired")

      expect {
        described_class.new(service_account: account, runner: runner).validate!
      }.to raise_error(YtmAuthorization::InvalidBundle, /expired/)
    end

    it "delegates reauth_required? to the service account" do
      account.update!(status: "reauth_required")
      expect(client.reauth_required?).to eq(true)
    end
  end
end

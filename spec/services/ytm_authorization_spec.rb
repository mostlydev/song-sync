require "rails_helper"

RSpec.describe YtmAuthorization do
  let(:auth_json) { { "cookie" => "SID=fake" }.to_json }
  let(:account_payload) do
    {
      "ok" => true,
      "account" => {
        "external_user_id" => "UCfixture",
        "name" => "Fixture Account"
      }
    }
  end

  describe ".from_bundle" do
    it "validates a browser auth bundle and returns store-ready credentials" do
      allow(YtmHelperRunner).to receive(:call).and_return(account_payload)

      result = described_class.from_bundle(
        auth_type: "browser",
        auth_json: auth_json,
        headers_raw: "cookie: SID=fake"
      )

      expect(result).to eq(
        credentials: {
          "auth_type" => "browser",
          "auth_json" => auth_json,
          "headers_raw" => "cookie: SID=fake"
        },
        external_user_id: "UCfixture"
      )
      expect(YtmHelperRunner).to have_received(:call).with(
        command: "validate_auth",
        auth: result[:credentials],
        args: {}
      )
    end

    it "includes OAuth client credentials for OAuth bundles" do
      allow(YtmHelperRunner).to receive(:call).and_return(account_payload)

      result = described_class.from_bundle(
        auth_type: "oauth",
        auth_json: { "refresh_token" => "refresh" }.to_json,
        oauth_client_id: "client-id",
        oauth_client_secret: "client-secret"
      )

      expect(result[:credentials]).to include(
        "auth_type" => "oauth",
        "oauth_client_id" => "client-id",
        "oauth_client_secret" => "client-secret"
      )
    end

    it "returns credentials that can be stored on a service account" do
      allow(YtmHelperRunner).to receive(:call).and_return(account_payload)
      user = create(:user)

      result = described_class.from_bundle(auth_type: "browser", auth_json: auth_json)
      account = create(
        :service_account,
        user: user,
        service: "ytm",
        credentials: result[:credentials],
        external_user_id: result[:external_user_id]
      )

      expect(account.reload.credentials).to eq(result[:credentials])
      expect(account.external_user_id).to eq("UCfixture")
    end

    it "raises InvalidBundle when the helper returns ok false" do
      allow(YtmHelperRunner).to receive(:call).and_return(
        "ok" => false,
        "reason" => "expired"
      )

      expect do
        described_class.from_bundle(auth_type: "browser", auth_json: auth_json)
      end.to raise_error(described_class::InvalidBundle, /expired/)
    end

    it "wraps helper errors as InvalidBundle" do
      helper_error = YtmHelperRunner::HelperError.new(
        payload: { "error" => "bad_auth", "message" => "invalid cookie" },
        stderr: "diagnostic"
      )
      allow(YtmHelperRunner).to receive(:call).and_raise(helper_error)

      expect do
        described_class.from_bundle(auth_type: "browser", auth_json: auth_json)
      end.to raise_error(described_class::InvalidBundle, /invalid cookie/)
    end

    it "rejects unsupported auth types before invoking the helper" do
      expect(YtmHelperRunner).not_to receive(:call)

      expect do
        described_class.from_bundle(auth_type: "password", auth_json: auth_json)
      end.to raise_error(described_class::InvalidBundle, /auth_type/)
    end

    it "rejects invalid auth_json before invoking the helper" do
      expect(YtmHelperRunner).not_to receive(:call)

      expect do
        described_class.from_bundle(auth_type: "browser", auth_json: "not-json")
      end.to raise_error(described_class::InvalidBundle, /auth_json/)
    end

    it "requires OAuth client credentials for OAuth bundles" do
      expect(YtmHelperRunner).not_to receive(:call)

      expect do
        described_class.from_bundle(auth_type: "oauth", auth_json: auth_json)
      end.to raise_error(described_class::InvalidBundle, /oauth_client/)
    end
  end
end

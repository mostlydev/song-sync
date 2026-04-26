require "rails_helper"

RSpec.describe SpotifyAuthorization do
  it "builds an authorize_url with PKCE challenge, scopes, and redirect_uri" do
    auth = described_class.new(client_id: "cid", redirect_uri: "http://localhost:3000/cb")
    url = auth.authorize_url
    expect(url).to include("response_type=code")
    expect(url).to include("code_challenge_method=S256")
    expect(url).to include("client_id=cid")
    expect(url).to include("user-library-read")
    expect(auth.verifier).to be_a(String)
  end

  it "#exchange_code exchanges an auth code for tokens" do
    stub_request(:post, "https://accounts.spotify.com/api/token")
      .to_return(status: 200, body: { access_token: "a", refresh_token: "r", expires_in: 3600, scope: "user-library-read" }.to_json,
                 headers: { "Content-Type" => "application/json" })

    auth = described_class.new(client_id: "cid", redirect_uri: "http://localhost:3000/cb")
    auth.authorize_url # prime verifier
    result = auth.exchange_code(code: "code123")
    expect(result[:access_token]).to eq("a")
    expect(result[:refresh_token]).to eq("r")
    expect(result[:expires_at]).to be > Time.now.to_i
  end

  it "#refresh_access_token refreshes an expired access token" do
    stub_request(:post, "https://accounts.spotify.com/api/token")
      .to_return(status: 200, body: { access_token: "new-a", expires_in: 3600, scope: "user-library-read" }.to_json,
                 headers: { "Content-Type" => "application/json" })

    auth = described_class.new(client_id: "cid")
    result = auth.refresh_access_token(refresh_token: "old-r")
    expect(result[:access_token]).to eq("new-a")
    expect(result[:refresh_token]).to eq("old-r")
    expect(result[:expires_at]).to be > Time.now.to_i
  end

  it "raises on token endpoint errors" do
    stub_request(:post, "https://accounts.spotify.com/api/token")
      .to_return(status: 400, body: { error: "invalid_grant" }.to_json,
                 headers: { "Content-Type" => "application/json" })

    auth = described_class.new(client_id: "cid", redirect_uri: "http://localhost:3000/cb")
    auth.authorize_url
    expect { auth.exchange_code(code: "bad") }.to raise_error(SpotifyAuthorization::TokenError)
  end
end

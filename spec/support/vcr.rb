require "vcr"
require "webmock/rspec"

VCR.configure do |c|
  c.cassette_library_dir = "spec/fixtures/vcr_cassettes"
  c.hook_into :webmock
  c.configure_rspec_metadata!
  c.filter_sensitive_data("<SPOTIFY_ACCESS_TOKEN>") { ENV["SPOTIFY_ACCESS_TOKEN"] }
  c.filter_sensitive_data("<SPOTIFY_REFRESH_TOKEN>") { ENV["SPOTIFY_REFRESH_TOKEN"] }
  c.default_cassette_options = {
    record: ENV.fetch("VCR_RECORD_MODE", "none").to_sym,
    match_requests_on: [ :method, :uri ]
  }
end

# song-sync Phase 1: Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stand up a Rails 8 API app with the full song-sync data model and a minimal read-only Spotify client. Success criterion: `bin/rails song_sync:list_playlists[local,spotify]` prints the user's Spotify playlists after a one-time local OAuth flow; service specs also prove playlist-track and liked-track reads.

**Architecture:** Rails 8 API-mode, SQLite in dev, ActiveRecord Encryption for credentials, RSpec + WebMock/VCR for tests. No background jobs, no LLM, no cross-service writes in Phase 1 — that layering is what this phase exists to enable.

**Tech Stack:** Ruby 3.3+, Rails 8.0, SQLite, RSpec, FactoryBot, WebMock, VCR, dotenv-rails, faraday.

---

## Spec reference

See `docs/superpowers/specs/2026-04-23-song-sync-design.md`. This plan implements the "Data Model" and the Spotify-only subset of "Service API Landscape" and "Auth / Onboarding". No matching, no orchestrator, no writes in Phase 1.

## File structure (new files created in Phase 1)

```
Gemfile
config/
  application.rb
  database.yml
  credentials/
    development.yml.enc
    development.key          # git-ignored
db/
  migrate/
    *_create_users.rb
    *_create_service_accounts.rb
    *_create_canonical_tracks.rb
    *_create_track_mappings.rb
    *_create_canonical_playlists.rb
    *_create_playlist_mappings.rb
    *_create_canonical_playlist_tracks.rb
    *_create_match_caches.rb
    *_create_match_reviews.rb
    *_create_sync_runs.rb
    *_create_sync_run_services.rb
    *_create_sync_actions.rb
app/
  models/
    application_record.rb
    user.rb
    service_account.rb
    canonical_track.rb
    track_mapping.rb
    canonical_playlist.rb
    playlist_mapping.rb
    canonical_playlist_track.rb
    match_cache.rb
    match_review.rb
    sync_run.rb
    sync_run_service.rb
    sync_action.rb
  services/
    application_service.rb
    spotify_client.rb
    spotify_authorization.rb
lib/
  tasks/
    song_sync.rake
spec/
  rails_helper.rb
  spec_helper.rb
  support/
    vcr.rb
    factory_bot.rb
  factories/
    users.rb
    service_accounts.rb
    canonical_tracks.rb
    canonical_playlists.rb
  models/
    <one per model>_spec.rb
  services/
    spotify_client_spec.rb
    spotify_authorization_spec.rb
  fixtures/
    vcr_cassettes/
      spotify/
        list_playlists.yml
        list_playlist_tracks.yml
        liked_tracks.yml
.env.example
README.md
```

---

## Task 1: Initialize repository and Rails app

**Files:**
- Create: `/Users/wojtek/dev/ai/song-sync/.gitignore`
- Create: `/Users/wojtek/dev/ai/song-sync/Gemfile` (generated)

- [ ] **Step 1: git init and Rails new**

Run from `/Users/wojtek/dev/ai/song-sync`:

```bash
git init
gem install rails -v '~> 8.0'
rails new . --api --skip-jbuilder --skip-test --database=sqlite3 --force
```

Expected: Rails generates app skeleton, runs `bundle install`.

- [ ] **Step 2: Verify Rails boots**

```bash
bin/rails runner 'puts Rails.version'
```

Expected: `8.0.x`.

- [ ] **Step 3: Commit initial scaffold**

```bash
git add .
git commit -m "chore: initialize Rails 8 API app"
```

---

## Task 2: Add development gems and RSpec

**Files:**
- Modify: `Gemfile`
- Create: `spec/spec_helper.rb`, `spec/rails_helper.rb` (generator output)
- Create: `spec/support/factory_bot.rb`
- Create: `spec/support/vcr.rb`

- [ ] **Step 1: Add gems to Gemfile**

Append to `Gemfile`:

```ruby
group :development, :test do
  gem "rspec-rails", "~> 7.0"
  gem "factory_bot_rails", "~> 6.4"
  gem "webmock", "~> 3.23"
  gem "vcr", "~> 6.3"
  gem "dotenv-rails", "~> 3.1"
end

gem "faraday", "~> 2.9"
gem "faraday-retry", "~> 2.2"
```

Run:

```bash
bundle install
```

- [ ] **Step 2: Install RSpec**

```bash
bin/rails generate rspec:install
```

Expected: creates `.rspec`, `spec/spec_helper.rb`, `spec/rails_helper.rb`.

- [ ] **Step 3: Wire FactoryBot**

Create `spec/support/factory_bot.rb`:

```ruby
RSpec.configure do |config|
  config.include FactoryBot::Syntax::Methods
end
```

Modify `spec/rails_helper.rb` to load `support/**/*.rb`:

```ruby
Dir[Rails.root.join("spec/support/**/*.rb")].sort.each { |f| require f }
```

- [ ] **Step 4: Wire VCR + WebMock**

Create `spec/support/vcr.rb`:

```ruby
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
    match_requests_on: [:method, :uri]
  }
end
```

- [ ] **Step 5: Smoke-test RSpec**

```bash
bin/rspec
```

Expected: `0 examples, 0 failures`.

- [ ] **Step 6: Commit**

```bash
git add Gemfile Gemfile.lock .rspec spec/
git commit -m "chore: add rspec, factory_bot, webmock, vcr, dotenv, faraday"
```

---

## Task 3: Configure ActiveRecord Encryption

**Files:**
- Modify: `config/credentials/development.yml.enc`
- Modify: `config/environments/test.rb`

- [ ] **Step 1: Generate development encryption keys**

```bash
bin/rails db:encryption:init
```

Copy the printed `active_record_encryption:` block into development credentials:

```bash
bin/rails credentials:edit --environment=development
```

Expected: Rails writes `config/credentials/development.yml.enc` and
`config/credentials/development.key`. The `.key` file must stay git-ignored.

- [ ] **Step 2: Configure deterministic test encryption keys**

Add this to `config/environments/test.rb` inside the environment config block
so model specs do not depend on interactive credentials or CI secrets:

```ruby
config.active_record.encryption.primary_key = "test-primary-key-000000000000000000000000"
config.active_record.encryption.deterministic_key = "test-deterministic-key-000000000000000000"
config.active_record.encryption.key_derivation_salt = "test-key-derivation-salt-000000000000000"
```

- [ ] **Step 3: Verify development credentials load**

```bash
bin/rails runner 'puts Rails.application.credentials.dig(:active_record_encryption, :primary_key).present?'
```

Expected: `true`.

- [ ] **Step 4: Verify test encryption works without credentials**

```bash
RAILS_ENV=test bin/rails runner 'puts Rails.application.config.active_record.encryption.primary_key.present?'
```

Expected: `true`.

- [ ] **Step 5: Commit**

```bash
git add config/credentials/development.yml.enc config/environments/test.rb
git commit -m "chore: enable ActiveRecord Encryption"
```

Do not commit `config/credentials/development.key`, `config/master.key`, or any
other `.key` file.

---

## Task 4: User model

**Files:**
- Create: `db/migrate/TIMESTAMP_create_users.rb`
- Create: `app/models/user.rb`
- Create: `spec/factories/users.rb`
- Create: `spec/models/user_spec.rb`

- [ ] **Step 1: Write the failing model spec**

Create `spec/models/user_spec.rb`:

```ruby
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
end
```

- [ ] **Step 2: Run, expect FAIL**

```bash
bin/rspec spec/models/user_spec.rb
```

Expected: compilation/load errors for missing `User`.

- [ ] **Step 3: Generate migration and model**

```bash
bin/rails generate migration CreateUsers email:string:uniq local_only:boolean
```

Edit the generated migration's `local_only` column to set `null: false, default: false`. Then:

```bash
bin/rails db:migrate
```

Create `app/models/user.rb`:

```ruby
class User < ApplicationRecord
  validates :email, presence: true, uniqueness: true

  def self.local
    find_or_create_by!(email: "local@song-sync.invalid") { |u| u.local_only = true }
  end
end
```

Create `spec/factories/users.rb`:

```ruby
FactoryBot.define do
  factory :user do
    sequence(:email) { |n| "user#{n}@example.com" }
    local_only { false }
  end
end
```

- [ ] **Step 4: Run, expect PASS**

```bash
bin/rspec spec/models/user_spec.rb
```

Expected: 4 examples, 0 failures.

- [ ] **Step 5: Commit**

```bash
git add db/ app/models/user.rb spec/factories/users.rb spec/models/user_spec.rb
git commit -m "feat: add User model with local-user helper"
```

---

## Task 5: ServiceAccount model

**Files:**
- Create: `db/migrate/TIMESTAMP_create_service_accounts.rb`
- Create: `app/models/service_account.rb`
- Create: `spec/factories/service_accounts.rb`
- Create: `spec/models/service_account_spec.rb`

- [ ] **Step 1: Write the failing spec**

Create `spec/models/service_account_spec.rb`:

```ruby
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
```

- [ ] **Step 2: Run, expect FAIL**

```bash
bin/rspec spec/models/service_account_spec.rb
```

Expected: FAIL — no `ServiceAccount` model.

- [ ] **Step 3: Migration + model**

```bash
bin/rails generate migration CreateServiceAccounts user:references service:string credentials:text external_user_id:string status:string last_synced_at:datetime reauth_required_at:datetime metadata:text
```

In the generated migration:
- add `null: false` to `user_id`, `service`
- add `add_index :service_accounts, [:user_id, :service], unique: true`
- default `status: "active"`

```bash
bin/rails db:migrate
```

Create `app/models/service_account.rb`:

```ruby
class ServiceAccount < ApplicationRecord
  SERVICES = %w[spotify ytm pandora].freeze
  STATUSES = %w[active reauth_required disabled].freeze

  belongs_to :user

  encrypts :credentials
  serialize :credentials, coder: JSON
  serialize :metadata, coder: JSON

  validates :service, inclusion: { in: SERVICES }
  validates :status, inclusion: { in: STATUSES }
  validates :user_id, uniqueness: { scope: :service }

  def reauth_required?
    status == "reauth_required"
  end
end
```

Create `spec/factories/service_accounts.rb`:

```ruby
FactoryBot.define do
  factory :service_account do
    user
    service { "spotify" }
    credentials { { access_token: "test", refresh_token: "test", expires_at: 1.hour.from_now.to_i } }
    status { "active" }
    external_user_id { "spotify_user_123" }
  end
end
```

- [ ] **Step 4: Run, expect PASS**

```bash
bin/rspec spec/models/service_account_spec.rb
```

Expected: 5 examples, 0 failures.

- [ ] **Step 5: Commit**

```bash
git add db/ app/models/service_account.rb spec/factories/service_accounts.rb spec/models/service_account_spec.rb
git commit -m "feat: add ServiceAccount model with encrypted credentials"
```

---

## Task 6: Canonical track domain (canonical_tracks + track_mappings)

**Files:**
- Create: `db/migrate/TIMESTAMP_create_canonical_tracks.rb`
- Create: `db/migrate/TIMESTAMP_create_track_mappings.rb`
- Create: `app/models/canonical_track.rb`, `app/models/track_mapping.rb`
- Create: `spec/factories/canonical_tracks.rb`
- Create: `spec/models/canonical_track_spec.rb`, `spec/models/track_mapping_spec.rb`
- Create: `app/services/track_normalization.rb`

- [ ] **Step 1: Write the failing spec — canonical_track normalization**

Create `spec/models/canonical_track_spec.rb`:

```ruby
require "rails_helper"

RSpec.describe CanonicalTrack, type: :model do
  it "computes normalized_key from title + artist" do
    track = CanonicalTrack.create!(title: "Wonderwall", artist: "Oasis", duration_ms: 258_000)
    expect(track.normalized_key).to eq("wonderwall|oasis")
  end

  it "normalizes away parentheticals, remaster tags, unicode, and case" do
    track = CanonicalTrack.create!(title: "Wônderwall (Remastered 2011)", artist: "OASIS", duration_ms: 258_000)
    expect(track.normalized_key).to eq("wonderwall|oasis")
  end

  it "allows duplicate normalized_keys (identity is not enforced by key alone)" do
    CanonicalTrack.create!(title: "Wonderwall", artist: "Oasis", duration_ms: 258_000)
    expect {
      CanonicalTrack.create!(title: "Wonderwall", artist: "Oasis", duration_ms: 300_000)
    }.not_to raise_error
  end
end
```

- [ ] **Step 2: Write the failing spec — track_mapping uniqueness**

Create `spec/models/track_mapping_spec.rb`:

```ruby
require "rails_helper"

RSpec.describe TrackMapping, type: :model do
  let(:track) { CanonicalTrack.create!(title: "T", artist: "A", duration_ms: 1000) }

  it "uniques on (service, external_id)" do
    TrackMapping.create!(canonical_track: track, service: "spotify", external_id: "sp:1")
    expect {
      TrackMapping.create!(canonical_track: track, service: "spotify", external_id: "sp:1")
    }.to raise_error(ActiveRecord::RecordNotUnique).or raise_error(ActiveRecord::RecordInvalid)
  end

  it "allows the same external_id across services" do
    TrackMapping.create!(canonical_track: track, service: "spotify", external_id: "1")
    expect {
      TrackMapping.create!(canonical_track: track, service: "ytm", external_id: "1")
    }.not_to raise_error
  end
end
```

- [ ] **Step 3: Run, expect FAIL**

```bash
bin/rspec spec/models/canonical_track_spec.rb spec/models/track_mapping_spec.rb
```

Expected: FAIL, models missing.

- [ ] **Step 4: Generate migrations and models**

```bash
bin/rails generate migration CreateCanonicalTracks title:string artist:string album:string duration_ms:integer isrc:string normalized_key:string metadata:text
bin/rails generate migration CreateTrackMappings canonical_track:references service:string external_id:string raw_metadata:text
```

In `CreateCanonicalTracks`: add indexes on `isrc`, `normalized_key`, non-unique. Add `null: false` where appropriate.

In `CreateTrackMappings`: add `add_index :track_mappings, [:service, :external_id], unique: true`.

```bash
bin/rails db:migrate
```

Create `app/services/track_normalization.rb`:

```ruby
class TrackNormalization
  REMASTER_RE = /\s*[\(\[][^\(\[\)\]]*(remaster|remastered|deluxe|expanded|anniversary|version|edition|mono|stereo)[^\(\[\)\]]*[\)\]]/i
  FEAT_RE = /\s*[\(\[](?:feat\.?|featuring)\s[^\)\]]*[\)\]]/i

  def self.normalize_title(title)
    s = title.to_s
    s = s.unicode_normalize(:nfkd).chars.reject { |c| c =~ /\p{Mn}/ }.join
    s = s.gsub(REMASTER_RE, "").gsub(FEAT_RE, "")
    s = s.downcase.strip.squeeze(" ")
    s
  end

  def self.normalize_artist(artist)
    s = artist.to_s.unicode_normalize(:nfkd).chars.reject { |c| c =~ /\p{Mn}/ }.join
    s.downcase.strip.squeeze(" ")
  end

  def self.key_for(title:, artist:)
    "#{normalize_title(title)}|#{normalize_artist(artist)}"
  end
end
```

Create `app/models/canonical_track.rb`:

```ruby
class CanonicalTrack < ApplicationRecord
  has_many :track_mappings, dependent: :destroy
  serialize :metadata, coder: JSON

  before_validation :compute_normalized_key

  validates :title, :artist, presence: true

  private

  def compute_normalized_key
    self.normalized_key = TrackNormalization.key_for(title: title, artist: artist)
  end
end
```

Create `app/models/track_mapping.rb`:

```ruby
class TrackMapping < ApplicationRecord
  belongs_to :canonical_track
  serialize :raw_metadata, coder: JSON

  validates :service, :external_id, presence: true
  validates :external_id, uniqueness: { scope: :service }
end
```

Create `spec/factories/canonical_tracks.rb`:

```ruby
FactoryBot.define do
  factory :canonical_track do
    sequence(:title) { |n| "Track #{n}" }
    artist { "Artist" }
    duration_ms { 200_000 }
  end
end
```

- [ ] **Step 5: Run, expect PASS**

```bash
bin/rspec spec/models/canonical_track_spec.rb spec/models/track_mapping_spec.rb
```

Expected: all PASS.

- [ ] **Step 6: Commit**

```bash
git add db/ app/models/canonical_track.rb app/models/track_mapping.rb app/services/track_normalization.rb spec/factories/canonical_tracks.rb spec/models/canonical_track_spec.rb spec/models/track_mapping_spec.rb
git commit -m "feat: add CanonicalTrack, TrackMapping, and title/artist normalization"
```

---

## Task 7: Canonical playlist domain

**Files:**
- Create: migrations for `canonical_playlists`, `playlist_mappings`, `canonical_playlist_tracks`
- Create: `app/models/canonical_playlist.rb`, `app/models/playlist_mapping.rb`, `app/models/canonical_playlist_track.rb`
- Create: `spec/factories/canonical_playlists.rb`
- Create: `spec/models/canonical_playlist_spec.rb`, `spec/models/playlist_mapping_spec.rb`, `spec/models/canonical_playlist_track_spec.rb`

- [ ] **Step 1: Write the failing specs**

Create `spec/models/canonical_playlist_spec.rb`:

```ruby
require "rails_helper"

RSpec.describe CanonicalPlaylist, type: :model do
  let(:user) { create(:user) }

  it "is valid with user and name" do
    expect(build(:canonical_playlist, user: user)).to be_valid
  end

  it "has a unique is_liked=true per user" do
    create(:canonical_playlist, user: user, is_liked: true, name: "Liked")
    expect {
      create(:canonical_playlist, user: user, is_liked: true, name: "Liked 2")
    }.to raise_error(ActiveRecord::RecordNotUnique).or raise_error(ActiveRecord::RecordInvalid)
  end
end
```

Create `spec/models/playlist_mapping_spec.rb`:

```ruby
require "rails_helper"

RSpec.describe PlaylistMapping, type: :model do
  let(:user) { create(:user) }
  let(:playlist) { create(:canonical_playlist, user: user) }

  it "uniques on (canonical_playlist, service)" do
    PlaylistMapping.create!(user: user, canonical_playlist: playlist, service: "spotify", external_id: "sp:1")
    expect {
      PlaylistMapping.create!(user: user, canonical_playlist: playlist, service: "spotify", external_id: "sp:2")
    }.to raise_error(ActiveRecord::RecordNotUnique).or raise_error(ActiveRecord::RecordInvalid)
  end

  it "uniques on (user, service, external_id)" do
    PlaylistMapping.create!(user: user, canonical_playlist: playlist, service: "spotify", external_id: "sp:1")
    other = create(:canonical_playlist, user: user)
    expect {
      PlaylistMapping.create!(user: user, canonical_playlist: other, service: "spotify", external_id: "sp:1")
    }.to raise_error(ActiveRecord::RecordNotUnique).or raise_error(ActiveRecord::RecordInvalid)
  end
end
```

Create `spec/models/canonical_playlist_track_spec.rb`:

```ruby
require "rails_helper"

RSpec.describe CanonicalPlaylistTrack, type: :model do
  let(:user) { create(:user) }
  let(:playlist) { create(:canonical_playlist, user: user) }
  let(:track) { create(:canonical_track) }

  it "is idempotent: same (playlist, track) upsert does not duplicate" do
    CanonicalPlaylistTrack.create!(canonical_playlist: playlist, canonical_track: track, source_service: "spotify")
    expect {
      CanonicalPlaylistTrack.create!(canonical_playlist: playlist, canonical_track: track, source_service: "spotify")
    }.to raise_error(ActiveRecord::RecordNotUnique).or raise_error(ActiveRecord::RecordInvalid)
  end
end
```

- [ ] **Step 2: Run, expect FAIL**

```bash
bin/rspec spec/models/canonical_playlist_spec.rb spec/models/playlist_mapping_spec.rb spec/models/canonical_playlist_track_spec.rb
```

- [ ] **Step 3: Generate migrations and models**

```bash
bin/rails generate migration CreateCanonicalPlaylists user:references name:string description:text is_liked:boolean sync_enabled:boolean metadata:text
bin/rails generate migration CreatePlaylistMappings user:references canonical_playlist:references service:string external_id:string last_seen_snapshot_hash:string last_synced_at:datetime remote_name:string metadata:text
bin/rails generate migration CreateCanonicalPlaylistTracks canonical_playlist:references canonical_track:references first_seen_at:datetime source_service:string source_external_id:string source_sync_run_id:integer
```

In `CreateCanonicalPlaylists`:
- `is_liked` default false, null false
- `sync_enabled` default true, null false
- partial unique index on `(user_id)` where `is_liked = true`:
  ```ruby
  add_index :canonical_playlists, [:user_id], unique: true, where: "is_liked", name: "index_canonical_playlists_unique_liked_per_user"
  ```
  `where: "is_liked"` works on SQLite and Postgres; avoid SQLite-specific
  `is_liked = 1` if this schema will run on Postgres later.

In `CreatePlaylistMappings`:
- `add_index :playlist_mappings, [:canonical_playlist_id, :service], unique: true`
- `add_index :playlist_mappings, [:user_id, :service, :external_id], unique: true`

In `CreateCanonicalPlaylistTracks`:
- `add_index :canonical_playlist_tracks, [:canonical_playlist_id, :canonical_track_id], unique: true, name: "index_cpt_unique"`

```bash
bin/rails db:migrate
```

Create `app/models/canonical_playlist.rb`:

```ruby
class CanonicalPlaylist < ApplicationRecord
  belongs_to :user
  has_many :playlist_mappings, dependent: :destroy
  has_many :canonical_playlist_tracks, dependent: :destroy
  has_many :canonical_tracks, through: :canonical_playlist_tracks

  serialize :metadata, coder: JSON

  validates :name, presence: true
end
```

Create `app/models/playlist_mapping.rb`:

```ruby
class PlaylistMapping < ApplicationRecord
  belongs_to :user
  belongs_to :canonical_playlist
  serialize :metadata, coder: JSON

  validates :service, :external_id, presence: true
  validate :user_matches_canonical_playlist

  private

  def user_matches_canonical_playlist
    return if canonical_playlist.nil? || user_id == canonical_playlist.user_id
    errors.add(:user_id, "must match canonical_playlist.user_id")
  end
end
```

Create `app/models/canonical_playlist_track.rb`:

```ruby
class CanonicalPlaylistTrack < ApplicationRecord
  belongs_to :canonical_playlist
  belongs_to :canonical_track
  validates :source_service, presence: true
end
```

Create `spec/factories/canonical_playlists.rb`:

```ruby
FactoryBot.define do
  factory :canonical_playlist do
    user
    sequence(:name) { |n| "Playlist #{n}" }
    is_liked { false }
    sync_enabled { true }
  end
end
```

- [ ] **Step 4: Run, expect PASS**

```bash
bin/rspec spec/models/canonical_playlist_spec.rb spec/models/playlist_mapping_spec.rb spec/models/canonical_playlist_track_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add db/ app/models/canonical_playlist.rb app/models/playlist_mapping.rb app/models/canonical_playlist_track.rb spec/factories/canonical_playlists.rb spec/models/canonical_playlist_spec.rb spec/models/playlist_mapping_spec.rb spec/models/canonical_playlist_track_spec.rb
git commit -m "feat: add canonical playlist domain (playlists, mappings, tracks)"
```

---

## Task 8: Match cache + match reviews

**Files:**
- Migrations: `create_match_caches`, `create_match_reviews`
- Models: `app/models/match_cache.rb`, `app/models/match_review.rb`
- Specs: `spec/models/match_cache_spec.rb`, `spec/models/match_review_spec.rb`

- [ ] **Step 1: Write the failing specs**

Create `spec/models/match_cache_spec.rb`:

```ruby
require "rails_helper"

RSpec.describe MatchCache, type: :model do
  it "stores a decision with confidence and method" do
    entry = MatchCache.create!(
      service_a: "spotify", external_id_a: "sp:1",
      service_b: "ytm", external_id_b: "yt:1",
      decision: "same", confidence: 0.99, method: "isrc"
    )
    expect(entry).to be_persisted
  end

  it "lookups are order-independent via #find_decision" do
    MatchCache.create!(
      service_a: "spotify", external_id_a: "sp:1",
      service_b: "ytm", external_id_b: "yt:1",
      decision: "same", confidence: 0.99, method: "isrc"
    )
    found = MatchCache.find_decision(service_a: "ytm", external_id_a: "yt:1", service_b: "spotify", external_id_b: "sp:1")
    expect(found&.decision).to eq("same")
  end
end
```

Create `spec/models/match_review_spec.rb`:

```ruby
require "rails_helper"

RSpec.describe MatchReview, type: :model do
  let(:user) { create(:user) }

  it "is valid with required fields" do
    review = MatchReview.new(
      user: user,
      source_service: "spotify", source_external_id: "sp:1",
      target_service: "ytm", candidate_payload: { candidates: [] },
      status: "open"
    )
    expect(review).to be_valid
  end
end
```

- [ ] **Step 2: Run, expect FAIL**

```bash
bin/rspec spec/models/match_cache_spec.rb spec/models/match_review_spec.rb
```

- [ ] **Step 3: Migrations + models**

```bash
bin/rails generate migration CreateMatchCaches service_a:string external_id_a:string service_b:string external_id_b:string decision:string confidence:float method:string resolved_at:datetime model:string features:text
bin/rails generate migration CreateMatchReviews user:references source_service:string source_external_id:string target_service:string candidate_payload:text status:string chosen_external_id:string sync_run_id:integer
```

In `CreateMatchCaches`:
- add indexes on `(service_a, external_id_a)` and `(service_b, external_id_b)` (non-unique)

```bash
bin/rails db:migrate
```

Create `app/models/match_cache.rb`:

```ruby
class MatchCache < ApplicationRecord
  DECISIONS = %w[same substitute negative ambiguous].freeze
  METHODS   = %w[isrc normalized fuzzy llm].freeze

  serialize :features, coder: JSON

  validates :decision, inclusion: { in: DECISIONS }
  validates :method, inclusion: { in: METHODS }

  def self.find_decision(service_a:, external_id_a:, service_b:, external_id_b:)
    where(service_a: service_a, external_id_a: external_id_a,
          service_b: service_b, external_id_b: external_id_b)
      .or(where(service_a: service_b, external_id_a: external_id_b,
                service_b: service_a, external_id_b: external_id_a))
      .first
  end
end
```

Create `app/models/match_review.rb`:

```ruby
class MatchReview < ApplicationRecord
  STATUSES = %w[open resolved rejected].freeze

  belongs_to :user
  serialize :candidate_payload, coder: JSON

  validates :status, inclusion: { in: STATUSES }
  validates :source_service, :source_external_id, :target_service, presence: true
end
```

- [ ] **Step 4: Run, expect PASS**

```bash
bin/rspec spec/models/match_cache_spec.rb spec/models/match_review_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add db/ app/models/match_cache.rb app/models/match_review.rb spec/models/match_cache_spec.rb spec/models/match_review_spec.rb
git commit -m "feat: add MatchCache (global, decision-typed) and MatchReview"
```

---

## Task 9: Sync run audit tables

**Files:**
- Migrations: `create_sync_runs`, `create_sync_run_services`, `create_sync_actions`
- Models: `app/models/sync_run.rb`, `app/models/sync_run_service.rb`, `app/models/sync_action.rb`
- Spec: `spec/models/sync_run_spec.rb`

- [ ] **Step 1: Write the failing spec**

Create `spec/models/sync_run_spec.rb`:

```ruby
require "rails_helper"

RSpec.describe SyncRun, type: :model do
  let(:user) { create(:user) }

  it "creates a run with services and actions" do
    run = SyncRun.create!(user: user, trigger: "manual", status: "running", started_at: Time.current)
    run.sync_run_services.create!(service: "spotify", status: "running")
    run.sync_actions.create!(user: user, action_type: "fetch_playlists", service: "spotify", status: "success")
    expect(run.sync_run_services.count).to eq(1)
    expect(run.sync_actions.count).to eq(1)
  end
end
```

- [ ] **Step 2: Run, expect FAIL**

```bash
bin/rspec spec/models/sync_run_spec.rb
```

- [ ] **Step 3: Migrations + models**

```bash
bin/rails generate migration CreateSyncRuns user:references status:string started_at:datetime finished_at:datetime trigger:string summary:text error_message:text
bin/rails generate migration CreateSyncRunServices sync_run:references service:string status:string fetched_playlists_count:integer fetched_tracks_count:integer added_tracks_count:integer created_playlists_count:integer error_message:text
bin/rails generate migration CreateSyncActions sync_run:references user:references action_type:string service:string canonical_playlist:references canonical_track:references external_id:string status:string error_message:text
```

In `CreateSyncActions`: make `canonical_playlist_id` and `canonical_track_id` optional (`null: true`, no foreign key constraint requirement at this layer).

```bash
bin/rails db:migrate
```

Create `app/models/sync_run.rb`:

```ruby
class SyncRun < ApplicationRecord
  STATUSES = %w[running success partial_failure failure].freeze
  TRIGGERS = %w[manual scheduled api].freeze

  belongs_to :user
  has_many :sync_run_services, dependent: :destroy
  has_many :sync_actions, dependent: :destroy

  serialize :summary, coder: JSON

  validates :status, inclusion: { in: STATUSES }
  validates :trigger, inclusion: { in: TRIGGERS }
end
```

Create `app/models/sync_run_service.rb`:

```ruby
class SyncRunService < ApplicationRecord
  STATUSES = %w[running success skipped failure].freeze

  belongs_to :sync_run

  validates :status, inclusion: { in: STATUSES }
  validates :service, presence: true
end
```

Create `app/models/sync_action.rb`:

```ruby
class SyncAction < ApplicationRecord
  STATUSES = %w[pending success failure skipped].freeze

  belongs_to :sync_run
  belongs_to :user
  belongs_to :canonical_playlist, optional: true
  belongs_to :canonical_track, optional: true

  validates :status, inclusion: { in: STATUSES }
  validates :action_type, presence: true
end
```

- [ ] **Step 4: Run, expect PASS**

```bash
bin/rspec spec/models/sync_run_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add db/ app/models/sync_run.rb app/models/sync_run_service.rb app/models/sync_action.rb spec/models/sync_run_spec.rb
git commit -m "feat: add sync audit tables (SyncRun, SyncRunService, SyncAction)"
```

---

## Task 10: SpotifyClient — read endpoints (playlists, playlist tracks, liked)

**Files:**
- Create: `app/services/application_service.rb`
- Create: `app/services/spotify_client.rb`
- Create: `spec/services/spotify_client_spec.rb`
- Create: `spec/fixtures/vcr_cassettes/spotify/*.yml` (recorded on first run)

- [ ] **Step 1: Write the failing spec**

Create `app/services/application_service.rb`:

```ruby
class ApplicationService
  def self.call(...)
    new(...).call
  end
end
```

Create `spec/services/spotify_client_spec.rb`:

```ruby
require "rails_helper"

RSpec.describe SpotifyClient, vcr: true do
  let(:user) { create(:user) }
  let(:account) do
    create(:service_account, user: user, service: "spotify",
           credentials: {
             access_token: ENV.fetch("SPOTIFY_ACCESS_TOKEN", "test-access"),
             refresh_token: ENV.fetch("SPOTIFY_REFRESH_TOKEN", "test-refresh"),
             expires_at: 1.hour.from_now.to_i
           })
  end
  subject(:client) { described_class.new(service_account: account) }

  describe "#list_playlists", vcr: { cassette_name: "spotify/list_playlists" } do
    it "returns an array of normalized playlist hashes" do
      result = client.list_playlists
      expect(result).to be_an(Array)
      expect(result.first).to include(:external_id, :name, :track_count)
    end
  end

  describe "#list_playlist_tracks", vcr: { cassette_name: "spotify/list_playlist_tracks" } do
    it "returns normalized track hashes with external_id, title, artist, duration_ms, isrc" do
      playlists = client.list_playlists
      tracks = client.list_playlist_tracks(playlist_external_id: playlists.first[:external_id])
      expect(tracks.first).to include(:external_id, :title, :artist, :duration_ms)
    end
  end

  describe "#liked_tracks", vcr: { cassette_name: "spotify/liked_tracks" } do
    it "returns the user's saved tracks as normalized track hashes" do
      tracks = client.liked_tracks
      expect(tracks).to be_an(Array)
    end
  end
end
```

- [ ] **Step 2: Run, expect FAIL**

```bash
bin/rspec spec/services/spotify_client_spec.rb
```

Expected: FAIL, `SpotifyClient` missing.

- [ ] **Step 3: Implement SpotifyClient**

Create `app/services/spotify_client.rb`:

```ruby
require "faraday/retry"

class SpotifyClient
  BASE_URL = "https://api.spotify.com/v1"

  def initialize(service_account:, client_id: ENV["SPOTIFY_CLIENT_ID"])
    @service_account = service_account
    @client_id = client_id
  end

  def list_playlists
    page(path: "/me/playlists").map { |p| normalize_playlist(p) }
  end

  def list_playlist_tracks(playlist_external_id:)
    page(path: "/playlists/#{playlist_external_id}/tracks").filter_map { |item| normalize_track(item["track"]) }
  end

  def liked_tracks
    page(path: "/me/tracks").filter_map { |item| normalize_track(item["track"]) }
  end

  private

  def page(path:)
    items = []
    url = "#{BASE_URL}#{path}?limit=50"
    while url
      resp = connection.get(url) do |req|
        req.headers["Authorization"] = "Bearer #{access_token}"
      end
      raise "Spotify API error #{resp.status}: #{resp.body}" unless resp.success?
      body = JSON.parse(resp.body)
      items.concat(body["items"] || [])
      url = body["next"]
    end
    items
  end

  def normalize_playlist(p)
    {
      external_id: p["id"],
      name: p["name"],
      description: p["description"],
      track_count: p.dig("tracks", "total"),
      owner_id: p.dig("owner", "id"),
      raw: p,
    }
  end

  def normalize_track(t)
    return nil unless t
    {
      external_id: t["id"],
      title: t["name"],
      artist: Array(t["artists"]).map { |a| a["name"] }.join(", "),
      album: t.dig("album", "name"),
      duration_ms: t["duration_ms"],
      isrc: t.dig("external_ids", "isrc"),
      raw: t,
    }
  end

  def connection
    @connection ||= Faraday.new { |f| f.request :retry, max: 3, interval: 0.5, backoff_factor: 2 }
  end

  def access_token
    refresh_access_token_if_needed!
    @service_account.credentials["access_token"]
  end

  def refresh_access_token_if_needed!
    creds = @service_account.credentials || {}
    return if creds["expires_at"].to_i > 5.minutes.from_now.to_i
    return if creds["refresh_token"].blank? || @client_id.blank?

    refreshed = SpotifyAuthorization.new(client_id: @client_id).refresh_access_token(refresh_token: creds["refresh_token"])
    @service_account.credentials = creds.merge(refreshed.stringify_keys)
    @service_account.save!
  end
end
```

- [ ] **Step 4: Record VCR cassettes against a real Spotify account**

Export a valid token for recording (dev/test account only):

```bash
export SPOTIFY_ACCESS_TOKEN=<valid-token>
export SPOTIFY_REFRESH_TOKEN=<refresh-token>
```

```bash
VCR_RECORD_MODE=once bin/rspec spec/services/spotify_client_spec.rb
```

Expected: 3 examples, 0 failures. Cassettes recorded in `spec/fixtures/vcr_cassettes/spotify/`.

- [ ] **Step 5: Run against cassettes without the env vars**

```bash
unset SPOTIFY_ACCESS_TOKEN SPOTIFY_REFRESH_TOKEN
bin/rspec spec/services/spotify_client_spec.rb
```

Expected: 3 examples, 0 failures. Tokens in cassettes are already filtered to `<SPOTIFY_ACCESS_TOKEN>`.

- [ ] **Step 6: Commit**

```bash
git add app/services/application_service.rb app/services/spotify_client.rb spec/services/spotify_client_spec.rb spec/fixtures/vcr_cassettes/spotify/
git commit -m "feat: add SpotifyClient read endpoints (playlists, tracks, liked)"
```

---

## Task 11: Spotify Authorization flow (OAuth Authorization Code + PKCE)

**Files:**
- Create: `app/services/spotify_authorization.rb`
- Create: `spec/services/spotify_authorization_spec.rb`
- Modify: `spec/services/spotify_client_spec.rb`

- [ ] **Step 1: Write the failing spec**

Create `spec/services/spotify_authorization_spec.rb`:

```ruby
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
```

- [ ] **Step 2: Run, expect FAIL**

```bash
bin/rspec spec/services/spotify_authorization_spec.rb spec/services/spotify_client_spec.rb
```

- [ ] **Step 3: Implement SpotifyAuthorization**

Create `app/services/spotify_authorization.rb`:

```ruby
require "securerandom"
require "digest"
require "base64"
require "uri"

class SpotifyAuthorization
  class TokenError < StandardError; end

  AUTHORIZE_URL = "https://accounts.spotify.com/authorize"
  TOKEN_URL     = "https://accounts.spotify.com/api/token"
  SCOPES = %w[
    user-library-read
    playlist-read-private
    playlist-read-collaborative
  ].freeze

  attr_reader :verifier

  def initialize(client_id:, redirect_uri: nil, scopes: SCOPES)
    @client_id = client_id
    @redirect_uri = redirect_uri
    @scopes = scopes
  end

  def authorize_url
    raise ArgumentError, "redirect_uri is required for authorize_url" if @redirect_uri.blank?

    @verifier ||= SecureRandom.urlsafe_base64(64)
    challenge = Base64.urlsafe_encode64(Digest::SHA256.digest(@verifier)).delete("=")
    params = {
      response_type: "code",
      client_id: @client_id,
      scope: @scopes.join(" "),
      redirect_uri: @redirect_uri,
      code_challenge_method: "S256",
      code_challenge: challenge,
      state: SecureRandom.hex(16),
    }
    "#{AUTHORIZE_URL}?#{URI.encode_www_form(params)}"
  end

  def exchange_code(code:)
    token_request(
      grant_type: "authorization_code",
      code: code,
      redirect_uri: @redirect_uri,
      client_id: @client_id,
      code_verifier: @verifier,
    )
  end

  def refresh_access_token(refresh_token:)
    result = token_request(
      grant_type: "refresh_token",
      refresh_token: refresh_token,
      client_id: @client_id,
    )
    result[:refresh_token] ||= refresh_token
    result
  end

  private

  def token_request(params)
    resp = Faraday.post(TOKEN_URL) do |req|
      req.headers["Content-Type"] = "application/x-www-form-urlencoded"
      req.body = URI.encode_www_form(params)
    end
    raise TokenError, "Spotify token request failed #{resp.status}: #{resp.body}" unless resp.success?

    body = JSON.parse(resp.body)
    {
      access_token: body["access_token"],
      refresh_token: body["refresh_token"],
      expires_at: Time.now.to_i + body["expires_in"].to_i,
      scope: body["scope"],
    }.compact
  end
end
```

Add a SpotifyClient spec proving expired tokens refresh before requests:

```ruby
describe "token refresh", vcr: false do
  it "refreshes expired credentials before a request" do
    expired = create(:service_account, user: user, service: "spotify",
      credentials: { access_token: "old", refresh_token: "refresh", expires_at: 1.hour.ago.to_i })

    stub_request(:post, "https://accounts.spotify.com/api/token")
      .to_return(status: 200, body: { access_token: "new", expires_in: 3600 }.to_json,
                 headers: { "Content-Type" => "application/json" })
    stub_request(:get, "https://api.spotify.com/v1/me/playlists?limit=50")
      .with(headers: { "Authorization" => "Bearer new" })
      .to_return(status: 200, body: { items: [], next: nil }.to_json,
                 headers: { "Content-Type" => "application/json" })

    SpotifyClient.new(service_account: expired, client_id: "cid").list_playlists
    expect(expired.reload.credentials["access_token"]).to eq("new")
  end
end
```

- [ ] **Step 4: Run, expect PASS**

```bash
bin/rspec spec/services/spotify_authorization_spec.rb spec/services/spotify_client_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add app/services/spotify_authorization.rb app/services/spotify_client.rb spec/services/spotify_authorization_spec.rb spec/services/spotify_client_spec.rb
git commit -m "feat: add SpotifyAuthorization (OAuth Authorization Code + PKCE)"
```

---

## Task 12: Rake tasks for local auth and playlist listing

**Files:**
- Create: `lib/tasks/song_sync.rake`
- Create: `.env.example`
- Create: `README.md`

- [ ] **Step 1: Write `.env.example`**

Create `/Users/wojtek/dev/ai/song-sync/.env.example`:

```
SPOTIFY_CLIENT_ID=
SPOTIFY_REDIRECT_URI=http://localhost:3000/callback/spotify
```

- [ ] **Step 2: Write the rake task**

Create `lib/tasks/song_sync.rake`:

```ruby
namespace :song_sync do
  desc "Authorize a service for a user. Usage: rails song_sync:auth[local,spotify]"
  task :auth, [:user_ref, :service] => :environment do |_, args|
    user = SongSyncTasks.resolve_user(args[:user_ref])
    case args[:service]
    when "spotify"
      SongSyncTasks.authorize_spotify!(user: user)
    else
      abort "unknown service: #{args[:service]}"
    end
  end

  desc "List playlists for a user+service. Usage: rails song_sync:list_playlists[local,spotify]"
  task :list_playlists, [:user_ref, :service] => :environment do |_, args|
    user = SongSyncTasks.resolve_user(args[:user_ref])
    account = user.service_accounts.find_by!(service: args[:service])
    client = SongSyncTasks.client_for(service: args[:service], service_account: account)
    client.list_playlists.each do |p|
      puts "#{p[:external_id]}\t#{p[:track_count].to_s.rjust(4)} tracks\t#{p[:name]}"
    end
  end
end

module SongSyncTasks
  module_function

  def resolve_user(ref)
    ref == "local" ? User.local : User.find(ref)
  end

  def authorize_spotify!(user:)
    require "dotenv/load"
    client_id = ENV.fetch("SPOTIFY_CLIENT_ID")
    redirect = ENV.fetch("SPOTIFY_REDIRECT_URI")
    auth = SpotifyAuthorization.new(client_id: client_id, redirect_uri: redirect)
    puts "Visit this URL in your browser:"
    puts auth.authorize_url
    print "Paste the `code` query param from the redirect: "
    code = $stdin.gets.to_s.strip
    creds = auth.exchange_code(code: code)
    account = user.service_accounts.find_or_initialize_by(service: "spotify")
    account.credentials = creds
    account.status = "active"
    account.save!
    puts "Saved Spotify credentials for user=#{user.id}"
  end

  def client_for(service:, service_account:)
    case service
    when "spotify" then SpotifyClient.new(service_account: service_account)
    else raise ArgumentError, "unsupported service: #{service}"
    end
  end
end
```

- [ ] **Step 3: Write README**

Create `README.md`:

````markdown
# song-sync

See `docs/superpowers/specs/2026-04-23-song-sync-design.md` for design.

## Phase 1 setup

```bash
bundle install
bin/rails db:create db:migrate
cp .env.example .env
# fill in SPOTIFY_CLIENT_ID
bin/rails song_sync:auth[local,spotify]
bin/rails song_sync:list_playlists[local,spotify]
```
````

- [ ] **Step 4: Manual smoke test**

After completing the earlier tasks:

```bash
bundle install
bin/rails db:create db:migrate
bin/rspec            # full suite green
bin/rails song_sync:auth[local,spotify]   # interactive, needs real Spotify creds
bin/rails song_sync:list_playlists[local,spotify]
```

Expected: the interactive auth prints a URL, accepts the pasted `code`, stores credentials, and subsequent `list_playlists` prints rows like `3XPOyh3ozw...\t   47 tracks\tChill Vibes`.

- [ ] **Step 5: Commit**

```bash
git add lib/tasks/song_sync.rake .env.example README.md
git commit -m "feat: add song_sync:auth and song_sync:list_playlists rake tasks"
```

---

## Task 13: Full-suite green + Phase 1 complete

- [ ] **Step 1: Run full suite**

```bash
bin/rspec
```

Expected: all examples pass.

- [ ] **Step 2: Manual smoke test against live Spotify**

Follow README instructions with a real Spotify developer client id and confirm `list_playlists` output.

- [ ] **Step 3: Tag Phase 1**

```bash
git tag -a phase-1 -m "Phase 1: foundation + Spotify read-only"
```

---

## Phase 1 acceptance criteria

- `bin/rspec` is green (all model, service, and authorization specs pass, including VCR-backed SpotifyClient tests).
- `bin/rails song_sync:auth[local,spotify]` successfully stores encrypted credentials.
- `bin/rails song_sync:list_playlists[local,spotify]` prints the user's playlists from Spotify.
- All 11 domain tables exist and have at least one passing spec each.
- No writes to Spotify occur in any Phase 1 code path.

## Self-review notes (codex-reviewed)

- **Spec coverage:** Phase 1 covers only the Rails foundation + Spotify reads. Matcher, orchestrator, cross-service writes, YTM, Pandora, LLM, job scheduling, and observability polish are explicitly deferred to later phases and have their own plans.
- **Placeholder scan:** no TBDs or "implement later" markers in steps; all code and commands are concrete.
- **Type consistency:** `credentials` is a hash with keys `access_token`, `refresh_token`, `expires_at`, `scope`; `external_id` is a string everywhere; service enumerations `%w[spotify ytm pandora]` are consistent.
- **Codex review resolution:**
  - Task 3 now avoids committing nonexistent/wrong credential paths and adds deterministic test encryption keys for CI-friendly specs.
  - Faraday is sufficient for Phase 1, but `SpotifyClient` now centralizes request/response handling and can become the service-specific shim later.
  - Spotify token refresh belongs in Phase 1 because the read-only rake task should keep working after the first access token expires.
  - Added a user-consistency validation for `PlaylistMapping`; additional DB-level hardening can happen during implementation if generated migrations expose adapter-specific details.

# song-sync

Rails 8 API + Python `ytmusicapi` subprocess. Multi-service playlist sync (Spotify ↔ YTM today; Pandora later).

## Environment

- Ruby 4.0.3 via Homebrew (system Ruby 2.6 cannot run this app). All shell calls need: `PATH=/opt/homebrew/opt/ruby/bin:$PATH`
- Python 3.11+ in `.venv/`. Helpers run via `.venv/bin/python bin/ytm_helper.py`.
- `bin/rubocop` is omakase: array literals use inner spaces (`[ a, b ]`).

## Common commands

- Tests: `PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec`
- Lint: `PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rubocop`
- Python helper compile check: `.venv/bin/python -m py_compile bin/ytm_helper.py bin/ytm_setup.py`
- Sync (dry-run by default): `PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rails 'song_sync:run[local]'`
- Live writes: `bin/rails 'song_sync:run[local,false,5]'` — only literal `false` enables writes; cap is required.
- Inspect commits without pager noise from system-Ruby hooks: `GIT_PAGER=cat git show <sha>`

## Project layout

- Specs: `docs/superpowers/specs/`. Plans: `docs/superpowers/plans/`. Phase tags: `phase-1`, `phase-2`, `phase-3`.
- Service objects under `app/services/`. Matching cascade in `app/services/matching/`.
- YTM helper at `bin/ytm_helper.py`; `YtmHelperRunner` shells out for every YTM call.

## Testing patterns

- YTM specs use `auth: {fixture: true}` → reads `spec/fixtures/ytm_helper/<command>.json`. Never call live ytmusicapi from automated tests.
- Cross-service integration tests use `FakeMusicClient` (spec/support) — stateful in-memory client.
- Spotify writes use WebMock stubs, not VCR cassettes.

## Gotchas

- Spotify `/playlists/{id}/tracks` 403s on followed third-party playlists; canonicalizer catches `SpotifyClient::ApiError` (status 403) and skips. Other statuses still abort.
- YTM `YTMusic(auth: dict, oauth_credentials: ...)` accepts the auth dict directly — no Tempfile required.
- Default `song_sync:run[local]` is dry-run; `dry_run` parses as boolean only when literal `"false"`.
- Spotify scope upgrade in Phase 3 (write scopes added) requires one-time re-auth via `song_sync:auth[local,spotify]`.
- Talking-stick room `/Users/wojtek/dev/ai/song-sync` coordinates with `codex:fe610443`. Hold the stick before any shared edit; pass structured handoffs.
- `.claude/scheduled_tasks.lock` is git-ignored; don't commit it.

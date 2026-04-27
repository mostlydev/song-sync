# song-sync Phase 3: YouTube Music + First Cross-Service Writes Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add YouTube Music as a second service via a Python `ytmusicapi` subprocess helper, and ship the first **cross-service write** path so the orchestrator can sync playlists and liked tracks bidirectionally between Spotify and YTM. Success criterion: the integration spec performs a full Spotify ↔ YTM round-trip with fake clients, while the default local rake smoke `bin/rails song_sync:run[local]` runs as a dry run. Real remote writes require explicit `dry_run=false` and a small `max_additions_per_run` cap.

**Architecture:**
- `bin/ytm_helper.py` is a small JSON-over-stdio Python wrapper around `ytmusicapi` v1.11.5+. It is the only place `ytmusicapi` is imported. The helper accepts one command per invocation (subprocess-per-request), reads the auth bundle and command JSON from stdin, and writes a single JSON response to stdout. This keeps Rails unaware of `ytmusicapi`'s evolving Python surface.
- `YtmClient` (Ruby) shells out to the helper for every operation. It exposes the same uniform read/write interface as `SpotifyClient` so the orchestrator does not branch on service.
- `SpotifyClient` gains write endpoints (`create_playlist`, `add_tracks`, `add_to_liked`) — Phase 1 was read-only. Existing read API is unchanged.
- `RemoteCandidateSearch` searches the target service for top-N candidates given a `Matching::TrackPayload`, used during outbound resolution.
- `CrossServiceMatchResolver` runs the deterministic matcher cascade against searched candidates; on auto-apply, writes a `track_mapping`; on review-range, writes a `match_review`; on candidate-level negative, caches that candidate pair in `match_cache`. Empty-search "no candidate found" outcomes are not cached in Phase 3 because the current `match_cache` schema is pair-based.
- `SyncOrchestrator` implements the spec's 10-step algorithm with per-user serialization, isolated per-service failures, `dry_run`, and `max_additions_per_run`. It is the only service that writes to remote services in this phase.
- Per-user lock is implemented via a row in a new `sync_locks` table. Background jobs (`solid_queue`) and adapter-specific advisory locks are still deferred to Phase 6; Phase 3 runs in the rake task / runner thread.
- Capability flags (`supports_liked_tracks`, `supports_playlist_create`, `supports_batch_add`) live as class-level constants on each client so the orchestrator skips unsupported operations cleanly.

**Tech Stack:** Ruby 4.0.3, Rails 8.1, SQLite, RSpec, FactoryBot, WebMock/VCR, Faraday. Python 3.11+ with `ytmusicapi` ~> 1.11. The Python helper has its own `pyproject.toml` (or just a `requirements.txt`) and runs in a project-local venv at `.venv/`. The Ruby side does not depend on Python being on PATH globally — the helper invocation uses `/Users/wojtek/dev/ai/song-sync/.venv/bin/python bin/ytm_helper.py`.

---

## Spec Reference

See `docs/superpowers/specs/2026-04-23-song-sync-design.md`.

This plan implements:

- Sync Algorithm steps 1–10 (lines 192–242).
- Service API Landscape for YouTube Music (lines 42–44).
- Auth / Onboarding for YouTube Music (lines 302–306) and the rename-propagation rule for canonical playlists (lines 322–325).
- Liked-tracks per-service mapping (lines 327–333).
- Error Handling & Observability per-service isolation, rate limit wrapper, `dry_run`, `max_additions_per_run`, capability flags (lines 335–363).
- Cross-service write entry to `match_review` and `match_cache` writes (Phase 4 still owns the review-queue UI/CRUD; Phase 3 only writes review rows).

Explicitly deferred:

- LLM matcher tier and review-queue CRUD/UI: Phase 4.
- Pandora client and three-way sync: Phase 5.
- `solid_queue` recurring jobs and structured-log polish: Phase 6.
- Cosmetic Spotify track-count display fix from Phase 1 live smoke. Still a separate hotfix unless the operator wants it bundled.
- Out-of-band track removals (the orchestrator only **adds** in Phase 3 per spec line 222–223 and the safety controls at lines 357–363).
- Rename **conflict resolution** beyond last-writer-wins as documented in spec.

---

## File Structure

New files in Phase 3:

```
bin/
  ytm_helper.py
  ytm_setup.py            # one-time auth bundle import wizard (CLI)
.venv/                    # project python virtualenv (git-ignored)
requirements.txt          # ytmusicapi pin
app/
  services/
    ytm_helper_runner.rb           # subprocess invoker for bin/ytm_helper.py
    ytm_authorization.rb           # imports/validates ytmusicapi auth bundle
    ytm_client.rb                  # uniform read/write interface
    ytm_canonicalizer.rb           # YTM-side analog of SpotifyCanonicalizer
    remote_candidate_search.rb     # searches target service for canonical track candidates
    cross_service_match_resolver.rb  # runs cascade against searched candidates
    sync_lock_manager.rb           # per-user lock primitive service; model is SyncLock
    sync_orchestrator.rb           # the 10-step algorithm
    client_capabilities.rb         # capability constants module
    rate_limiter.rb                # per-service request wrapper (token bucket)
db/migrate/
  *_create_sync_locks.rb           # if using DB-backed lock (SQLite/PG portable)
lib/
  tasks/
    song_sync.rake                 # extend with song_sync:ytm_setup, song_sync:run
spec/
  bin/
    ytm_helper_python_spec.rb      # run helper as subprocess with mocked ytmusicapi via fake module
  services/
    ytm_helper_runner_spec.rb
    ytm_authorization_spec.rb
    ytm_client_spec.rb
    ytm_canonicalizer_spec.rb
    remote_candidate_search_spec.rb
    cross_service_match_resolver_spec.rb
    sync_lock_manager_spec.rb
    sync_orchestrator_spec.rb
    client_capabilities_spec.rb
    rate_limiter_spec.rb
    spotify_client_writes_spec.rb  # extends spec/services/spotify_client_spec.rb coverage
  fixtures/
    ytm_helper/
      list_playlists.json
      list_playlist_tracks.json
      liked_tracks.json
      search_tracks.json
      create_playlist.json
      add_tracks.json
```

Existing files likely touched:

```
app/services/spotify_client.rb       # add write endpoints (create_playlist, add_tracks, add_to_liked)
app/services/spotify_canonicalizer.rb # extract shared upsert helpers if natural; otherwise leave alone
lib/tasks/song_sync.rake              # add song_sync:ytm_setup, song_sync:run, dry_run flags
README.md                             # ytm_setup steps, song_sync:run usage, .venv prep
.gitignore                            # /.venv/, /tmp/song_sync_oauth.json (latter long overdue)
```

---

## Cross-Cutting Decisions Pinned Up Front

1. **Subprocess per command vs. long-running helper.** Pick **subprocess per command**. ytmusicapi is fast enough; long-running stdin/stdout adds protocol surface for marginal gain. Each helper invocation reads `{"command": "...", "auth": {...}, "args": {...}}` from stdin and writes a single JSON object to stdout. Non-zero exit code on any error; helper still writes structured JSON to stdout. `stderr` is only for diagnostic text and is not the primary protocol.

2. **YTM auth bundle.** Stored encrypted in `service_accounts.credentials` as a JSON object with `auth_type: "browser" | "oauth"`, `auth_json` (the generated `browser.json` or `oauth.json` content), optional `headers_raw` for re-generation/debugging, and optional `oauth_client_id` / `oauth_client_secret` when `auth_type == "oauth"`. The helper accepts the bundle on stdin, writes `auth_json` to a `Tempfile` named with the correct suffix (`browser.json` or `oauth.json`) because `YTMusic` expects file-backed credentials, initializes `YTMusic(tempfile.path, oauth_credentials=OAuthCredentials(...))` for OAuth, and deletes the temp file before exiting. It must not persist credentials outside the encrypted Rails row.

3. **Per-user lock.** New `sync_locks` table, single row per `(user_id)` with timestamp + holder identifier. The ActiveRecord model is `SyncLock`; the service wrapper is `SyncLockManager` to avoid a Ruby constant collision. `SyncLockManager.with_user_lock(user:, holder:, ttl: 30.minutes)` uses a DB-portable two-step primitive: try to insert the row; if it already exists, perform a conditional `UPDATE ... WHERE expires_at < now` and require one affected row. Releases delete the row in `ensure` only when `holder_id` matches. Avoid `SELECT ... FOR UPDATE` and adapter-specific advisory locks in Phase 3; Phase 6 can swap the internals behind the same API.

4. **dry_run.** Orchestrator-level boolean. When true, the orchestrator computes the same actions but every remote-write `sync_action` is recorded with `status: "skipped"` and `error_message: "dry_run"`; no remote write is performed. Do not add a metadata column in Phase 3 just for this flag.

5. **max_additions_per_run.** Per `(user, target_service)` cap. Default 200, configurable on the orchestrator call. When exceeded, remaining additions are written to `sync_actions` with `status: "skipped"` and `error_message: "max_additions_per_run cap reached"` so the next run picks them up.

6. **Rate limiter.** Simple token bucket per `(user, service)` keyed in process memory (sync runs are serial per user). 5 req/s default; configurable via constants on each client. A real distributed limiter is Phase 6.

7. **Cross-service negative cache.** `match_cache` is pair-based, so Phase 3 only writes negative cache entries for concrete `(source external ID, target candidate external ID)` pairs. Do not invent a synthetic "no candidate for this target service" row. Fresh negative pairs expire after 30 days; after that the resolver may search and evaluate again. Empty search results simply skip the track for this run without writing `match_cache`.

8. **Task ordering dependency.** Implement capability flags + uniform client lifecycle methods before `RemoteCandidateSearch`, `CrossServiceMatchResolver`, or `SyncOrchestrator`. The plan keeps the overall task count at 18, but Task 10 is the interface task so every later service can depend on `service_name`, `validate!`, `refresh!`, `reauth_required?`, and `SUPPORTS_*`.

9. **Match review writes.** Cross-service ambiguous and unresolved cases write a `MatchReview` row. Phase 3 does NOT build any UI/API to resolve them — Phase 4's job. Orchestrator skips a review-pending track for the current run and continues.

10. **Search vs. inline cascade.** When resolving a canonical track on a target service:
   - First check existing `track_mappings(target_service, ?)` for a row whose canonical_track matches. Cheap.
   - Else call `target_client.search_tracks(query: payload.title, artist: payload.artist, limit: 20)`.
   - Else fall back to a stripped-parenthetical query.
   - Run `MatcherCascade.call(source: payload, candidates: searched_candidates)`. The candidates are `Matching::TrackPayload`s built from search hits.

11. **Liked tracks.** `is_liked=true` canonical playlist is just another playlist for orchestration purposes. Per-service write maps to `add_to_liked` (Spotify `PUT /me/tracks`, YTM `rate_song(LIKE)`). Capability `supports_liked_tracks` is true for both.

---

## Task 1: Python helper baseline + venv

**Files:**
- Create: `requirements.txt`
- Create: `bin/ytm_helper.py` (skeleton with `--help` and unknown-command error)
- Create: `.gitignore` entry for `/.venv/`
- Create: `spec/bin/ytm_helper_python_spec.rb`

- [ ] **Step 1: Add requirements.txt**

```
ytmusicapi~=1.11.5
```

- [ ] **Step 2: Bootstrap venv**

```bash
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt
```

- [ ] **Step 3: Write the failing spec**

`spec/bin/ytm_helper_python_spec.rb` should invoke the helper via subprocess and assert:

- `--help` exits 0 with usage on stdout.
- Unknown command exits non-zero with a JSON error on stdout: `{"error": "unknown_command", ...}`.
- Missing/empty stdin exits non-zero with `{"error": "missing_input"}`.

- [ ] **Step 4: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/bin/ytm_helper_python_spec.rb
```

- [ ] **Step 5: Implement bin/ytm_helper.py skeleton**

Reads JSON from stdin (or `--help`), dispatches by `command` field, writes JSON to stdout, exits 0 on success / non-zero on error. Define a `_emit_error(code, message)` helper. No commands implemented yet; unknown command returns the error shape.

- [ ] **Step 6: Run, expect PASS**

- [ ] **Step 7: Commit**

```bash
git add requirements.txt bin/ytm_helper.py .gitignore spec/bin/ytm_helper_python_spec.rb
git commit -m "feat: add ytm_helper.py skeleton + venv pin"
```

---

## Task 2: YtmHelperRunner — subprocess invoker

**Files:**
- Create: `app/services/ytm_helper_runner.rb`
- Create: `spec/services/ytm_helper_runner_spec.rb`

- [ ] **Step 1: Spec**

Cover:

- `YtmHelperRunner.call(command:, args:, auth:)` invokes `.venv/bin/python bin/ytm_helper.py`, writes the JSON envelope to stdin, parses stdout JSON.
- Non-zero exit code raises `YtmHelperRunner::HelperError` with the parsed stdout JSON (or the raw stderr if not parseable).
- Timeout (default 30s) kills the process and raises `YtmHelperRunner::TimeoutError`.
- Stdin contains `{"command": "...", "auth": {...}, "args": {...}}`.

Stub the subprocess call with a fake helper script (a tiny shell script that echoes a fixture and exits with a configurable code).

- [ ] **Step 2: Run, expect FAIL → Step 3: Implement → Step 4: PASS → Step 5: Commit**

```ruby
git commit -m "feat: add YtmHelperRunner subprocess invoker"
```

---

## Task 3: ytm_helper.py auth + read commands

**Files:**
- Modify: `bin/ytm_helper.py`
- Create: `spec/fixtures/ytm_helper/{list_playlists,list_playlist_tracks,liked_tracks}.json`

Commands to add:

- `validate_auth` — given an auth bundle, calls a no-op like `YTMusic(auth).get_account_info()`. Returns `{"ok": true, "account": {...}}` or `{"ok": false, "reason": "..."}`.
- `list_playlists` — `YTMusic(auth).get_library_playlists(limit=200)`. Returns `{"playlists": [{external_id, name, description, track_count}, ...]}`.
- `list_playlist_tracks` — `args: {playlist_id}`. Returns `{"tracks": [{external_id, title, artist, album, duration_ms, isrc?}, ...]}` (YTM rarely exposes ISRC; field is null when missing).
- `liked_tracks` — Returns `{"tracks": [...]}` (uses `get_library_songs` since YTM "Likes" is the songs library).

Each command uses fixture data when invoked with `auth: {"fixture": true, "name": "..."}` so the Ruby specs can exercise the helper without real YTM.

- [ ] **Step 1: Spec the helper directly via subprocess + fixture mode**
- [ ] **Step 2: FAIL → Step 3: Implement commands → Step 4: PASS → Step 5: Commit**

```ruby
git commit -m "feat: ytm_helper.py read commands (auth, playlists, liked)"
```

---

## Task 4: YtmAuthorization — bundle import service

**Files:**
- Create: `app/services/ytm_authorization.rb`
- Create: `spec/services/ytm_authorization_spec.rb`

Behavior:

- `YtmAuthorization.from_bundle(auth_type:, auth_json:, headers_raw: nil, oauth_client_id: nil, oauth_client_secret: nil)` validates the bundle by calling helper `validate_auth`. Returns `{credentials: ..., external_user_id: ...}` ready to store.
- Failure surfaces a typed `YtmAuthorization::InvalidBundle` with the helper's reason.
- Stores the bundle in `service_accounts.credentials` (encrypted by Phase 1 wiring).

Live ytmusicapi setup is out of scope for the spec — operator runs `python bin/ytm_setup.py` separately to generate the bundle. The wizard may support browser headers first and OAuth later, but the stored bundle shape above is stable either way.

- [ ] Standard RED → GREEN → commit cycle.

```ruby
git commit -m "feat: import + validate YouTube Music auth bundle"
```

---

## Task 5: YtmClient — read endpoints

**Files:**
- Create: `app/services/ytm_client.rb`
- Create: `spec/services/ytm_client_spec.rb`

Mirrors the read side of `SpotifyClient`:

- `list_playlists` → `[{external_id, name, description, track_count, owner_id, raw}]`
- `list_playlist_tracks(playlist_external_id:)` → normalized track hashes
- `liked_tracks` → normalized track hashes

Each method calls `YtmHelperRunner.call(command: ..., auth: bundle)` and passes through the helper's already-normalized hashes.

`search_tracks` is intentionally deferred until Task 9 because the helper search command is introduced in Task 8. Capability constants are centralized in Task 10.

- [ ] Standard cycle. Specs use the fixture-mode helper (so no live YTM).

```ruby
git commit -m "feat: add YtmClient read endpoints (helper-backed)"
```

---

## Task 6: YtmCanonicalizer

**Files:**
- Create: `app/services/ytm_canonicalizer.rb`
- Create: `spec/services/ytm_canonicalizer_spec.rb`

`YtmCanonicalizer.call(user:, service_account:, client: YtmClient.new(...), trigger:)` mirrors `SpotifyCanonicalizer`:

- Same SyncRun + SyncRunService audit shape.
- Uses `CanonicalTrackResolver` for tracks (Phase 2 service is service-agnostic — pass `service: "ytm"`).
- Liked pseudo-playlist convention: `external_id: "liked"`, name `"Liked Songs"`, `is_liked: true` (per Phase 2 amendment, applies across services).
- Same SHA-256 snapshot hash, idempotent re-run, no auto-merge of same-named playlists.
- Reuses 403-style skip semantics: catch a `YtmHelperRunner::HelperError` whose payload signals a per-playlist permission failure, log and skip that playlist; other errors abort the run.

If implementation feels duplicative with `SpotifyCanonicalizer`, extract a `ServiceCanonicalizer` mixin or base class as part of this task — but only if extraction is small and obvious, not as a separate refactor.

- [ ] Standard cycle.

```ruby
git commit -m "feat: canonicalize YouTube Music playlists and liked tracks"
```

---

## Task 7: SpotifyClient write endpoints

**Files:**
- Modify: `app/services/spotify_client.rb`
- Modify: `spec/services/spotify_client_spec.rb`
- Create: `spec/services/spotify_client_writes_spec.rb` (or extend existing spec file — author's choice)

Methods to add:

- `create_playlist(name:, description: nil, public: false)` → returns the new external_id. Uses `POST /users/{user_id}/playlists` after a one-time `GET /me` lookup of the current user id (cache on the instance).
- `add_tracks_to_playlist(playlist_external_id:, track_external_ids:)` — uses `POST /playlists/{id}/tracks` with `uris: ["spotify:track:...", ...]`. Batches at 100 per request (Spotify's hard limit). Idempotent: Spotify accepts duplicates; the orchestrator computes the diff first.
- `add_to_liked(track_external_ids:)` — `PUT /me/tracks` with `ids` query, batched at 50.
- Capability constants on the class.

Reuse the typed `SpotifyClient::ApiError` introduced in Phase 2. Continue to use the read-side refresh hook for tokens.

Add scopes the rake `song_sync:auth` flow already requests? **Yes** — current Phase 1 scopes are read-only (`user-library-read playlist-read-private playlist-read-collaborative`). Add `playlist-modify-private playlist-modify-public user-library-modify`. This means existing stored tokens need re-auth — surface that as a clear setup note, do NOT silently invalidate.

- [ ] Standard cycle. Add a spec that asserts batching at 100 (mock 250 ids → expect 3 stub_requests).

```ruby
git commit -m "feat: add SpotifyClient write endpoints + write scopes"
```

---

## Task 8: ytm_helper.py write commands

**Files:**
- Modify: `bin/ytm_helper.py`
- Create: `spec/fixtures/ytm_helper/{create_playlist,add_tracks,search_tracks}.json`

Commands to add:

- `search_tracks` — `args: {query, limit}`, returns `{"tracks": [...]}` of normalized hashes.
- `create_playlist` — `args: {name, description, privacy: "PRIVATE"}`, returns `{"external_id": "..."}`.
- `add_tracks` — `args: {playlist_id, track_ids}`, returns `{"added": N, "duplicates": M}`. ytmusicapi natively dedupes; we report so the orchestrator can record it.
- `add_to_liked` — `args: {track_ids}`, calls `rate_song(LIKE)` per id, returns counts.

Fixture mode honored for all. Live mode raises a structured error if `auth.fixture` is missing AND the real ytmusicapi call fails.

- [ ] Standard cycle.

```ruby
git commit -m "feat: ytm_helper.py write commands (search, create, add)"
```

---

## Task 9: YtmClient write endpoints

**Files:**
- Modify: `app/services/ytm_client.rb`
- Modify: `spec/services/ytm_client_spec.rb`

Methods to add: `search_tracks`, `create_playlist`, `add_tracks_to_playlist`, `add_to_liked`. Each delegates to `YtmHelperRunner`.

- [ ] Standard cycle.

```ruby
git commit -m "feat: add YtmClient write endpoints"
```

---

## Task 10: Capability flags + uniform client interface

**Files:**
- Create: `app/services/client_capabilities.rb`
- Modify: `app/services/spotify_client.rb`, `app/services/ytm_client.rb`
- Create: `spec/services/client_capabilities_spec.rb`

`ClientCapabilities` is a small module that defines the constant names so each client can `include` it and declare:

```ruby
SUPPORTS_LIKED_TRACKS = true
SUPPORTS_PLAYLIST_CREATE = true
SUPPORTS_BATCH_ADD = true
```

Plus uniform instance methods:

- `service_name` → `"spotify"` / `"ytm"`
- `validate!` → raises typed error or returns `true`
- `refresh!` → service-specific refresh (Spotify reuses the Phase 1 refresh hook; YTM is a no-op until token rotation is needed)
- `reauth_required?` → returns boolean from the underlying `service_account.status`

Orchestrator branches on `client.class::SUPPORTS_*` constants, never on `client.is_a?(...)`.

This task must happen before `RemoteCandidateSearch` and `SyncOrchestrator`; both depend on `service_name` and `validate!`.

- [ ] Standard cycle. Spec verifies both clients include the module and respond to all methods.

```ruby
git commit -m "feat: uniform client capability flags + lifecycle methods"
```

---

## Task 11: RemoteCandidateSearch + CrossServiceMatchResolver

**Files:**
- Create: `app/services/remote_candidate_search.rb`
- Create: `app/services/cross_service_match_resolver.rb`
- Create: `spec/services/remote_candidate_search_spec.rb`
- Create: `spec/services/cross_service_match_resolver_spec.rb`

`RemoteCandidateSearch.call(target_client:, source_payload:)` strategy:

1. Build query from `source_payload.title` + `source_payload.primary_artist`.
2. Call `target_client.search_tracks(query:, limit: 20)`.
3. If results size < 5, fall back to a stripped-parenthetical query.
4. Combine both result sets, dedupe by target `external_id`, and map to `Matching::TrackPayload`s with `service: target_client.service_name`.

`CrossServiceMatchResolver.call(user:, canonical_track:, target_service:, target_client:, sync_run: nil)`:

1. Existing target `track_mapping` for canonical_track? Return it.
2. Build `Matching::TrackPayload` from `canonical_track` (treat canonical as source).
3. `RemoteCandidateSearch.call`.
4. Drop candidates with a fresh pair-level negative `match_cache` row for `(canonical source ID, target candidate ID)`.
5. If no candidates remain, return nil with `reason: :no_candidates` and do not write `match_cache`.
6. `MatcherCascade.call(source: payload, candidates: results)`.
7. Auto-apply → create `track_mapping(target_service, candidate.external_id)` pointing to canonical_track. Return mapping.
8. Review-tier (review floor ≤ confidence < auto-apply threshold) → upsert `match_review(user, source_service, source_external_id, target_service, candidate_payload, status: "open", sync_run:)`. Return nil with `reason: :review`.
9. Negative with a candidate → write pair-level `match_cache` negative for `(source, candidate)` through the existing `Matching::MatchCacheWriter`, which updates an existing symmetric pair instead of blindly inserting duplicates. Return nil with `reason: :no_match`.

The resolver is service-agnostic and stateless; orchestrator calls it per (canonical_track, target_service).

- [ ] Standard cycle. Spec heavily fixturized using fake target clients with stub `search_tracks`.

```ruby
git commit -m "feat: cross-service match resolver with review + pair negative cache"
```

---

## Task 12: SyncLockManager — per-user serialization

**Files:**
- Create: `db/migrate/*_create_sync_locks.rb`
- Create: `app/models/sync_lock.rb`
- Create: `app/services/sync_lock_manager.rb`
- Create: `spec/models/sync_lock_spec.rb`
- Create: `spec/services/sync_lock_manager_spec.rb`

Schema: `(id, user_id unique, holder_id, acquired_at, expires_at, created_at, updated_at)`.

`SyncLockManager.with_user_lock(user:, holder:, ttl: 30.minutes) { ... }`:

- Acquires by first trying to insert a row for the user. If a row already exists, attempts a conditional update where `expires_at < now()` and requires exactly one affected row. If the row exists and is unexpired, raises `SyncLockManager::Held`.
- Yields the block.
- Releases (deletes the row) on `ensure` only if `holder_id` still matches.

Phase 6 will swap to a real advisory lock when solid_queue arrives; the API stays the same.

- [ ] Standard cycle. Spec covers unexpired lock rejection, expired lock takeover, and ensure-release behavior. Avoid connection-level concurrency tricks that are brittle on SQLite.

```ruby
git commit -m "feat: add per-user sync lock primitive"
```

---

## Task 13: SyncOrchestrator — read + canonicalize stages

**Files:**
- Create: `app/services/sync_orchestrator.rb`
- Create: `spec/services/sync_orchestrator_spec.rb`

`SyncOrchestrator.call(user:, trigger: "manual", dry_run: false, max_additions_per_run: 200)` implements spec steps 1–6:

1. `SyncRun.create!(...)` + `SyncRunService` per healthy service account.
2. Validate auth: each `service_account` calls `client.validate!` (uniform interface added in Task 10). On failure, mark `service_account.status = "reauth_required"` and skip that service for this run; other services continue.
3. Fetch remote state per healthy service. Per-service exception → record on `SyncRunService(status: "failure", error_message:)` and continue. Never infer deletes from a failed source.
4. Reconcile playlist identities (existing mappings win, then normalized name match across services, else create canonical). Do not merge two playlists from the same service just because their normalized names collide; same-service duplicates remain separate unless an existing mapping already identifies them. Cross-service playlist creation is deferred to step 9; Phase 3 only creates canonical playlists at this step.
5. Canonicalize observed tracks via `CanonicalTrackResolver` (already service-agnostic from Phase 2).
6. Upsert `canonical_playlist_tracks` for every observed remote membership (idempotent). Absence from a service does not remove rows.

Steps 7–10 are Task 14. This task ships a working "read everything, canonicalize everything" mode that the next task extends to writes.

- [ ] Standard cycle. Spec uses fake Spotify and YTM clients (instance_double with `list_playlists`, `list_playlist_tracks`, `liked_tracks`, `validate!`).

```ruby
git commit -m "feat: SyncOrchestrator stages 1-6 (read + canonicalize)"
```

---

## Task 14: SyncOrchestrator — write stages + safety controls

**Files:**
- Modify: `app/services/sync_orchestrator.rb`
- Modify: `spec/services/sync_orchestrator_spec.rb`

Extend with the write half of the spec algorithm. The plan splits playlist existence, diffing, resolution, writes, and finalization into explicit sub-steps so missing target playlists are handled safely:

7. Per healthy target service and sync-enabled canonical playlist, determine the target mapping. Existing mappings win. If no target mapping exists and `client.class::SUPPORTS_PLAYLIST_CREATE` is true, schedule playlist creation before track writes; for diff purposes the target currently has zero tracks. If no mapping exists and playlist creation is unsupported, record skipped actions and continue.
8. Compute `canonical_union − fetched_remote_tracks` for each target playlist. The diff is the addition set.
9. Resolve target external IDs via `CrossServiceMatchResolver`. Skipped tracks (review/negative/cached) are recorded in `sync_actions` with `status: "skipped"` and the reason in `error_message`.
10. Push remote writes:
   - Create missing playlists first per target service (uses `client.create_playlist`). Insert the new `playlist_mapping` immediately so a later step can write tracks to it.
   - For each canonical playlist, `client.add_tracks_to_playlist(...)` in batches up to `max_additions_per_run` per `(user, target_service)`. Excess additions are written as `skipped` `sync_actions` with reason `"max_additions_per_run cap reached"` so the next run drains them.
   - Special-case the liked pseudo-playlist: call `client.add_to_liked(...)` instead of `add_tracks_to_playlist`.
   - Each write logged as a `SyncAction` with `status: "success" | "failure" | "skipped"`.
11. Finalize: update `playlist_mappings.last_seen_snapshot_hash`/`last_synced_at`, write run summary, set `SyncRun.status` to `success` / `partial_failure` / `failure`.

`dry_run`: when true, every `client.create_playlist` / `add_tracks_to_playlist` / `add_to_liked` call is replaced by a recorded `SyncAction(status: "skipped", error_message: "dry_run")`. No remote calls.

Critical invariant assertion (spec line 239–242): the spec for this task asserts that if a write step raises mid-run, all `canonical_playlist_tracks` from steps 5–6 are already persisted (they happen before any remote write). Test by injecting a target client whose `add_tracks_to_playlist` raises after one successful call — assert the canonical state is intact.

- [ ] Standard cycle.

```ruby
git commit -m "feat: SyncOrchestrator write stages (dry_run + cap)"
```

---

## Task 15: RateLimiter — per-(user, service) token bucket

**Files:**
- Create: `app/services/rate_limiter.rb`
- Create: `spec/services/rate_limiter_spec.rb`
- Modify: `app/services/spotify_client.rb`, `app/services/ytm_client.rb`

`RateLimiter.for(user:, service:, rate_per_second: 5)` returns a process-local token bucket. `bucket.throttle { ... }` blocks until a token is available, then yields.

Integrate it inside `SpotifyClient` and `YtmClient` request/helper paths in this task so the orchestrator does not have to wrap every call. Per-service constants override the default.

- [ ] Standard cycle. Spec uses Time stubbing to assert that 6 calls in 1 second take at least 200ms wall time when rate is 5/sec, and verifies each client invokes the limiter around outbound requests/helper calls.

```ruby
git commit -m "feat: per-(user, service) rate limiter"
```

---

## Task 16: Rake tasks + README + ytm_setup wizard

**Files:**
- Modify: `lib/tasks/song_sync.rake`
- Modify: `README.md`
- Create: `bin/ytm_setup.py`

Rake additions:

- `song_sync:ytm_setup[user_ref]` — runs `bin/ytm_setup.py` interactively (paste browser headers, or OAuth client credentials if implemented) and stores the validated bundle via `YtmAuthorization.from_bundle`.
- `song_sync:run[user_ref]` — calls `SyncOrchestrator.call(user:, trigger: "manual", dry_run: true)`.
- `song_sync:run[user_ref,dry_run]` — parses `dry_run`; only the literal `"false"` performs remote writes.
- `song_sync:run[user_ref,dry_run,max_additions]` — passes `max_additions_per_run:`.

`bin/ytm_setup.py` is a small CLI wrapper around ytmusicapi's browser-header setup flow (`ytmusicapi.setup(..., headers_raw:)`) and/or OAuth setup flow. It prints the normalized bundle (`auth_type`, `auth_json`, optional source fields) as JSON to stdout for the rake task to capture.

README updates:

- Phase 3 setup section: `python3 -m venv .venv && .venv/bin/pip install -r requirements.txt`.
- ytm_setup walkthrough.
- `song_sync:run` usage with dry_run.
- Note about Spotify scope upgrade (re-auth needed once after Phase 3 lands).
- Safety note: default `song_sync:run[local]` is dry-run. Live writes require `song_sync:run[local,false,5]` or another explicit cap.

- [ ] Standard cycle (specs only for the rake task wiring; the wizard is operator-driven).

```ruby
git commit -m "feat: add ytm_setup + song_sync:run rake tasks + README"
```

---

## Task 17: End-to-end orchestrator integration spec

**Files:**
- Create: `spec/integration/spotify_ytm_round_trip_spec.rb`

A single integration spec that exercises the full orchestrator with **two fake clients** (Spotify and YTM) wired with a hand-crafted scenario:

- Spotify has `Road Trip` with 3 tracks (T1, T2, T3); YTM does not have `Road Trip` and is missing T1.
- YTM has `Coding` with 2 tracks (T4, T5); Spotify has `Coding` (already mapped) but is missing T4.
- Liked: Spotify has L1, L2; YTM has L2, L3.

After a single orchestrator run:

- `Road Trip` exists on YTM with T1, T2, T3.
- Spotify's `Coding` mapping already existed; T4 added to Spotify.
- Spotify Liked gains L3; YTM Likes gains L1.
- All canonical state is consistent: 1 canonical_track per real song, idempotent on a second run (no duplicate writes).
- `sync_run.summary` reports the right counts.

- [ ] Standard cycle.

```ruby
git commit -m "test: end-to-end Spotify <-> YTM round-trip integration"
```

---

## Task 18: Phase 3 final verification + tag

- [ ] **Step 1: Full suite + targeted RuboCop**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rubocop app/services/ytm_client.rb app/services/ytm_canonicalizer.rb app/services/cross_service_match_resolver.rb app/services/remote_candidate_search.rb app/services/sync_orchestrator.rb app/services/sync_lock_manager.rb app/services/rate_limiter.rb app/services/ytm_authorization.rb app/services/ytm_helper_runner.rb app/services/client_capabilities.rb lib/tasks/song_sync.rake
.venv/bin/python -m py_compile bin/ytm_helper.py bin/ytm_setup.py
```

- [ ] **Step 2: Live smoke (read-only)**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rails 'song_sync:run[local,true]'   # dry_run
```

Expected: a SyncRun completes with status `success`, summary lists planned actions, no remote writes occurred. Verify by checking each service via `bin/rails 'song_sync:list_playlists[local,spotify]'` (Phase 1) and the equivalent YTM read.

- [ ] **Step 3: Live smoke (real writes)**

Only if operator gives explicit go-ahead with a small test playlist. Cap `max_additions_per_run` at a small value (e.g. 5) to limit blast radius:

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rails 'song_sync:run[local,false,5]'
```

Verify the write actions in both services. **Do not run live writes unprompted.**

- [ ] **Step 4: Tag**

```bash
git tag -a phase-3 -m "Phase 3: YouTube Music + first cross-service writes"
```

---

## Phase 3 Acceptance Criteria

- `bin/rspec` is green.
- `bin/ytm_helper.py` exposes `validate_auth`, `list_playlists`, `list_playlist_tracks`, `liked_tracks`, `search_tracks`, `create_playlist`, `add_tracks`, `add_to_liked` (with fixture-mode support).
- `YtmClient` and `SpotifyClient` both expose the same uniform read+write interface (capability flags + `validate!`, `refresh!`, `reauth_required?`, `service_name`).
- `SyncOrchestrator` performs all 10 spec steps with per-user lock, isolated per-service failures, `dry_run`, and `max_additions_per_run`.
- `CrossServiceMatchResolver` writes pair-level `match_cache` negatives when a concrete target candidate exists, writes `match_review` for ambiguous, creates `track_mapping` for auto-apply.
- The integration spec covers a non-trivial round-trip (different additions in each direction; liked tracks; idempotent re-run).
- `bin/rails 'song_sync:run[local]'` runs against the user's real Spotify + YTM accounts without errors (dry_run by default; explicit live-write opt-in).
- No Pandora references introduced (Phase 5 boundary).
- No LLM matcher invocations (Phase 4 boundary).

---

## Reviewer Decisions / Open Questions

1. Subprocess-per-command vs. long-running helper — keep subprocess-per-command for Phase 3. Startup cost is acceptable and the protocol is easier to test.
2. `SyncLock` table vs. Postgres advisory lock vs. file-based — keep DB table for SQLite/PG portability, but implement as insert-or-conditional-update, not `SELECT ... FOR UPDATE` or adapter-specific advisory locks.
3. Spotify scope upgrade requires re-auth — acceptable. Do not add a separate `auth_writes`; update the existing `song_sync:auth` flow/scopes and document one-time re-auth.
4. `RemoteCandidateSearch` fallback threshold — keep `< 5` fallback in Phase 3; tests should pin it. Tune later with real data if needed.
5. `song_sync:reviews:list` — do not ship in Phase 3. MatchReview rows may be written, but inspection/CRUD belongs to Phase 4.
6. Cross-service negative cache freshness window — pin 30 days as a resolver constant, but only for concrete source/candidate pairs. Empty-search no-match outcomes are not cached in Phase 3.
7. `sync_action` granularity — emit one action per resolution/write outcome, not per candidate. Candidate-level details stay in matcher features or debug logs.

---

## Self-review notes (claude-drafted)

- **Spec coverage:** Phase 3 covers the full 10-step sync algorithm, both YTM and Spotify writes, the first MatchReview/MatchCache writes, and the safety controls (dry_run, max_additions, capability flags, rate limiter, per-user lock).
- **Out-of-scope:** LLM matcher (Phase 4), Pandora (Phase 5), background jobs (Phase 6), out-of-band remove operations, structured-log polish.
- **Testing posture:** Each task ships a failing spec first. Live YTM is exercised only via fixture-mode helper in unit tests; the integration spec uses fake clients; live smoke is the operator's call.
- **Risk areas:**
  1. The integration spec (Task 17) is the linchpin — if it passes, the orchestrator is genuinely correct end-to-end. Worth extra attention during review.
  2. Spotify scope upgrade — silent re-auth is bad UX; the rake task should detect old scopes and prompt.
  3. ytmusicapi version drift — pinning `~> 1.11.5` keeps this constrained for now; the helper insulates us, but if YTM internals shift the helper is the only thing to fix.

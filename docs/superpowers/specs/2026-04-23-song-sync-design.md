# song-sync Design

## Goal

An AI-assisted service that keeps the user's playlists **additively synced
with dedupe** across Spotify, YouTube Music, and Pandora. A playlist created
on any service propagates to the other two; a track added on any service
appears on the other two; nothing is ever deleted by the sync.

Designed as a Rails API from day one so it can be exposed as a multi-user web
app later. Local single-user use comes first.

## Non-Goals

- Deletions, dislike propagation, or negative feedback sync. (MVP is
  additive-only; dislikes are out of scope.)
- Position/order unification across services. Services keep their native
  ordering.
- Podcasts, audiobooks, videos — tracks/songs only.
- Real-time or sub-minute sync. Scheduled every 2–3h plus on-demand is
  sufficient.
- Multi-user web UI. Only the API surface and CLI are in scope for the first
  implementation.

## Stack

- **Rails 8 API-mode** app.
- **Postgres** in prod, **SQLite** in dev (standard Rails config).
- **solid_queue** + recurring tasks for the 2h cadence and on-demand jobs.
  (Sidekiq is a later escape hatch if throughput requires it.)
- **ActiveRecord Encryption** for at-rest encryption of service credentials.
- **Anthropic SDK** (Ruby) for the LLM matcher. Configurable model —
  default Haiku-tier for the common case, Sonnet-tier escalation.
- **Python helper** (`bin/ytm_helper.py`) via subprocess with JSON stdin/
  stdout. Uses `ytmusicapi`. Rails issues batched commands; helper returns
  normalized JSON.

## Service API Landscape

- **Spotify:** Official Web API, OAuth 2.0 Authorization Code + PKCE.
  Trivial.
- **YouTube Music:** No official API. `ytmusicapi` (Python, v1.11.5+)
  wraps the internal API using OAuth credentials from the YouTube Data
  API console. Full playlist CRUD.
- **Pandora:** No public API. Internal REST/RPC API at
  `POST /api/v{N}/...` plus Apollo GraphQL at `/api/v1/graphql/graphql`.
  Auth via `X-AuthToken` header (plus `X-CsrfToken` from cookie). Playlist
  endpoints (confirmed by network inspection of the web client):
  `/api/v6/collections/getSortedPlaylists`, `/api/v6/collections/getItems`,
  `/api/v{N}/playlists/{create|appendItems|deleteTracks|editTracks|setDetails|getTracks|annotatePlaylists}`.
  The login endpoint (`/api/v1/auth/login`) is protected by PerimeterX
  bot detection; headless Chrome is blocked (`errorCode 1215`). The
  workaround is one-time real-browser login, persist the `X-AuthToken`,
  and hit the REST API directly from Rails thereafter. Token has finite
  lifetime; re-import required periodically.

## Architecture

API-mode Rails 8 app. All business logic lives in `app/services/` so it is
callable from rake tasks, background jobs, and a future JSON API. Controllers
and rake tasks are thin shells.

```
app/
  services/
    spotify_client.rb
    ytm_client.rb            # shells out to bin/ytm_helper.py
    pandora_client.rb
    sync_orchestrator.rb
    matching/
      isrc_matcher.rb
      normalized_matcher.rb
      fuzzy_matcher.rb
      llm_matcher.rb         # Anthropic API
  models/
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
  jobs/
    sync_user_job.rb
    sync_service_job.rb
bin/
  ytm_helper.py              # ytmusicapi wrapper, JSON stdin/stdout
config/
  recurring.yml              # solid_queue cadence
lib/
  tasks/
    song_sync.rake           # rails song_sync:run[user_id], auth[user,service]
```

## Data Model

Eleven tables. User-owned rows carry `user_id` directly for indexing and
authorization. Global tables (track identity, match cache) have no
`user_id` so they can be reused across users.

```
users                       id, email, local_only, created_at

service_accounts            id, user_id, service, credentials_encrypted,
                            external_user_id, status, last_synced_at,
                            reauth_required_at, metadata
                            unique(user_id, service)

canonical_tracks            id, title, artist, album, duration_ms,
                            isrc (indexed, nullable),
                            normalized_key (indexed), metadata
                            # one row per real song, service-agnostic

track_mappings              id, canonical_track_id, service, external_id,
                            raw_metadata
                            unique(service, external_id)

canonical_playlists         id, user_id, name, description,
                            is_liked (bool), sync_enabled (bool),
                            metadata

playlist_mappings           id, user_id, canonical_playlist_id, service,
                            external_id, last_seen_snapshot_hash,
                            last_synced_at, remote_name, metadata
                            unique(canonical_playlist_id, service)
                            unique(user_id, service, external_id)

canonical_playlist_tracks   canonical_playlist_id, canonical_track_id,
                            first_seen_at, source_service,
                            source_external_id, source_sync_run_id
                            unique(canonical_playlist_id, canonical_track_id)

match_cache                 id, service_a, external_id_a,
                            service_b, external_id_b,
                            decision, confidence, method, resolved_at,
                            model, features
                            # NOT user-scoped; global reuse
                            # method ∈ {isrc, normalized, fuzzy, llm}
                            # decision ∈ {same, substitute, negative, ambiguous}

match_reviews               id, user_id, source_service, source_external_id,
                            target_service, candidate_payload,
                            status, chosen_external_id, sync_run_id

sync_runs                   id, user_id, status, started_at, finished_at,
                            trigger, summary, error_message

sync_run_services           id, sync_run_id, service, status,
                            fetched_playlists_count, fetched_tracks_count,
                            added_tracks_count, created_playlists_count,
                            error_message

sync_actions                id, sync_run_id, user_id, action_type, service,
                            canonical_playlist_id, canonical_track_id,
                            external_id, status, error_message
```

### Design choices

1. **`canonical_tracks` and `track_mappings` are global.** A track identity
   can be reused across users, which keeps LLM match cost sublinear as
   users grow. No PII leaks because the cache stores external track IDs,
   not playlist context.

2. **`canonical_playlist_tracks` is the source of truth** for "what should
   be in this playlist." The sync loop folds observed state into this table
   and computes diffs from it.

3. **`match_cache` stores decisions, not just positive matches.** Negative
   and ambiguous outcomes prevent repeated LLM calls for the same bad
   candidate pair.

4. **`sync_runs`/`sync_actions` are non-optional.** The first support
   question is "why did this playlist change?" and there must be a durable
   answer.

5. **No `position` on `canonical_playlist_tracks`.** Services maintain
   native ordering; new additions are appended in discovery order;
   `first_seen_at` gives a deterministic tiebreaker.

6. **Playlist-name normalization:** NFKC unicode normalize, strip combining
   marks, lowercase, collapse internal whitespace, trim. Emoji and
   punctuation are preserved. Distinct remote playlists with the same
   normalized name never auto-merge — the first one to appear claims the
   name, subsequent ones get their own canonical.

## Sync Algorithm

`SyncOrchestrator.call(user:, trigger:)` runs as a single-user job under a
per-user lock. Cron and manual invocations cannot overlap for the same user.
Different users sync concurrently.

1. **Create `sync_run`.** Record trigger (`manual` / `scheduled` / `api`),
   snapshot enabled service accounts.
2. **Validate auth.** Refresh tokens where possible. Mark any service
   `reauth_required` and skip it. Never infer deletes from a service that
   could not be fetched.
3. **Fetch remote state.** Each service client returns normalized
   playlists, liked tracks, and playlist tracks. Per-service failures are
   isolated and recorded in `sync_run_services`; the run continues with
   healthy services.
4. **Reconcile playlist identities.** Existing `playlist_mappings` win.
   New remote playlists match by normalized name within the user's scope.
   If no canonical playlist exists, create one. If a canonical playlist is
   missing on a healthy service, create it remotely and insert a new
   mapping.
5. **Canonicalize observed tracks.** For each remote track:
   - if `track_mappings(service, external_id)` exists, use its canonical
     track;
   - else run the matching cascade against existing canonical tracks and
     known service mappings;
   - if confidently matched, create the missing `track_mapping`;
   - if unmatched, create a new `canonical_track` plus source mapping;
   - if ambiguous, create/update `match_review` and do not use this
     candidate for cross-service writes yet.
6. **Fold into canonical union.** Upsert `canonical_playlist_tracks` for
   every observed remote membership. Absence from a service never removes
   a row.
7. **Compute outbound additions.** For each healthy target service and
   mapped canonical playlist, compute
   `canonical_union − fetched_remote_tracks`.
8. **Resolve target external IDs.** For each missing canonical track, use
   an existing `track_mapping` for the target service. If none exists,
   search the target service and run the matching cascade against
   candidates. If still unresolved, file a `match_review` and skip this
   one track for this run.
9. **Push remote writes in batches.** Create missing playlists first, then
   add tracks. Record each write in `sync_actions`. Writes are idempotent
   because they are computed from a fresh remote snapshot and clients
   tolerate "already exists" responses.
10. **Finalize.** Update snapshot hashes, service counters,
    `last_synced_at`, and `sync_run.summary`.

**Critical invariant:** persist canonical union state *before* remote
writes. If a target service fails mid-run, the canonical intent remains
durable and the next run resumes the missing additions.

## Matching Cascade

The matcher answers one question: "can source track S be represented by
target track T without surprising the user?"

- Exact recording is preferred.
- Same artist + same song + different official release (remaster, deluxe,
  region-specific master) is an **acceptable substitute** when exact is
  unavailable and confidence is high. Auto-applied at `confidence >= 0.95`.
- Covers, live versions when source is studio, karaoke, and
  sped-up/nightcore variants are rejected unless explicitly reviewed.

### Candidate generation

- Existing `track_mappings` for the same canonical track.
- ISRC lookup when source has ISRC and the target service exposes it.
- Target-service search by normalized `title artist`, top 10–20 candidates.
- Fallback searches that strip parentheticals ("remastered", "deluxe",
  "feat.", edition markers).

### Cascade

1. **ISRC matcher.** Exact ISRC → confidence `1.0` unless metadata is
   obviously contradictory.
2. **Normalized matcher.** Normalized title + overlapping primary artist +
   duration within 3 seconds → high confidence.
3. **Fuzzy matcher.** Weighted title similarity, artist overlap, duration
   distance, explicit/live/remaster penalties, album/release-year hints.
4. **LLM matcher.** Invoked only for ambiguous high-value candidates. Sends
   source track and a compact candidate list; requires structured JSON:
   `{same_recording, acceptable_substitute, candidate_id, confidence, reason}`.

### Thresholds

- Auto-apply deterministic exact (ISRC / normalized match): `>= 0.97`
- Auto-apply fuzzy/LLM matches: `>= 0.92` with top-candidate margin `>= 0.08`
- Auto-apply LLM "acceptable substitute": `>= 0.95`
- Review queue: `0.75..0.92` or insufficient margin
- Reject / cache negative: `< 0.75` or explicit LLM `same_recording=false`
  with no acceptable substitute

LLM model is configurable by role. Default Haiku-tier for a small candidate
list, optional Sonnet-tier escalation on low confidence. Model name,
prompt version, and structured result are stored in `match_cache.features`
for auditability.

## Auth / Onboarding

Service credentials live in `service_accounts.credentials_encrypted` via
ActiveRecord Encryption. Every service client exposes `validate!`,
`refresh!`, and `reauth_required?` uniformly.

**Spotify**
- Web: Authorization Code + PKCE through Rails OAuth callback endpoints.
- Local: rake task prints the auth URL and accepts the pasted callback
  code.
- Stored: refresh token, access token, expiry, scopes, external Spotify
  user id. Refreshed before sync if near expiry.

**YouTube Music**
- Rails delegates auth + API calls to `bin/ytm_helper.py`.
- The helper owns `ytmusicapi`'s credential bundle format; Rails stores
  the bundle encrypted and passes it to the helper on each command.
- Blast radius of `ytmusicapi` format changes stays inside the helper.

**Pandora**
- MVP (local and web): user logs in on their own browser, then exports
  the `X-AuthToken` + `X-CsrfToken` + relevant cookies via a guided
  process. A rake task imports and validates by calling
  `/api/v6/collections/getSortedPlaylists`.
- Later (web path): a companion browser extension that captures the
  token from the user's logged-in session and submits it to the API.
- **Not** planned: server-side stealth-browser login using user-supplied
  password. Trust, captcha, and detection problems are worse than the
  engineering convenience.

Auth status is per service. A user with expired Pandora auth should still
sync Spotify ↔ YTM; the run reports Pandora as skipped.

**Rename propagation** (playlist-level): last-writer-wins across services,
detected per run. If a remote name differs from `canonical_playlists.name`,
update canonical and push to the other services on the same run. Races
between services resolve by whichever sync run observes the update first.

**Liked tracks** map per-service:
- Spotify: `/me/tracks`
- YouTube Music: `rate_song(LIKE)` → "Your Likes"
- Pandora: "Thumbs Up" playlist (Premium only)
Service clients expose uniform `liked_tracks` / `add_to_liked` /
`remove_from_liked` (add-only in MVP) interfaces. The orchestrator treats
the `is_liked=true` canonical playlist like any other.

## Error Handling & Observability

- Per-user sync jobs are serialized; per-service failures are isolated.
- Auth failures mark only that `service_account` as `reauth_required`.
- Rate-limit responses sleep/retry with exponential backoff + jitter.
- Remote write failures are recorded per `sync_action` and retried next run.
- A failed source fetch never deletes or subtracts from canonical state.

Rate limiting: a lightweight per-service request wrapper from day one.
Start with conservative concurrency — one user sync at a time locally,
one request stream per service account, batched additions. Per-service
limits are configurable because Pandora and YTM behavior is less
predictable than Spotify.

Observability:
- Every run creates `sync_runs`, `sync_run_services`, and `sync_actions`.
- Structured JSON logs in prod, readable text locally.
- Summary counters: playlists fetched/created, tracks fetched, tracks
  added per service, matches auto-applied, matches sent to review,
  skipped tracks, auth failures.
- A future web UI can render `sync_runs` as an activity feed.

Safety controls:
- `dry_run` mode: compute and record planned actions, no remote writes.
- `max_additions_per_run` cap: prevents a bad mapping from adding
  thousands of tracks.
- Service clients expose capabilities (`supports_liked_tracks`,
  `supports_playlist_create`, `supports_batch_add`) so orchestration
  doesn't assume uniform behavior.

## Testing

- **Unit tests:** metadata normalization, cascade scoring, matcher tier
  outputs. Fixtures cover remaster, feat., live, cover, explicit/clean,
  duration-edge cases.
- **Service client contract tests:** WebMock/VCR cassettes for each
  Ruby client; JSON fixture exchange for `ytm_helper.py`.
- **Python helper tests:** independent pytest suite, stable JSON
  stdin/stdout protocol.
- **Orchestrator integration tests:** fake in-memory service clients;
  test union merge, playlist creation, partial failure, idempotency,
  additive-only behavior — no live credentials required.
- **Pandora tests:** captured/sanitized HAR-derived request/response
  fixtures. Live Pandora tests are opt-in via env var.
- **Smoke test:** disposable dev-account playlist; add 2–3 tracks; run
  sync twice; assert second run performs zero remote writes.

### Acceptance criteria for the first implementation

- Running sync twice with unchanged remote state produces zero remote
  writes on the second run.
- A new playlist on any one service is created on the other connected
  services.
- A new track in any mapped playlist is added to the other connected
  services when a confident mapping exists.
- Ambiguous matches are skipped and recorded for review, not guessed.
- One service failing auth does not block the others from syncing.

## Phasing

The spec is delivered in phases; each phase produces working, testable
software on its own and is the subject of a separate implementation plan.

1. **Phase 1 — Foundation.** Rails API skeleton, full data model,
   minimal `SpotifyClient` (auth + read only), rake tasks to authorize
   and list playlists. Goal: `rails song_sync:list_playlists[local,spotify]`
   prints the user's Spotify playlists and tracks.
2. **Phase 2 — Matching cascade (deterministic tiers) + canonicalization.**
   ISRC, normalized, and fuzzy matchers; canonical-state population from
   Spotify only.
3. **Phase 3 — Second service (YouTube Music) + first cross-service
   writes.** `ytm_helper.py`, `YtmClient`, two-service sync
   orchestrator, end-to-end Spotify ↔ YTM sync.
4. **Phase 4 — LLM matcher + match review queue.** Anthropic integration,
   review-queue CRUD, `match_cache` persistence of decisions including
   negatives.
5. **Phase 5 — Pandora.** `PandoraClient`, one-time token import rake
   task, full three-way sync.
6. **Phase 6 — Scheduling + observability polish.** solid_queue recurring
   tasks, `sync_run` summary formatting, structured logs, `dry_run` and
   `max_additions_per_run` controls surfaced through rake and config.

## Open Questions

None. The four product decisions (auto-substitute at high confidence,
last-writer-wins rename, dislikes out of scope, manual Pandora token
import) are confirmed.

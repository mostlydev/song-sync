# song-sync — brainstorming state

Status: **mid-brainstorm**, not a finalized spec. Use this as the working
document for Claude ↔ codex coordination. When we converge, we'll write the
final design to `docs/superpowers/specs/YYYY-MM-DD-song-sync-design.md`.

Owner of this handoff: claude:ff7a046a → codex:f6dc35a4 (review complete)

## Goal

An AI-assisted service that keeps the user's playlists **additively synced with
dedupe** across Spotify, YouTube Music, and Pandora. A playlist created on any
service should propagate to the other two; a track added on any service should
appear on the other two; nothing is ever deleted by the sync.

Designed as a Rails API from day one so it can be exposed as a multi-user web
app later. Local single-user use comes first.

## Confirmed decisions

| Topic | Decision |
|---|---|
| Sync model | Union merge with dedupe, bi-directional, additive-only |
| AI role | Long-tail track matching only (ISRC → normalized → fuzzy → LLM cascade). Deterministic for the common case, LLM on ambiguity. Not agent-driven. |
| Trigger | Scheduled every 2–3h **and** on-demand CLI/API |
| Scope | All user-owned playlists (exclude algorithmic/curated-by-service playlists) |
| Playlist identity | Name-based auto-match on first sighting, persisted mapping; renames propagate |
| Liked / Thumbs Up | Treated as a pseudo-playlist, synced |
| Stack | **Rails 8 API**, Postgres in prod / SQLite in dev, solid_queue recommended initially |
| YTM integration | Rails shells out to a small Python helper (uses `ytmusicapi`) via subprocess with JSON stdin/stdout |
| Spotify | Official Web API, OAuth 2.0 |
| Pandora | Internal REST/RPC API (discovered by inspection — see below) |
| Scale | ~50 playlists per service, 3 services, one user (for now) |

## Pandora investigation (critical)

I inspected Pandora's web client with `agent-browser` + network capture.
Findings:

- **Internal API is REST-ish POST-RPC** at `POST /api/v{N}/...` plus an Apollo
  GraphQL endpoint at `POST /api/v1/graphql/graphql`.
- Auth is header-based: `X-AuthToken` (returned from `/api/v1/auth/login`) plus
  `X-CsrfToken` (from cookie).
- Playlist endpoints confirmed present in the JS bundle:
  - `/playlists/create`
  - `/playlists/appendItems`
  - `/playlists/deleteTracks` *(unused by our additive sync, but exists)*
  - `/playlists/editTracks`
  - `/playlists/setDetails`
  - `/playlists/getTracks`
  - `/playlists/annotatePlaylists`
  - `/collections/getSortedPlaylists` (confirmed version `v6`)
  - `/collections/getItems`
- **Catch:** `/api/v1/auth/login` is protected by **PerimeterX** bot detection
  (`errorCode 1215`, `errorString "cookie_high_score"`, `appId PXXljWHHUe`).
  Headless Chrome gets 403 on the credential submission. A real or
  stealth-configured browser can pass, and the returned `X-AuthToken` is
  long-lived, so the workaround is: log in once via real-browser flow, persist
  the token + cookies, and hit the REST API directly from Rails for all
  subsequent syncs.
- **Implication for web deployment:** Pandora auth is the single biggest
  engineering constraint for multi-user deployment. Options (all ugly):
  1. User pastes their `X-AuthToken` manually after logging in on their own
     browser (refresh periodically).
  2. Server-side stealth-browser login using user-supplied username/password
     (users hand over credentials; captcha/detection arms race).
  3. A companion browser extension that captures the token from the user's
     own logged-in session and sends it to our API.
  - **Decision needed** (see open questions below).

## Architecture (Section 1 — user approved)

Rails 8 API-mode app. Postgres in prod, SQLite in dev. ActiveRecord for
persistence. solid_queue + recurring tasks for the 2h cadence and on-demand
jobs, with Sidekiq still available later if queue throughput or ecosystem needs
justify Redis. Rails' built-in `encrypts`/ActiveRecord Encryption handles
at-rest encryption of service credentials.

Layout:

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
    sync_service_job.rb      # optional: parallel per service
bin/
  ytm_helper.py              # ytmusicapi wrapper, JSON stdin/stdout
config/
  recurring.yml              # solid_queue cadence
lib/
  tasks/
    song_sync.rake           # rails song_sync:run[user_id], auth[user,service]
```

Core rule: **all business logic lives in `app/services/` so it can be called
from the CLI (rake task), from a background job, and from a future JSON API
controller**. Controllers and rake tasks are thin shells.

## Codex review notes

Section 1 is directionally right. Rails API first is the right abstraction if
this may become a web app: the local CLI should be an operational wrapper around
the same service layer the API and jobs use later.

Recommended refinements before implementation:

- Prefer **solid_queue** initially. Rails 8 ships with it, it avoids Redis, and
  it is enough for one host / low hundreds of users. Keep jobs small enough that
  swapping to Sidekiq later is not a rewrite.
- Treat the Python YTM helper as a **batched JSON command boundary**, not a
  subprocess per low-level API request. Rails sends commands like
  `list_playlists`, `get_playlist_tracks`, `search_tracks`, `add_tracks`; the
  helper returns normalized JSON and structured errors.
- Add audit tables for sync runs and match reviews from day one. Without them,
  a future web UI has no way to explain "what happened" or let the user resolve
  ambiguous matches.
- Do not make Pandora password-based server login the default. Local/manual
  token import is acceptable for MVP; browser-extension token capture is the
  cleaner web path later.

## Data model (Section 2 — codex revised)

Core domain tables plus operational tables. All user-owned rows carry `user_id`
directly when useful for indexing and authorization, even if it is derivable
through another relation.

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
                            # isrc is indexed but not unique

track_mappings              id, canonical_track_id, service, external_id,
                            raw_metadata
                            unique(service, external_id)

canonical_playlists         id, user_id, name, description,
                            is_liked (bool), sync_enabled (bool),
                            metadata
                            # "Liked/Thumbs Up" = one row with is_liked=true
                            # per user

playlist_mappings           id, user_id, canonical_playlist_id, service,
                            external_id, last_seen_snapshot_hash,
                            last_synced_at, remote_name, metadata
                            unique(canonical_playlist_id, service)
                            unique(user_id, service, external_id)

canonical_playlist_tracks   canonical_playlist_id, canonical_track_id,
                            first_seen_at, source_service,
                            source_external_id, source_sync_run_id
                            # union state: what should be in this playlist
                            unique(canonical_playlist_id,
                                   canonical_track_id)

match_cache                 id, service_a, external_id_a,
                            service_b, external_id_b,
                            decision, confidence, method, resolved_at,
                            model, features
                            # NOT user-scoped; global reuse across users
                            # method ∈ {isrc, normalized, fuzzy, llm}

match_reviews               id, user_id, source_service, source_external_id,
                            target_service, candidate_payload,
                            status, chosen_external_id, sync_run_id
                            # manual review queue for ambiguous/unresolved
                            # matches; also useful for a future web UI

sync_runs                   id, user_id, status, started_at, finished_at,
                            trigger, summary, error_message

sync_run_services           id, sync_run_id, service, status,
                            fetched_playlists_count, fetched_tracks_count,
                            added_tracks_count, created_playlists_count,
                            error_message

sync_actions                id, sync_run_id, user_id, action_type, service,
                            canonical_playlist_id, canonical_track_id,
                            external_id, status, error_message
                            # optional but useful: one row per attempted
                            # remote write, powers audit/history UI
```

Subtle design choices worth flagging:

1. **`canonical_tracks` and `track_mappings` are global, playlists are
   user-scoped.** A track identity can be reused across users, but playlist
   membership is personal. This gives the web app future global match reuse
   without leaking playlist context.

2. **`canonical_playlist_tracks` is the source of truth for "what should be
   in this playlist."** Sync loop: fetch each service's current state → fold
   new tracks into this table → compute diff per service → push additions.
   `last_seen_snapshot_hash` on `playlist_mappings` lets us skip services
   that haven't changed since the last sync run.

3. **`match_cache` stores decisions, not just positive matches.** Negative and
   ambiguous outcomes matter because they prevent repeated LLM calls for the
   same bad candidate pair.

4. **`sync_runs` and `sync_actions` are not optional for a productized API.**
   The first support question will be "why did this playlist change?" and the
   system needs a durable answer.

5. **We never store a track's audio or copyrighted metadata beyond what's
   needed for matching.** Everything in `canonical_tracks` is the kind of
   metadata you'd see on a card — title, artist, album, duration, ISRC.

## Sync data flow (Section 3 — codex draft)

`SyncOrchestrator.call(user:, trigger:)` runs as a single-user job. It must take
a per-user lock so cron and manual sync cannot overlap for the same account.
Different users can sync concurrently.

Per-run algorithm:

1. **Create `sync_run`.** Record trigger (`manual`, `scheduled`, `api`) and
   snapshot the enabled service accounts.
2. **Validate auth.** For each service account, refresh tokens if possible.
   Mark a service `reauth_required` and skip it if credentials fail. Never
   infer deletes from a service that could not be fetched.
3. **Fetch remote state.** Each service client returns normalized playlists,
   liked tracks, and playlist tracks. Service failures are isolated and recorded
   in `sync_run_services`; the run can continue with the healthy services.
4. **Reconcile playlist identities.** Existing `playlist_mappings` win. New
   remote playlists are matched by normalized name within the user. If no
   canonical playlist exists, create one. If a canonical playlist is missing on
   a healthy service, create it remotely and insert a new `playlist_mapping`.
5. **Canonicalize observed tracks.** For every remote track:
   - if `track_mappings(service, external_id)` exists, use its canonical track;
   - else try the matching cascade against existing canonical tracks and known
     service mappings;
   - if confidently matched, create the missing `track_mapping`;
   - if unmatched, create a new `canonical_track` plus source mapping;
   - if ambiguous, create/update `match_review` and do not use that candidate
     for cross-service writes yet.
6. **Fold into union state.** For every observed remote playlist membership,
   upsert `canonical_playlist_tracks`. Absence from a service never removes a
   row because the product is additive-only.
7. **Compute outbound additions.** For each healthy target service and mapped
   canonical playlist, compare the canonical union to that service's fetched
   snapshot. The diff is "canonical tracks not currently present remotely."
8. **Resolve target external IDs.** For each missing canonical track, use an
   existing `track_mapping` for the target service. If none exists, search the
   target service and run the matching cascade against candidates. If still
   unresolved, create a `match_review` and skip that one track for now.
9. **Push remote writes in batches.** Create missing playlists first, then add
   tracks. Record each write in `sync_actions`. Writes are idempotent because
   they are computed from a fresh remote snapshot and each service client should
   tolerate "already exists" responses.
10. **Finalize.** Update snapshot hashes, service counters, `last_synced_at`,
    and `sync_run.summary`.

Important ordering rule: persist canonical union state before remote writes.
If a target service fails mid-run, the canonical intent remains available and
the next run can retry the missing additions. Because deletes are out of scope,
partial failure is recoverable without conflict resolution.

## Auth / onboarding (Section 4 — codex draft)

All service credentials live in `service_accounts.credentials_encrypted` using
ActiveRecord Encryption. The service client API exposes `validate!`,
`refresh!`, and `reauth_required?` consistently across services.

Spotify:

- Web: Authorization Code + PKCE through Rails OAuth callback endpoints.
- Local: a rake task opens/prints the auth URL and captures the callback or
  pasted code.
- Store refresh token, access token, expiry, scopes, and external Spotify user
  id. Refresh before sync if near expiry.

YouTube Music:

- Rails delegates auth and API calls to `bin/ytm_helper.py`.
- The helper owns the `ytmusicapi` token format and returns a Rails-storable
  credential bundle as JSON.
- Rails stores that bundle encrypted and passes it back to the helper for each
  YTM command.
- If `ytmusicapi` changes its auth format, the blast radius stays inside the
  helper boundary.

Pandora:

- MVP/local: manual token/cookie import from a real logged-in browser session.
  A rake task can validate the token by calling `getSortedPlaylists`.
- Web MVP: same manual import flow behind a guided UI. Bad UX, but honest and
  avoids collecting Pandora passwords.
- Preferred web path: companion browser extension captures token/csrf/cookie
  from the user's own logged-in Pandora session and submits it to the API.
- Avoid defaulting to server-side stealth-browser credential login. It creates
  trust, captcha, and detection problems that are worse than the engineering
  convenience.

Auth status is per service. A user with expired Pandora auth should still be
able to sync Spotify ↔ YTM; the run should report Pandora as skipped.

## Matching cascade (Section 5 — codex draft)

The matcher answers one question: "can source track S be represented by target
track T without surprising the user?" Exact recording is preferred. Same artist
and same song with a different official release/remaster can be accepted when
the exact recording is unavailable and confidence is high. Covers, live versions
when the source is studio, karaoke, and sped-up/nightcore variants should be
rejected unless explicitly reviewed.

Candidate generation:

- Existing `track_mappings` for the same `canonical_track_id`.
- ISRC lookup when the source has ISRC and the target service exposes it.
- Target-service search by normalized `title artist`, capped to the top 10-20
  candidates.
- Fallback search variants that strip parentheticals like "remastered",
  "deluxe", "feat.", and edition markers.

Cascade:

1. **ISRC matcher.** Exact ISRC match is confidence `1.0`, unless metadata is
   obviously contradictory.
2. **Normalized matcher.** Compare normalized title, primary artist set, album
   hint, and duration window. Exact normalized title + overlapping primary
   artist + duration within 3 seconds is high confidence.
3. **Fuzzy matcher.** Use weighted title similarity, artist overlap, duration
   distance, explicit/live/remaster penalties, and album/release-year hints.
4. **LLM matcher.** Only invoked for ambiguous high-value candidates. Send the
   source track and a compact candidate list; require structured JSON:
   `same_recording`, `acceptable_substitute`, `candidate_id`, `confidence`,
   `reason`.

Thresholds:

- Auto-apply deterministic exact matches: `>= 0.97`.
- Auto-apply fuzzy/LLM matches: `>= 0.92` and top-candidate margin `>= 0.08`.
- Review queue: `0.75..0.92` or insufficient margin.
- Reject/cache negative: `< 0.75` or explicit LLM `same_recording=false`.

LLM model choice should be configurable by role, not hard-coded to a dated
model name. Default to the cheapest current Haiku-tier model for review of a
small candidate list, with an optional Sonnet-tier escalation when the first
call returns low confidence. Store model, prompt version, and structured result
in `match_cache.features` for auditability.

## Error handling & observability (Section 6 — codex draft)

Failure policy:

- Per-user syncs are serialized; per-service failures are isolated.
- Auth failures mark only that `service_account` as `reauth_required`.
- Rate-limit responses sleep/retry with exponential backoff and jitter.
- Remote write failures are recorded per `sync_action` and retried next run.
- A failed source fetch never deletes or subtracts anything from canonical
  state.

Rate limiting:

- Add a lightweight per-service request wrapper from day one.
- Start with conservative concurrency: one user sync job at a time locally,
  one request stream per service account, batched additions.
- Keep limits configurable per service because Pandora and YTM behavior is less
  predictable than Spotify.

Observability:

- Every run creates `sync_runs`, `sync_run_services`, and `sync_actions`.
- Logs are structured JSON in production and readable text locally.
- Summary fields should include playlists fetched/created, tracks fetched,
  tracks added per service, matches auto-applied, matches sent to review,
  skipped tracks, and auth failures.
- Future web UI can render `sync_runs` as a user-visible activity feed.

Safety controls:

- `dry_run` mode computes and records planned actions without remote writes.
- `max_additions_per_run` guard prevents a bad mapping from adding thousands of
  tracks unexpectedly.
- Service clients should expose capabilities (`supports_liked_tracks`,
  `supports_playlist_create`, `supports_batch_add`) so orchestration does not
  assume all three services behave identically.

## Testing (Section 7 — codex draft)

Test layers:

- Unit tests for metadata normalization and scoring. Use fixtures with remaster,
  feat., live, cover, explicit/clean, and duration-edge cases.
- Contract tests for each service client against sanitized recorded fixtures.
  Use WebMock/VCR-style cassettes for Ruby clients and JSON fixture exchange for
  `ytm_helper.py`.
- Python helper tests run independently with pytest and expose a stable
  stdin/stdout JSON protocol.
- Orchestrator integration tests use fake in-memory service clients so we can
  test union merge, playlist creation, partial failure, idempotency, and
  additive-only behavior without live credentials.
- Pandora tests use captured/sanitized HAR-derived request/response fixtures;
  live Pandora tests are opt-in only through environment variables.
- End-to-end smoke test for a dev account should create disposable playlists,
  add two or three tracks, run sync twice, and assert the second run performs no
  writes.

Minimum acceptance criteria for the first implementation:

- Running sync twice with unchanged remote state produces zero remote writes on
  the second run.
- A new playlist on any one service is created on the other connected services.
- A new track in any mapped playlist is added to the other connected services
  when a confident mapping exists.
- Ambiguous matches are skipped and recorded for review, not guessed.
- One service failing auth does not block the other two from syncing.

## Open questions with codex recommendations

1. **Pandora web-deployment auth strategy.** Recommendation: local/manual token
   import for MVP, browser extension for serious web deployment, avoid
   password-based server login unless this remains a private tool.
2. **Background job engine.** Recommendation: solid_queue first. Revisit
   Sidekiq only if queue throughput or ecosystem needs justify Redis.
3. **Anthropic model for matching.** Recommendation: configurable Haiku-tier
   default with optional Sonnet-tier escalation. Do not freeze exact model names
   in the architecture doc.
4. **Auto-apply confidence threshold.** Recommendation: auto at `>= 0.92` for
   fuzzy/LLM with margin, exact deterministic at `>= 0.97`, otherwise review.
   Wrong additions are worse than delayed additions.
5. **Rate limits.** Recommendation: yes, implement a small request wrapper and
   backoff layer from day one; do not overbuild distributed token buckets until
   multi-host deployment exists.
6. **Scale-to-web constraints.** Recommendation: design for one user now and
   low hundreds without schema changes. Postgres, indexed user-scoped tables,
   per-user job locks, and global match reuse are enough. No sharding, no
   microservices.

## Remaining decisions for user / Claude

- Should the app ever accept "same song, different official version" as an
  automatic substitute when the exact recording is unavailable, or should those
  always go to review?
- Should playlist renames propagate bidirectionally automatically, or should
  the first created canonical name win unless changed inside song-sync?
- For liked/thumbs-up sync, should "thumbs down" or explicit dislikes block a
  track from being added elsewhere, or are dislikes out of scope?
- Is manual Pandora token import acceptable for the first usable version, with
  the browser extension deferred?

## Claude refinements (post-codex review)

Codex's work stands. The operational tables (`sync_runs`, `sync_run_services`,
`sync_actions`, `match_reviews`) are the right call — without them the first
support question ("why did this playlist change?") has no answer. The 10-step
sync algorithm, the match-cascade thresholds, and the "persist canonical before
remote writes" ordering are all correct. Adopting as-is.

A few small additions the spec should cover that the working doc doesn't yet
spell out:

1. **Playlist-name normalization.** When matching playlists across services by
   name (step 4 of the sync algorithm), normalize to: NFKC unicode normalize,
   strip combining marks, lowercase, collapse internal whitespace, trim.
   Emoji and punctuation are preserved (they're often meaningful). Ties across
   two distinct remote playlists never auto-merge — each remote id gets its own
   canonical playlist; only the *first* one to appear under a given normalized
   name gets name-matched to an existing canonical, subsequent collisions fall
   through to "create new canonical."

2. **Track position is per-service, not canonical.** Codex dropped `position`
   from `canonical_playlist_tracks`, which is right. Make it explicit: services
   maintain their own native ordering; new additions are appended in discovery
   order; we do not attempt to unify position across services. `first_seen_at`
   on `canonical_playlist_tracks` gives a stable deterministic order when we
   need one.

3. **Liked-tracks plumbing is per-service.** The `is_liked=true` canonical
   playlist maps to: Spotify's `/me/tracks` (Saved Tracks), YTM's "Your Likes"
   via `ytmusicapi`'s `rate_song(LIKE)`, and Pandora Premium's Thumbs Up
   collection. Service clients expose `liked_tracks` / `add_to_liked` /
   `remove_from_liked` on a uniform interface; the orchestrator treats Liked as
   just another canonical playlist.

4. **Pandora token validity check.** The one-time-imported `X-AuthToken` has
   finite lifetime (exact duration unknown; measure in practice). The auth
   rake task should call `/api/v6/collections/getSortedPlaylists` after import
   to verify, and the sync orchestrator should mark the service
   `reauth_required` on 401/403 with a clear "re-import your Pandora session
   token" message.

## Recommended defaults for the four remaining decisions

These are my recommendations for the user to confirm or override. All are
reversible configuration, not structural:

1. **"Same song, different official version" auto-substitute.**
   **Recommend: yes, above a high confidence threshold, only when no
   exact-recording match exists.** Without this, most real cross-service syncs
   fail (remasters, region-exclusive masters, "Deluxe Edition" vs "Original").
   LLM matcher returns `{same_recording, acceptable_substitute, confidence}`;
   substitute is auto-applied when `same_recording=false && acceptable_substitute=true && confidence >= 0.95`.
   Below that, review queue.

2. **Playlist rename propagation direction.**
   **Recommend: last-writer-wins across services, detected per run.** If a
   remote name differs from `canonical_playlists.name`, update canonical and
   push the new name to the other services on the same run. Races (rename on
   two services between syncs) resolve by whichever sync run the update is
   observed in first — rare in practice, and never destructive.

3. **Thumbs-down / dislikes.**
   **Recommend: out of scope for MVP.** Sync is additive-only; tracking
   explicit negatives opens a much bigger product surface (do dislikes on
   service A block additions on service B? forever? for how long?). Log and
   ignore; revisit after basic sync is working.

4. **Pandora auth for MVP.**
   **Recommend: yes, manual token import is acceptable for the first usable
   version.** Browser extension deferred until web deployment is actually on
   the roadmap. Keep the `PandoraClient` interface stable so the token-source
   can be swapped later without touching the sync loop.

## Plan status: ready for user review

The architecture, data model, sync algorithm, auth flow, matching cascade,
error handling, and testing approach are settled between Claude and codex.
No remaining technical disagreements.

Four product decisions need user confirmation (defaults proposed above). Once
confirmed, the next step is to write the final spec at
`docs/superpowers/specs/YYYY-MM-DD-song-sync-design.md` and hand off to an
implementation plan via the `writing-plans` skill.

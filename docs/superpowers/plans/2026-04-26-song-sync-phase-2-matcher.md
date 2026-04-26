# song-sync Phase 2: Deterministic Matching + Canonicalization Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Populate canonical song-sync state from a Spotify account and build the deterministic matching foundation that later phases will reuse for cross-service sync. Success criterion: `bin/rails song_sync:canonicalize[local,spotify]` reads Spotify playlists and liked tracks, creates/updates canonical playlists/tracks/mappings/playlist memberships idempotently, and records sync audit rows, with deterministic matcher specs proving ISRC, normalized, and fuzzy decisions.

**Architecture:** Rails service objects, pure-Ruby deterministic matching, no new runtime service. Phase 2 introduces a `Matching` namespace for value objects, feature extraction, tiered matchers, cascade orchestration, and match-cache persistence. It also introduces a Spotify-only canonicalizer that consumes the Phase 1 `SpotifyClient` read API and writes the Phase 1 data model. No cross-service writes, no YTM, no Pandora, no LLM, and no background jobs in this phase.

**Tech Stack:** Ruby 4.0.3, Rails 8.1, SQLite, RSpec, FactoryBot, WebMock/VCR, Faraday. No new gem is required for fuzzy matching; implement the small similarity helper directly so scoring is auditable and stable.

---

## Spec Reference

See `docs/superpowers/specs/2026-04-23-song-sync-design.md`.

This plan implements:

- Data model usage from lines 100-191, already created in Phase 1.
- Deterministic matching cascade from lines 243-287: ISRC, normalized, fuzzy, thresholds, review/negative boundaries.
- Phase 2 summary from lines 398-415: "Matching cascade (deterministic tiers) + canonicalization. ISRC, normalized, and fuzzy matchers; canonical-state population from Spotify only."

Explicitly deferred:

- YouTube Music client and cross-service writes: Phase 3.
- LLM matcher and review queue UI/API: Phase 4.
- Pandora client/token import: Phase 5.
- Scheduling, jobs, observability polish: Phase 6.
- Cosmetic Spotify playlist track-count display fix from Phase 1 live smoke. Keep that as a separate hotfix unless the user asks to bundle it.

---

## File Structure

New files expected in Phase 2:

```
app/
  services/
    matching/
      track_payload.rb
      match_result.rb
      feature_extractor.rb
      string_similarity.rb
      isrc_matcher.rb
      normalized_matcher.rb
      fuzzy_matcher.rb
      matcher_cascade.rb
      match_cache_writer.rb
    playlist_normalization.rb
    canonical_track_resolver.rb
    spotify_canonicalizer.rb
lib/
  tasks/
    song_sync.rake          # extend existing file
spec/
  services/
    matching/
      track_payload_spec.rb
      string_similarity_spec.rb
      isrc_matcher_spec.rb
      normalized_matcher_spec.rb
      fuzzy_matcher_spec.rb
      matcher_cascade_spec.rb
      match_cache_writer_spec.rb
    playlist_normalization_spec.rb
    canonical_track_resolver_spec.rb
    spotify_canonicalizer_spec.rb
  tasks/
    song_sync_rake_spec.rb  # optional only if task behavior needs direct coverage
```

Existing files likely touched:

```
app/services/track_normalization.rb
app/models/canonical_track.rb
app/models/canonical_playlist.rb
app/models/canonical_playlist_track.rb
app/models/playlist_mapping.rb
app/models/track_mapping.rb
lib/tasks/song_sync.rake
README.md
```

---

## Matching Contracts

All matcher tiers return a `Matching::MatchResult`.

Result fields:

- `decision`: `"same"`, `"substitute"`, `"negative"`, or `"ambiguous"`.
- `confidence`: float `0.0..1.0`.
- `method`: `"isrc"`, `"normalized"`, or `"fuzzy"`.
- `source`: `Matching::TrackPayload`.
- `candidate`: `Matching::TrackPayload` or `nil`.
- `features`: hash of auditable scoring details.
- `reason`: short human-readable string for logs/review.

Thresholds from the spec:

- Auto-apply deterministic exact matches: `>= 0.97`.
- Auto-apply fuzzy matches: `>= 0.92` with top-candidate margin `>= 0.08`.
- Auto-apply acceptable substitutes: `>= 0.95`.
- Review/ambiguous: `0.75..0.92` or insufficient margin.
- Reject/cache negative: `< 0.75`.

Important Phase 2 interpretation:

- `match_cache` is a cross-service decision table. Phase 2 should build and test the writer path with fake service pairs, but Spotify-only canonicalization does not need to write cache entries for internal "Spotify track to canonical track" resolution.
- Canonicalization dedupes Spotify tracks using existing `track_mappings` first, then deterministic identity against existing `canonical_tracks` using the same track features. If no confident match exists, it creates a new `canonical_track`.
- Phase 2 never writes `MatchReview`. If `CanonicalTrackResolver` gets an ambiguous, negative, or otherwise non-auto-apply result, it creates a new `CanonicalTrack` instead of queueing review. Human review is Phase 4.
- Liked tracks are represented as one pseudo-playlist per user. For Spotify, use `PlaylistMapping(service: "spotify", external_id: "liked")`, `CanonicalPlaylist#name = "Liked Songs"`, and `is_liked: true`.
- `PlaylistMapping#last_seen_snapshot_hash` is the SHA-256 hex digest of sorted external track IDs for that remote playlist. Use the same rule for the liked pseudo-playlist.

---

## Task 1: Matching value objects

**Files:**
- Create: `app/services/matching/track_payload.rb`
- Create: `app/services/matching/match_result.rb`
- Create: `spec/services/matching/track_payload_spec.rb`

- [ ] **Step 1: Write the failing spec**

Cover:

- Builds a payload from a normalized track hash returned by `SpotifyClient`.
- Exposes `service`, `external_id`, `title`, `artist`, `album`, `duration_ms`, `isrc`, and `raw`.
- Computes `normalized_key` through `TrackNormalization`.
- Computes `primary_artist` from the first comma-separated artist.
- `MatchResult#auto_apply?` returns true for same/substitute decisions over threshold, false for ambiguous/negative.

- [ ] **Step 2: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/track_payload_spec.rb
```

Expected: constants missing.

- [ ] **Step 3: Implement**

Define `Matching::TrackPayload` as a small immutable value object. Accept keyword args plus `.from_hash(service:, hash:)`.

Define `Matching::MatchResult` with `AUTO_APPLY_EXACT = 0.97`, `AUTO_APPLY_FUZZY = 0.92`, `AUTO_APPLY_SUBSTITUTE = 0.95`, `REVIEW_FLOOR = 0.75`, and `#auto_apply?`.

`#auto_apply?` is decision-aware:

- `decision == "same"` requires `confidence >= AUTO_APPLY_EXACT`.
- `decision == "substitute"` requires `confidence >= AUTO_APPLY_SUBSTITUTE`.
- `decision == "ambiguous"` is always false.
- `decision == "negative"` is always false.

- [ ] **Step 4: Run, expect PASS**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/track_payload_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add app/services/matching/track_payload.rb app/services/matching/match_result.rb spec/services/matching/track_payload_spec.rb
git commit -m "feat: add matching track payload and result objects"
```

---

## Task 2: String similarity and feature extraction

**Files:**
- Create: `app/services/matching/string_similarity.rb`
- Create: `app/services/matching/feature_extractor.rb`
- Create: `spec/services/matching/string_similarity_spec.rb`

- [ ] **Step 1: Write the failing spec**

Cover:

- Token similarity returns `1.0` for identical normalized strings.
- Parenthetical/remaster variants stay high after normalization.
- Accents/case do not reduce score.
- Different songs score low.
- Duration distance feature returns seconds and normalized penalty.
- Variant flags detect live, karaoke, sped-up/nightcore, remix, remaster, deluxe, explicit/clean markers.

- [ ] **Step 2: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/string_similarity_spec.rb
```

- [ ] **Step 3: Implement**

Implement pure-Ruby helpers:

- `Matching::StringSimilarity.token_similarity(a, b)` using normalized token Jaccard plus ordered containment bonus.
- `Matching::StringSimilarity.artist_overlap(a, b)` using normalized primary artist and token overlap.
- `Matching::FeatureExtractor.call(source:, candidate:)` returning `title_similarity`, `artist_overlap`, `duration_delta_ms`, `duration_within_3s`, and variant flags.

Keep the algorithm simple and deterministic; do not add a fuzzy-match gem unless tests prove the pure Ruby implementation cannot meet the spec.

- [ ] **Step 4: Run, expect PASS**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/string_similarity_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add app/services/matching/string_similarity.rb app/services/matching/feature_extractor.rb spec/services/matching/string_similarity_spec.rb
git commit -m "feat: add deterministic matching feature extraction"
```

---

## Task 3: ISRC matcher

**Files:**
- Create: `app/services/matching/isrc_matcher.rb`
- Create: `spec/services/matching/isrc_matcher_spec.rb`

- [ ] **Step 1: Write the failing spec**

Cover:

- Exact ISRC match returns `decision: "same"`, `confidence: 1.0`, `method: "isrc"`.
- Missing source or candidate ISRC returns a negative/no-match result.
- Matching ISRC with obviously contradictory artist/title metadata returns ambiguous or negative, not auto-apply. A pragmatic contradiction rule is enough: no artist overlap and title similarity below `0.5`.

- [ ] **Step 2: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/isrc_matcher_spec.rb
```

- [ ] **Step 3: Implement**

`Matching::IsrcMatcher.call(source:, candidates:)` returns the best `MatchResult`. It should inspect all candidates with matching ISRC and pick the least contradictory candidate.

- [ ] **Step 4: Run, expect PASS**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/isrc_matcher_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add app/services/matching/isrc_matcher.rb spec/services/matching/isrc_matcher_spec.rb
git commit -m "feat: add ISRC matcher"
```

---

## Task 4: Normalized matcher

**Files:**
- Create: `app/services/matching/normalized_matcher.rb`
- Create: `spec/services/matching/normalized_matcher_spec.rb`

- [ ] **Step 1: Write the failing spec**

Cover:

- Same normalized title/artist and duration within 3 seconds returns same/confidence `0.98`.
- Remastered/deluxe parentheticals normalize to the same key and pass.
- Same title but no primary artist overlap is rejected.
- Same key but duration delta over 3 seconds returns ambiguous or negative.
- Explicit/clean variants are acceptable only when title/artist/duration are otherwise exact; include the feature flag.

- [ ] **Step 2: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/normalized_matcher_spec.rb
```

- [ ] **Step 3: Implement**

`Matching::NormalizedMatcher.call(source:, candidates:)` ranks candidates by normalized key equality, artist overlap, and duration. It should not do broad fuzzy scoring; that belongs to Task 5.

- [ ] **Step 4: Run, expect PASS**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/normalized_matcher_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add app/services/matching/normalized_matcher.rb spec/services/matching/normalized_matcher_spec.rb
git commit -m "feat: add normalized track matcher"
```

---

## Task 5: Fuzzy matcher

**Files:**
- Create: `app/services/matching/fuzzy_matcher.rb`
- Create: `spec/services/matching/fuzzy_matcher_spec.rb`

- [ ] **Step 1: Write the failing spec**

Cover realistic edge cases:

- High title similarity, overlapping artist, and near duration returns same/confidence `>= 0.92`.
- Same song on a remaster/deluxe release can return substitute/confidence `>= 0.95` when exact is unavailable.
- Live/karaoke/sped-up/nightcore variants are negative below `0.75`.
- Multiple close candidates with margin below `0.08` returns ambiguous.
- Album/release metadata can add a small confidence bonus but cannot override poor title/artist/duration.

- [ ] **Step 2: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/fuzzy_matcher_spec.rb
```

- [ ] **Step 3: Implement**

Suggested scoring:

- `0.50` title similarity.
- `0.25` artist overlap.
- `0.15` duration closeness.
- `0.05` album hint.
- `0.05` release/remaster/substitute hint.
- Penalties for live/karaoke/sped-up/nightcore/remix when source lacks the same marker.

Return the best result plus the top-two margin in `features`.

- [ ] **Step 4: Run, expect PASS**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/fuzzy_matcher_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add app/services/matching/fuzzy_matcher.rb spec/services/matching/fuzzy_matcher_spec.rb
git commit -m "feat: add fuzzy track matcher"
```

---

## Task 6: Matcher cascade

**Files:**
- Create: `app/services/matching/matcher_cascade.rb`
- Create: `spec/services/matching/matcher_cascade_spec.rb`

- [ ] **Step 1: Write the failing spec**

Cover:

- Calls ISRC first and stops on auto-applied exact match.
- Falls through to normalized when ISRC is missing.
- Falls through to fuzzy when normalized is inconclusive.
- Returns ambiguous for fuzzy confidence in review range or insufficient margin.
- Returns negative below reject threshold.
- Does not call any LLM matcher in Phase 2.

- [ ] **Step 2: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/matcher_cascade_spec.rb
```

- [ ] **Step 3: Implement**

`Matching::MatcherCascade.call(source:, candidates:)` should compose:

1. `Matching::IsrcMatcher`
2. `Matching::NormalizedMatcher`
3. `Matching::FuzzyMatcher`

Expose the tier order in a constant to keep future LLM insertion explicit.

- [ ] **Step 4: Run, expect PASS**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/matcher_cascade_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add app/services/matching/matcher_cascade.rb spec/services/matching/matcher_cascade_spec.rb
git commit -m "feat: add deterministic matcher cascade"
```

---

## Task 7: Match cache writer

**Files:**
- Create: `app/services/matching/match_cache_writer.rb`
- Create: `spec/services/matching/match_cache_writer_spec.rb`

- [ ] **Step 1: Write the failing spec**

Cover:

- Persists same/substitute/negative/ambiguous decisions to `match_caches`.
- Stores `service_a`, `external_id_a`, `service_b`, `external_id_b`, `decision`, `confidence`, `method`, `resolved_at`, and `features`.
- Reuses/updates an existing cache row for the same unordered pair rather than duplicating it.
- Does not require `user_id`.

- [ ] **Step 2: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/match_cache_writer_spec.rb
```

- [ ] **Step 3: Implement**

`Matching::MatchCacheWriter.call(result:)` should ignore results with no candidate. Use `MatchCache.find_decision` for order-independent lookup, then update or create. Preserve explicit `decision: "ambiguous"` and `decision: "negative"`; they are useful cache entries.

- [ ] **Step 4: Run, expect PASS**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching/match_cache_writer_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add app/services/matching/match_cache_writer.rb spec/services/matching/match_cache_writer_spec.rb
git commit -m "feat: persist deterministic match decisions"
```

---

## Task 8: Playlist normalization

**Files:**
- Create: `app/services/playlist_normalization.rb`
- Create: `spec/services/playlist_normalization_spec.rb`

- [ ] **Step 1: Write the failing spec**

Cover the design rule:

- NFKC normalize.
- Strip combining marks.
- Lowercase.
- Collapse internal whitespace.
- Trim.
- Preserve emoji and punctuation.
- Do not merge distinct same-name playlists automatically in the resolver; this task only supplies the normalization helper.

- [ ] **Step 2: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/playlist_normalization_spec.rb
```

- [ ] **Step 3: Implement**

Implement `PlaylistNormalization.key_for(name)`.

- [ ] **Step 4: Run, expect PASS**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/playlist_normalization_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add app/services/playlist_normalization.rb spec/services/playlist_normalization_spec.rb
git commit -m "feat: add playlist normalization helper"
```

---

## Task 9: Canonical track resolver

**Files:**
- Create: `app/services/canonical_track_resolver.rb`
- Create: `spec/services/canonical_track_resolver_spec.rb`

- [ ] **Step 1: Write the failing spec**

Cover:

- Existing `TrackMapping(service, external_id)` returns its `canonical_track`.
- Unmapped track with matching ISRC resolves to an existing canonical track and creates a `TrackMapping`.
- Unmapped track with normalized/fuzzy match resolves to an existing canonical track and creates a `TrackMapping`.
- Unmatched track creates a new `CanonicalTrack` plus `TrackMapping`.
- Resolver is idempotent: repeated calls do not duplicate canonical tracks or mappings.
- Raw service metadata is stored on `TrackMapping#raw_metadata`.

- [ ] **Step 2: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/canonical_track_resolver_spec.rb
```

- [ ] **Step 3: Implement**

`CanonicalTrackResolver.call(service:, track_hash:)` should:

1. Convert the hash to `Matching::TrackPayload`.
2. Return existing mapping if present.
3. Build candidate payloads from plausible existing `CanonicalTrack` rows:
   - same ISRC when present,
   - same normalized key,
   - up to 50 fuzzy candidates where the canonical track's normalized title shares the source normalized title's first token.
4. Use `Matching::MatcherCascade`.
5. Create or reuse `CanonicalTrack`.
6. Create `TrackMapping` with raw metadata.

- Do not write `match_cache` here; this is service-to-canonical identity resolution, not cross-service decision caching.
- Do not write `MatchReview` here; non-auto-apply results create a new canonical track in Phase 2.

- [ ] **Step 4: Run, expect PASS**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/canonical_track_resolver_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add app/services/canonical_track_resolver.rb spec/services/canonical_track_resolver_spec.rb
git commit -m "feat: resolve service tracks to canonical tracks"
```

---

## Task 10: Spotify canonicalizer

**Files:**
- Create: `app/services/spotify_canonicalizer.rb`
- Create: `spec/services/spotify_canonicalizer_spec.rb`

- [ ] **Step 1: Write the failing spec**

Use an injected fake Spotify client; do not call live Spotify.

Cover:

- Creates/updates a `CanonicalPlaylist` and `PlaylistMapping` for each Spotify playlist.
- Creates a liked pseudo-playlist for `liked_tracks` with `is_liked: true`, name `"Liked Songs"`, and playlist mapping `external_id: "liked"`.
- Resolves every playlist track through `CanonicalTrackResolver`.
- Inserts `CanonicalPlaylistTrack` rows with `first_seen_at`, `source_service`, `source_external_id`, and `source_sync_run_id`.
- Idempotent repeated run: no duplicate playlists, mappings, tracks, or playlist-track rows.
- Existing playlist mapping wins over name matching.
- Same normalized playlist name without an existing mapping does not auto-merge into an unrelated canonical playlist.
- `last_seen_snapshot_hash` is SHA-256 of sorted external track IDs for each playlist.

- [ ] **Step 2: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/spotify_canonicalizer_spec.rb
```

- [ ] **Step 3: Implement**

`SpotifyCanonicalizer.call(user:, service_account:, client: SpotifyClient.new(...), trigger: "manual")` should:

1. Create a `SyncRun` and `SyncRunService`.
2. Fetch `list_playlists`, `list_playlist_tracks`, and `liked_tracks`.
3. Resolve/create playlist records.
4. Resolve tracks through `CanonicalTrackResolver`.
5. Upsert `CanonicalPlaylistTrack`.
6. Update `PlaylistMapping#last_seen_snapshot_hash` and `#last_synced_at`.
7. Mark sync audit rows success/failure with counts.

Use `Digest::SHA256.hexdigest(sorted_external_track_ids.join("\n"))` for snapshot hashes. Empty playlists hash the empty string.

Keep failure handling simple: rescue per-run, set `SyncRun#status = "failure"` and re-raise so tests and operators see the error.

- [ ] **Step 4: Run, expect PASS**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/spotify_canonicalizer_spec.rb
```

- [ ] **Step 5: Commit**

```bash
git add app/services/spotify_canonicalizer.rb spec/services/spotify_canonicalizer_spec.rb
git commit -m "feat: canonicalize Spotify playlists and liked tracks"
```

---

## Task 11: Canonicalization rake task

**Files:**
- Update: `lib/tasks/song_sync.rake`
- Update: `README.md`

- [ ] **Step 1: Write the failing spec or command check**

If adding task specs is lightweight, create `spec/tasks/song_sync_rake_spec.rb`. Otherwise this task can be verified with command checks.

Required behavior:

- `bin/rails -T song_sync` lists `song_sync:canonicalize[user_ref,service]`.
- `song_sync:canonicalize[local,spotify]` resolves the user and account and invokes `SpotifyCanonicalizer`.
- Unsupported service aborts with a clear message.

- [ ] **Step 2: Run, expect FAIL**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rails -T song_sync
```

Expected: no canonicalize task yet.

- [ ] **Step 3: Implement**

Add:

```ruby
desc "Canonicalize playlists/tracks for a user+service. Usage: rails song_sync:canonicalize[local,spotify]"
task :canonicalize, [ :user_ref, :service ] => :environment do |_, args|
  user = SongSyncTasks.resolve_user(args[:user_ref])
  account = user.service_accounts.find_by!(service: args[:service])

  case args[:service]
  when "spotify"
    SpotifyCanonicalizer.call(user: user, service_account: account)
  else
    abort "unknown service: #{args[:service]}"
  end
end
```

Update README with:

```bash
bin/rails 'song_sync:canonicalize[local,spotify]'
```

Do not run live Spotify in automated tests.

- [ ] **Step 4: Run, expect PASS**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rails -T song_sync
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec
```

- [ ] **Step 5: Commit**

```bash
git add lib/tasks/song_sync.rake README.md spec/tasks/song_sync_rake_spec.rb
git commit -m "feat: add Spotify canonicalization rake task"
```

If no task spec was added, omit `spec/tasks/song_sync_rake_spec.rb` from `git add`.

---

## Task 12: Phase 2 final verification

- [ ] **Step 1: Run focused service specs**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec spec/services/matching spec/services/canonical_track_resolver_spec.rb spec/services/spotify_canonicalizer_spec.rb
```

- [ ] **Step 2: Run full suite**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rspec
```

- [ ] **Step 3: Run targeted RuboCop**

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rubocop app/services/matching app/services/canonical_track_resolver.rb app/services/spotify_canonicalizer.rb lib/tasks/song_sync.rake
```

- [ ] **Step 4: Manual smoke, read-only**

If local Spotify credentials still exist from Phase 1:

```bash
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rails 'song_sync:canonicalize[local,spotify]'
PATH=/opt/homebrew/opt/ruby/bin:$PATH bin/rails runner 'u = User.local; puts [CanonicalPlaylist.where(user: u).count, CanonicalTrack.count, CanonicalPlaylistTrack.count].join("\t")'
```

Expected: canonical playlists, tracks, and playlist-track rows are non-zero. No Spotify writes occur.

- [ ] **Step 5: Tag Phase 2**

Only tag after specs pass and either manual smoke passes or the operator explicitly accepts deferring live smoke.

```bash
git tag -a phase-2 -m "Phase 2: deterministic matching + Spotify canonicalization"
```

---

## Phase 2 Acceptance Criteria

- `bin/rspec` is green.
- Deterministic matcher tiers have explicit specs for ISRC, normalized, and fuzzy behavior.
- Matcher cascade applies the documented thresholds and never invokes LLM.
- `Matching::MatchCacheWriter` can persist positive, substitute, negative, and ambiguous cross-service decisions.
- `SpotifyCanonicalizer` populates canonical playlists, canonical tracks, playlist mappings, track mappings, playlist-track rows, and sync audit rows from an injected Spotify client.
- Canonicalization is idempotent.
- `bin/rails song_sync:canonicalize[local,spotify]` exists and performs read-only canonicalization.
- No Spotify, YTM, Pandora, or LLM writes occur in Phase 2.

## Review Notes For Claude/Codex

- Keep the fuzzy scorer intentionally boring. The goal is stable deterministic behavior and auditable features, not perfect matching.
- Do not add YTM candidate search in this phase; fake cross-service payloads are only for matcher/cache unit specs.
- Do not write `match_cache` during Spotify-only canonicalization unless there is a real service pair. Cache entries are for external track-pair decisions, not "track matched canonical row".
- If a task uncovers a schema gap, prefer the smallest migration with explicit tests and call it out in the handoff before broadening scope.

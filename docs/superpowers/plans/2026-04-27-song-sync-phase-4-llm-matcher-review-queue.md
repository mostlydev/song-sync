# song-sync Phase 4: LLM Matcher + Review Queue Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add an Anthropic-backed LLM matcher tier and a small operator-facing review queue so ambiguous cross-service matches get resolved (auto, by Claude, or by the operator) instead of silently piling up. Success criterion: an integration test runs the orchestrator against a fake Spotify+YTM with one ambiguous candidate set; a stubbed LLM returns `acceptable_substitute=true` with high confidence; the resolver auto-applies the substitute and writes a `track_mapping`. A second run hits `match_cache` (positive pair-level row) and does **not** call the LLM, even when no `track_mapping` exists for that exact candidate.

**Architecture:**
- `AnthropicClient` (Ruby, Faraday) is a thin wrapper around the `/v1/messages` endpoint, used by `LlmMatcher` only. We do not import the official `anthropic` gem in Phase 4 — see Decision 1.
- `LlmMatcher` is a service object with the same shape as the deterministic matcher tiers (`call(source:, candidates:)` → `Matching::MatchResult`). It builds a compact prompt (with explicit length-truncation per field), posts via `AnthropicClient`, parses the structured tool-use response, and returns a `MatchResult` with `method: "llm"`. It does **not** persist anything itself; persistence is owned by the resolver.
- `Matching::CandidateRanker` is a new shared module used by both `FuzzyMatcher` (existing scoring) and `LlmMatcher` (top-N selection). Single source of truth for "which candidates are most plausible right now" — see Decision 13.
- `CrossServiceMatchResolver` invokes `LlmMatcher` *after* `Matching::MatcherCascade` returns a non-auto-apply result, **and only if no fresh positive `match_cache` row covers the cascade-winner pair**. Cache lookup (positives + negatives) happens before any cascade-then-LLM work.
- `MatchReview` gains a `decision_features` JSON column (audit) and the existing `candidate_payload` is reshaped to a **plural** schema (source + all candidates + recommended_candidate_id) so the operator's `resolve[id, chosen_external_id]` rake task can validate against the actual candidate list.
- A new `LlmBudget` value object (per-(sync_run, target_service) counter) caps how many LLM calls a single sync may make. Excess goes to review queue with `decision_features.skipped_reason = "budget_exhausted"`.
- Operator surface is rake tasks under `song_sync:review:*`: list, show, resolve, reject. Web UI is explicitly deferred to Phase 6.

**Tech Stack:** Ruby 4.0.3, Rails 8.1, SQLite, RSpec, FactoryBot, WebMock, Faraday. Anthropic Messages API; `ANTHROPIC_API_KEY` env var; default model `claude-haiku-4-5-20251001`.

---

## Spec Reference

See `docs/superpowers/specs/2026-04-23-song-sync-design.md`.

This plan implements:

- Matching cascade tier 4 (lines 271–273) and the structured response shape `{same_recording, acceptable_substitute, candidate_id, confidence, reason}`.
- Threshold lines 277–282 (auto-apply LLM `>= 0.92`; substitute `>= 0.95`; review `0.75..0.92`; reject `< 0.75` or explicit `same_recording=false`). The "top-candidate margin `>= 0.08`" applies to deterministic fuzzy only — see Decision 12.
- LLM model configuration (lines 284–287) — model name, prompt version, **prompt_hash**, and structured result stored in `match_cache.features` for auditability.
- `match_cache` use as the negative + positive memory across users (lines 138–144, 174–176). Phase 4 makes the resolver *consume* positive rows, not just write them.
- Phase 4 scope per lines 408–410: Anthropic integration, review-queue CRUD, `match_cache` persistence including negatives.

Explicitly deferred:

- Web UI for the review queue → Phase 6.
- Sonnet escalation on low Haiku confidence → Phase 6 polish; the `model:` parameter exists from day one but only Haiku is wired by default.
- Background-job execution of the LLM call → Phase 6 (`solid_queue`). Phase 4 invokes synchronously inside the resolver.
- `--force` resolve flag for off-list `chosen_external_id` → Phase 6.
- Pandora and three-way matching → Phase 5.
- LLM-driven *playlist name* matching (still Phase 3's `match_canonical_by_name`).

---

## Cross-Cutting Decisions

These are pinned upfront so reviewers can argue them once instead of per-task. **If a reviewer disagrees, push back here, not inside an individual task.**

### 1. AnthropicClient is a thin Faraday wrapper, not the `anthropic` gem.

**Position:** build a ~50 LOC `AnthropicClient` on top of Faraday.

**Why:** We need exactly one endpoint (`POST /v1/messages`) with one feature (tool use for structured output). Our error semantics must align with `SpotifyClient::ApiError` (status, body, retry-on-5xx). The official gem brings broader surface (streaming, batching, beta features) we don't use, plus a maintenance treadmill of pinning versions across releases. Faraday is already a project dep; adding a Faraday-based client is cheap, keeps WebMock stubbing trivial, and keeps the client class shape uniform with the rest of the codebase.

**Reversibility:** If we outgrow the wrapper (streaming, prompt caching, batching), swap to the gem in Phase 6.

### 2. LLM is invoked by `CrossServiceMatchResolver`, not as a tier inside `MatcherCascade::TIER_ORDER`.

**Position:** Resolver owns the LLM call.

**Why:** The LLM call is stateful (per-run budget, per-pair cache lookup, prompt-hash provenance). The cascade is currently pure-deterministic and trivially testable. Pulling stateful concerns into it would leak resolver-level concerns into matcher-level code. Cache check → LLM call → cache write is one transactional unit at the pair level, which is a resolver concern. Test isolation: `Matching::MatcherCascade` keeps its current contract.

**Reversibility:** Easy. The hook is `LlmMatcher.call(source:, candidates:)`; if we later move it into the cascade, the matcher class moves; the resolver call site becomes a no-op.

### 3. Default model is Haiku-only. No Sonnet escalation in Phase 4.

**Position:** `claude-haiku-4-5-20251001` for every LLM call. `model:` is a parameter on `AnthropicClient` and `LlmMatcher` but the default is fixed.

**Why:** Sonnet escalation doubles complexity (two-pass logic, two prompt versions, escalation policy) for a marginal accuracy gain on tracks we're already routing to review when Haiku is uncertain. Ship Haiku-only, measure, then decide.

### 4. Per-(sync_run, target_service) LLM budget is hard-capped at 50 calls (env-overridable).

**Position:** `LlmBudget.new(max: ENV.fetch("MAX_LLM_CALLS_PER_SYNC", 50).to_i)` per (sync_run, target_service) pair. Calls beyond the cap skip LLM and route the candidate set to the review queue with `decision_features.skipped_reason = "budget_exhausted"`.

**Why:** A user with 5,000 ambiguous tracks would otherwise generate 5,000 LLM calls per run. 50 is enough for the realistic ambiguous-candidate pool in normal sync runs; if a user really has a backlog, manual review is the correct answer for the long tail.

### 5. Cache TTLs match Phase 3, AND the resolver consumes both positive and ambiguous cache rows — but with strict semantics.

**Position:**
- Existing `MatchCache` semantics carry through. LLM positives (`same`, `substitute` at auto-apply confidence) are cached with their actual decision; LLM negatives are filtered by `NEGATIVE_FRESHNESS = 30.days`; LLM review-tier verdicts (substitute below 0.95, same below 0.92, or weak confidence) are cached with **`decision: "ambiguous"`** regardless of the LLM's `same_recording`/`acceptable_substitute` flags. The flags themselves stay in `features.llm_response` for audit.
- The resolver consumes cache rows on entry, with two distinct short-circuit paths:
  1. **Positive cache** (`decision IN ("same", "substitute")`): if a fresh row exists for any `(canonical, target_service, *)` pair, treat it as auto-apply. If a `TrackMapping(canonical, service)` already exists, return it; else materialize one from the cached `external_id_b`. **This path can only fire on rows whose decision was auto-apply at write time.**
  2. **Ambiguous cache** (`decision: "ambiguous"`): if a fresh row exists for any `(canonical, target_service, *)` pair, upsert/touch the corresponding `MatchReview` row and return `Result(reason: :review)`. **Never** materialize a `TrackMapping` here. **Never** call Anthropic.
- Cache key is the existing pair (service_a, external_id_a, service_b, external_id_b).
- `match_cache.features` carries `{model, prompt_version, prompt_hash, llm_response: {...}}`.

**Why:** Codex caught this — without separating positive from ambiguous, a review-tier substitute at 0.81 gets auto-applied on next run by the cache lookup. The decision in the cache row must encode auto-applicability. Caching review-tier verdicts as `ambiguous` is semantically correct (the LLM IS uncertain) and prevents the safety violation while still avoiding the LLM cost on rerun.

### 6. `MatchReview` gets one new column: `decision_features` (JSON).

**Position:** add column via a migration. Schema: `{cascade: {method, confidence, decision}, llm: {model, prompt_version, prompt_hash, response, latency_ms}, skipped_reason: string|null}`.

**Why:** `candidate_payload` is about the candidates (now plural — see Decision 11). Audit data is a different concern. Squeezing audit into `candidate_payload` mixes them.

### 7. Operator surface is rake-only in Phase 4.

**Position:** four tasks: `song_sync:review:list[user_ref]`, `song_sync:review:show[id]`, `song_sync:review:resolve[id,chosen_external_id]`, `song_sync:review:reject[id]`.

**Why:** Current operator surface is rake-driven. Web UI without auth is unsafe; with auth it's Phase 6 territory.

### 8. Resolve uses pessimistic lock + explicit Conflict detection + transactional double-write.

**Position:** within `review.with_lock { ... }`:
1. `MatchReview.update!(status: "resolved", chosen_external_id: ...)`
2. `chosen_external_id` is validated against the plural `candidate_payload.candidates`. Reject with `ReviewQueue::Resolver::InvalidCandidate` if absent.
3. Detect `ReviewQueue::Resolver::Conflict` if `TrackMapping.find_by(service: target_service, external_id: chosen_external_id)` already exists for a *different* `canonical_track_id`. Do not silently overwrite.
4. `TrackMapping.find_or_create_by!(canonical_track:, service:, external_id:)` (no-op if same canonical re-resolves).
5. `MatchCacheWriter.call(...)` for the (canonical, target, candidate) pair with `decision: "same"`, `method: "manual"`, `confidence: 1.0`.

`MatchCache::METHODS` is extended to include `"manual"` (Decision 8 implementation note).

**Why:** TrackMapping makes the next sync run *use* the mapping. The cache row makes the matcher short-circuit if it ever revisits the pair (reviews on related canonicals, future cross-service rename merging). Pessimistic lock prevents resolve+sync racing on the same review row. Explicit Conflict beats raw `ActiveRecord::RecordNotUnique` bubbling up.

### 9. Reject writes a `match_cache` negative — for the operator-confirmed pair only.

**Position:** rejecting one review writes a 30-day negative for the (canonical, target_service, top_candidate) tuple. It does **not** poison the source canonical or the candidate globally. `MatchCacheWriter.call(...)` with `method: "manual"`, `decision: "negative"`.

### 10. Prompt versioning: code-pinned `LlmMatcher::PROMPT_VERSION = "v1"`. Cache rows include `prompt_hash`.

**Position:**
- Bumping `PROMPT_VERSION` does not auto-invalidate older cache rows.
- `prompt_hash` (SHA256 of system + user content) is stored in `match_cache.features` so we have true provenance. If we ever need a forced invalidation, "drop method='llm' rows where features->>'prompt_hash' != X" is a one-liner.

**Why:** Auto-invalidation is a large hammer. `prompt_hash` is 64 hex chars and gives us the exit door without rebilling on every prompt tweak. (Reversing my earlier open-question position; codex correctly pushed back.)

### 11. `MatchReview.candidate_payload` is plural.

**Position:** Phase 4 reshapes the existing `candidate_payload` to:

```json
{
  "source": {"service": "...", "external_id": "...", "title": "...", ...},
  "candidates": [
    {"external_id": "...", "title": "...", "artist": "...", ...},
    ...
  ],
  "recommended_candidate_id": "...",
  "method": "llm" | "fuzzy" | ...,
  "confidence": 0.81
}
```

The Phase 3 resolver code that currently writes a singular `{candidate, confidence, method, features}` shape is updated to the plural shape (Task 6). No real operator data exists yet; existing test fixtures get rewritten in the same task.

**Why:** Plural is what the operator needs to make `resolve[id, chosen_external_id]` work — the operator must be able to pick from the actual list the matcher saw. Singular makes strict validation impossible.

### 12. LLM auto-apply thresholds extend `MatchResult#auto_apply?`.

**Position:** Today `auto_apply?` evaluates `same` decisions at `AUTO_APPLY_FUZZY` (0.92) only when method == "fuzzy"; everything else falls through to `AUTO_APPLY_EXACT` (0.97). Phase 4 fixes this:

```ruby
when "same"
  threshold = (method == "fuzzy" || method == "llm") ? AUTO_APPLY_FUZZY : AUTO_APPLY_EXACT
  confidence >= threshold
```

The deterministic "top-candidate margin >= 0.08" requirement applies to **fuzzy only**. The LLM's confidence is the margin signal — requiring a separate margin would defeat its purpose. (Codex Q1: agreed — ignore deterministic margin for LLM in Phase 4.)

### 13. `Matching::CandidateRanker` is a shared component used by FuzzyMatcher and LlmMatcher.

**Position:** Extract candidate scoring from `FuzzyMatcher` into `Matching::CandidateRanker.rank(source:, candidates:) → ranked_candidates`. `FuzzyMatcher` keeps its public contract; internally it calls the ranker. `LlmMatcher` calls the ranker to pick its top 8 deterministically.

**Why:** Codex Q2 argued shared > private to avoid drift. Agreed — if the ranker logic ever changes, it changes for both consumers in lockstep. This is a small refactor (Phase 2 territory) but the right shape for Phase 4 to lean on.

### 14. Prompt-injection hardening: per-field length truncation + prompt_hash provenance.

**Position:**
- `LlmMatcher` truncates each text field (title, artist, album, reason) to 256 bytes before serializing into the prompt. Reason: pathological titles (paste of full lyrics, deliberate injection content) shouldn't reach the model.
- System prompt is fixed and pinned. User content is structured JSON; the LLM is told via system prompt that user content is **untrusted track metadata** and that it must respond only via the `match_track` tool.
- `prompt_hash = SHA256(system + JSON(user_content))` is stored in `match_cache.features` for provenance.

**Why:** Track titles come from third-party services; assume they may contain adversarial content. Length cap is a cheap mitigation; the explicit "untrusted" framing in the system prompt keeps the boundary explicit.

---

## File Structure

New files in Phase 4:

```
app/
  services/
    anthropic_client.rb              # thin Faraday wrapper around POST /v1/messages
    llm_matcher.rb                   # builds prompt, parses tool-use response → MatchResult
    llm_budget.rb                    # per-(sync_run, target_service) call counter
    matching/
      candidate_ranker.rb            # shared ranker (extracted from FuzzyMatcher)
    review_queue/
      list.rb
      show.rb
      resolver.rb
      rejector.rb
db/migrate/
  *_add_decision_features_to_match_reviews.rb
  *_add_llm_calls_count_to_sync_run_services.rb
lib/
  tasks/
    song_sync.rake                   # extend with song_sync:review:* tasks
spec/
  services/
    anthropic_client_spec.rb
    llm_matcher_spec.rb
    llm_budget_spec.rb
    matching/
      candidate_ranker_spec.rb
    review_queue/
      list_spec.rb
      show_spec.rb
      resolver_spec.rb
      rejector_spec.rb
  integration/
    llm_matcher_review_loop_spec.rb
    review_resolve_round_trip_spec.rb
  support/
    fake_anthropic_client.rb
config/
  initializers/
    anthropic.rb
```

Touched (existing) files:

```
app/services/cross_service_match_resolver.rb     # positive cache lookup + LLM gate + plural candidate_payload
app/services/sync_orchestrator.rb                # build LlmBudget per-(run, service)
app/services/matching/match_result.rb            # auto_apply? threshold extension for llm
app/services/matching/fuzzy_matcher.rb           # delegate ranking to CandidateRanker
app/models/match_review.rb                       # serialize :decision_features, plural payload helpers
app/models/match_cache.rb                        # METHODS includes "manual"
db/schema.rb                                     # column added by migration
README.md                                        # ANTHROPIC_API_KEY env var, review CLI
```

---

## Tasks

### Task 1: AnthropicClient (Faraday wrapper for /v1/messages)

**Goal:** implement `AnthropicClient.new(api_key:, model:, base_url:, http: ...).complete(system:, user:, tools:, tool_choice:)` returning `{content_blocks:, stop_reason:, usage:}`. Plus `AnthropicClient.from_env` returning nil when `ANTHROPIC_API_KEY` is blank.

- [ ] Step 1: Spec the surface, including `from_env` blank-key behavior.
- [ ] Step 2: RED — `spec/services/anthropic_client_spec.rb`. Stub `https://api.anthropic.com/v1/messages` with WebMock; assert request headers (`x-api-key`, `anthropic-version: 2023-06-01`, `content-type: application/json`), body shape, parsed tool_use return. Cover: 5xx retry (3 attempts, exponential), 429 retry, 4xx raises `AnthropicClient::ApiError(status:, body:)` no retry, network timeout raises `AnthropicClient::TimeoutError`. `from_env` with blank/missing key returns nil; with set key returns instance.
- [ ] Step 3: Implement. Faraday::Retry middleware (max 3, only 429/500/502/503/504), JSON parser, 30s open/read timeout. `ApiError` and `TimeoutError` classes nested.
- [ ] Step 4: Run targeted spec. Green.
- [ ] Step 5: Commit `feat: AnthropicClient Faraday wrapper for /v1/messages`.

### Task 2: LlmBudget

**Goal:** `LlmBudget.new(max: 50)` — `#try_consume` returns true and decrements until exhausted.

- [ ] Step 1: Spec: starts at max; `try_consume` returns true 50× then false; `remaining` reads correct.
- [ ] Step 2: RED — `spec/services/llm_budget_spec.rb`.
- [ ] Step 3: Implement. ~15 LOC.
- [ ] Step 4: Green.
- [ ] Step 5: Commit `feat: LlmBudget — per-run LLM call cap`.

### Task 3: Migration — add `decision_features` JSON column to `match_reviews`

- [ ] Step 1: `add_column :match_reviews, :decision_features, :text` (SQLite stores JSON as text). `MatchReview` model: `serialize :decision_features, coder: JSON`.
- [ ] Step 2: Spec: assigning a Hash persists as JSON, reads back with string keys.
- [ ] Step 3: `bin/rails db:migrate db:test:prepare`.
- [ ] Step 4: Commit `feat: match_reviews.decision_features JSON column`.

### Task 4: MatchResult LLM threshold + MatchCache `manual` method

**Goal:** Fix the two enum/threshold bugs codex caught.

- [ ] Step 1: RED — `spec/services/matching/match_result_spec.rb` adds cases for `method: "llm"`: `decision: "same"` with confidence 0.92 → auto_apply? true; 0.91 → false; `decision: "substitute"` with 0.95 → true; 0.94 → false. Existing fuzzy/exact cases keep passing.
- [ ] Step 2: RED — `spec/models/match_cache_spec.rb` (or matcher cache writer spec) adds case asserting `MatchCache::METHODS.include?("manual")`.
- [ ] Step 3: Implement: amend the `when "same"` branch to `(method == "fuzzy" || method == "llm")`. Add `"manual"` to `MatchCache::METHODS`.
- [ ] Step 4: Green.
- [ ] Step 5: Commit `feat: MatchResult LLM thresholds + MatchCache manual method`.

### Task 5: Matching::CandidateRanker (extract from FuzzyMatcher)

**Goal:** Single-source-of-truth ranker. `Matching::CandidateRanker.rank(source:, candidates:) → [candidate_with_score, ...]` where `candidate_with_score = {payload:, score:, features:}` sorted descending by score.

- [ ] Step 1: Read current `FuzzyMatcher#score` logic. Extract into the new module without changing the math.
- [ ] Step 2: RED — `spec/services/matching/candidate_ranker_spec.rb`: identical scoring outcomes as the existing FuzzyMatcher spec for the same inputs; deterministic order on ties (use `external_id` ascending as tiebreak); top-N truncation honored.
- [ ] Step 3: Implement. `FuzzyMatcher` is refactored to delegate to `CandidateRanker`. Existing FuzzyMatcher spec must remain green with no edits.
- [ ] Step 4: Green; full Phase 2 matcher specs remain green.
- [ ] Step 5: Commit `refactor: extract Matching::CandidateRanker shared by FuzzyMatcher and LlmMatcher`.

### Task 6: Plural `candidate_payload` schema for MatchReview

**Goal:** Migrate Phase 3 resolver writes from singular `{candidate, ...}` to plural `{source, candidates, recommended_candidate_id, method, confidence}`. Adjust specs.

- [ ] Step 1: Add `MatchReview` instance helpers: `candidates → Array<Hash>`, `recommended_candidate → Hash|nil`, `source → Hash`. Validation helper `candidate_id_present?(id) → bool` for the resolver to call.
- [ ] Step 2: RED — extend `match_review_spec.rb` (or create) covering helpers; rewrite the existing resolver spec in `cross_service_match_resolver_spec.rb` to assert the plural shape.
- [ ] Step 3: Update Phase 3 resolver `upsert_review` to write plural. The candidate list is the *full* candidate set passed into the cascade (not just the cascade winner).
- [ ] Step 4: Green.
- [ ] Step 5: Commit `refactor: MatchReview.candidate_payload plural shape`.

### Task 7: Resolver cache short-circuits (positive + ambiguous)

**Goal:** Before any cascade or LLM work, the resolver checks for two classes of fresh cache rows for the (canonical, target_service) scope and short-circuits accordingly. Positive (`same`/`substitute`) rows materialize a `TrackMapping`; ambiguous rows upsert a `MatchReview`. Neither path calls the LLM.

- [ ] Step 1: New private method `cached_positive_mapping → TrackMapping | nil`. Query `MatchCache` where `service_a: CANONICAL_SERVICE`, `external_id_a: canonical_track.id.to_s`, `service_b: target_service`, `decision: %w[same substitute]`. Pick the highest-confidence row (ties → most recent `resolved_at`). If found:
  1. If a `TrackMapping(canonical_track:, service: target_service)` already exists, return it.
  2. Else `TrackMapping.create!(canonical_track:, service: target_service, external_id: row.external_id_b, raw_metadata: {})` and return.
- [ ] Step 2: New private method `cached_ambiguous_review → MatchReview | nil`. Query `MatchCache` where `service_a: CANONICAL_SERVICE`, `external_id_a: canonical_track.id.to_s`, `service_b: target_service`, `decision: "ambiguous"`. Most recent row wins. If found, upsert/touch the `MatchReview` row (keyed by `user, source_service: CANONICAL_SERVICE, source_external_id, target_service`); status stays `open` if not already closed. Return the review.
- [ ] Step 3: RED — extend `cross_service_match_resolver_spec.rb`:
  - (a) cached positive without TrackMapping → mapping materialized; no search/cascade/LLM
  - (b) cached positive with existing TrackMapping → existing mapping returned; no work
  - (c) cached ambiguous → MatchReview upserted; `Result(reason: :review)`; no LLM call; no TrackMapping created
  - (d) cached ambiguous *and* MatchReview already resolved → no further work; resolver returns `Result(reason: :review)` without re-opening (the existing mapping path on rerun would already have handled the resolved case via TrackMapping; this case covers the narrow window between resolve and the next sync)
  - (e) no cached row → falls through to current Phase 3 logic.
- [ ] Step 4: Implement. Insert calls at top of `#call` after the existing `TrackMapping.find_by(...)` short-circuit. Order: TrackMapping → cached positive → cached ambiguous → search/cascade/LLM.
- [ ] Step 5: Green.
- [ ] Step 6: Commit `feat: resolver short-circuits via positive and ambiguous match_cache rows`.

### Task 8: LlmMatcher (Anthropic prompt + structured response → MatchResult)

**Goal:** `LlmMatcher.call(source:, candidates:, client:, model: nil)` returns a `Matching::MatchResult` with `method: "llm"`. Uses `CandidateRanker` for top-N. Truncates fields. Includes `prompt_hash` in features.

- [ ] Step 1: Pin `PROMPT_VERSION = "v1"`, `MAX_FIELD_BYTES = 256`, `MAX_CANDIDATES = 8`. Define the tool schema: `match_track` with input properties `same_recording (bool), acceptable_substitute (bool), candidate_id (string|null), confidence (number 0..1), reason (string)`. System prompt fixed; user content is JSON `{source: {...}, candidates: [...]}`.
- [ ] Step 2: RED — `spec/services/llm_matcher_spec.rb`. Cases:
  - (a) `same_recording=true`, confidence 0.95 → `MatchResult(decision: "same", confidence: 0.95, method: "llm", candidate: matched)`.
  - (b) `acceptable_substitute=true`, confidence 0.96 → `decision: "substitute"`, `auto_apply? == true`.
  - (c) Both flags false → `decision: "negative"`, `candidate: nil`.
  - (d) `candidate_id` not in candidates → `decision: "negative"`, `reason: "llm returned unknown candidate_id"`.
  - (e) Client returns no tool_use block → raises `LlmMatcher::MalformedResponse`.
  - (f) Long input fields → truncated to MAX_FIELD_BYTES before building prompt; assert via spy on the user-content arg passed to client.
  - (g) `result.features["prompt_hash"]` is present and deterministic across identical inputs (same source + same candidates + same model + same prompt_version → same hash). **Cache persistence is asserted in the resolver spec, not here.**
- [ ] Step 3: Implement. Build messages, call `client.complete`, find first tool_use block, validate against schema, map to `MatchResult`. `features:` includes `{model:, prompt_version:, prompt_hash:, llm_response: input_hash}`.
- [ ] Step 4: Green.
- [ ] Step 5: Commit `feat: LlmMatcher tier with hardened prompt + structured response`.

### Task 9: Wire LlmMatcher into CrossServiceMatchResolver

**Goal:** After cascade returns non-auto-apply (and before review-tier classification), optionally consult the LLM. Re-route through existing auto-apply / review / negative branches.

- [ ] Step 1: Resolver gains optional kwargs `llm_client:` (default `AnthropicClient.from_env`) and `llm_budget:` (default `LlmBudget.new(max: ENV.fetch("MAX_LLM_CALLS_PER_SYNC", 50).to_i)`). When `llm_client.nil?` (key unset) or budget exhausted, behave exactly like Phase 3.
- [ ] Step 2: New private method `consult_llm(cascade_result, candidates)` runs **only if**:
  - cascade result is not auto-apply, AND
  - cascade has a candidate, AND
  - cascade confidence ∈ `[0.50, AUTO_APPLY_FUZZY)` (don't waste LLM on hopeless or already-auto cases), AND
  - `llm_client` is non-nil, AND
  - `llm_budget.try_consume` returns true.
- [ ] Step 3: If LLM result is auto-apply, branch into existing auto-apply path → `TrackMapping.create!` + `MatchCacheWriter` positive → `Result(reason: :auto_applied, match_result: llm_result)`.
- [ ] Step 4: If LLM verdict is negative, write `match_cache` negative for the LLM-pointed candidate (or cascade-winner if no candidate_id) → `Result(reason: :no_match)`.
- [ ] Step 5: If LLM result is review-tier, write `MatchReview` (plural payload) with `decision_features = {cascade: {...}, llm: {model, prompt_version, prompt_hash, response}}` AND write a `match_cache` row with **`decision: "ambiguous"`** (not the LLM's raw decision), `method: "llm"`, `confidence: <llm confidence>`, `features: {model, prompt_version, prompt_hash, llm_response}`. The ambiguous decision is what makes Task 7's ambiguous short-circuit safe — see Decision 5.
- [ ] Step 6: If budget exhausted, write review row with `decision_features.skipped_reason = "budget_exhausted"`.
- [ ] Step 7: RED — extend resolver spec:
  - (a) ambiguous cascade + LLM same@0.96 → mapping written; `match_cache(decision: "same", method: "llm", features.prompt_hash: <hex>)` row exists.
  - (b) ambiguous cascade + LLM negative → cache negative for the LLM-pointed candidate (or cascade-winner); no review.
  - (c) ambiguous cascade + LLM substitute@0.81 → review row written; `match_cache(decision: "ambiguous", method: "llm")` row exists with `features.llm_response.acceptable_substitute == true`. **Asserts the safety property: re-running the resolver against this state produces no Anthropic calls and no TrackMapping**, only re-touches the existing review row (covers Task 7 step 3 case (c)).
  - (d) cascade auto-applied → LLM not called (assert client double receives no calls).
  - (e) budget exhausted → review row with `decision_features.skipped_reason = "budget_exhausted"`; no LLM call; **no `match_cache` ambiguous row** (we have no LLM verdict to cache).
  - (f) `ANTHROPIC_API_KEY` unset (resolver default `from_env` returns nil) → review row with method "fuzzy" exactly as Phase 3.
- [ ] Step 8: Implement.
- [ ] Step 9: Green.
- [ ] Step 10: Commit `feat: CrossServiceMatchResolver consults LlmMatcher with budget gate`.

### Task 10: SyncOrchestrator threads LlmBudget; sync_run_services gains llm_calls_count

- [ ] Step 1: Migration `add_llm_calls_count_to_sync_run_services` — `add_column :sync_run_services, :llm_calls_count, :integer, default: 0, null: false`.
- [ ] Step 2: `LlmBudget` gains `#consumed` (returns `max - remaining`). Spec the new method.
- [ ] Step 3: In the orchestrator's per-target-service loop, instantiate `LlmBudget.new(max: ENV.fetch("MAX_LLM_CALLS_PER_SYNC", 50).to_i)`. Pass to every `CrossServiceMatchResolver.call(...)`. After the per-service pass completes, write `llm_calls_count: budget.consumed` into the corresponding `SyncRunService` record.
- [ ] Step 4: RED — extend `sync_orchestrator_spec.rb`:
  - budgets are per (sync_run, target_service) and not shared across services in the same run;
  - `SyncRunService.llm_calls_count` reflects budget consumption at end of pass;
  - service with no LLM calls keeps `llm_calls_count: 0`.
- [ ] Step 5: Implement migration + orchestrator wiring + LlmBudget#consumed.
- [ ] Step 6: `bin/rails db:migrate db:test:prepare`. Green.
- [ ] Step 7: Commit `feat: SyncOrchestrator records llm_calls_count per service`.

### Task 11: Review queue — `song_sync:review:list[user_ref]` + `:show[id]`

- [ ] Step 1: `ReviewQueue::List.call(user:)` returns open reviews; `Show.call(id:)` returns one with full `decision_features`.
- [ ] Step 2: RED — `spec/services/review_queue/list_spec.rb`, `show_spec.rb`. Default scope filters `status: "open"`; show returns nil for closed unless `include_closed: true`.
- [ ] Step 3: Implement.
- [ ] Step 4: Add rake tasks `song_sync:review:list[user_ref]` (formatted table: id, source, target, top candidate title/artist, confidence, method) and `song_sync:review:show[id]` (full JSON dump).
- [ ] Step 5: Spec rake tasks via `Rake::Task` invocation; assert formatted table contents.
- [ ] Step 6: Commit `feat: review queue list/show rake tasks`.

### Task 12: Review queue — `song_sync:review:resolve[id,chosen_external_id]`

**Goal:** Pessimistic-locked, transactional, with explicit `Conflict` and `InvalidCandidate` errors.

- [ ] Step 1: `ReviewQueue::Resolver.call(review_id:, chosen_external_id:)`:
  ```ruby
  review = MatchReview.find(review_id)
  review.with_lock do
    raise AlreadyClosed unless review.status == "open"
    raise InvalidCandidate unless review.candidate_id_present?(chosen_external_id)
    canonical_track = resolve_canonical_track(review)  # via existing TrackMapping or canonical reference
    existing = TrackMapping.find_by(service: review.target_service, external_id: chosen_external_id)
    raise Conflict if existing && existing.canonical_track_id != canonical_track.id
    TrackMapping.find_or_create_by!(canonical_track:, service: review.target_service, external_id: chosen_external_id)
    MatchCacheWriter.call(...)  # method: "manual", decision: "same", confidence: 1.0
    review.update!(status: "resolved", chosen_external_id: chosen_external_id)
  end
  ```
- [ ] Step 2: RED — `spec/services/review_queue/resolver_spec.rb`. Cases: happy path writes mapping + cache + status; idempotent re-resolve raises `AlreadyClosed`; off-list `chosen_external_id` raises `InvalidCandidate`; existing mapping for *different* canonical raises `Conflict`; existing mapping for *same* canonical is a no-op (find_or_create_by); transaction rolls back if mapping write fails.
- [ ] Step 3: Implement.
- [ ] Step 4: Add `song_sync:review:resolve[id,chosen_external_id]` rake task wrapping the service.
- [ ] Step 5: Green.
- [ ] Step 6: Commit `feat: review queue resolver with lock + Conflict detection`.

### Task 13: Review queue — `song_sync:review:reject[id]`

- [ ] Step 1: `ReviewQueue::Rejector.call(review_id:)`:
  1. `review.with_lock` → raise `AlreadyClosed` if not open.
  2. `MatchCacheWriter.call(...)` for (canonical, target_service, recommended_candidate.external_id) — `method: "manual"`, `decision: "negative"`, `confidence: 0.0`, `resolved_at: Time.current`.
  3. `review.update!(status: "rejected")`.
- [ ] Step 2: RED — happy path + idempotent failure + lock acquired.
- [ ] Step 3: Implement + rake task.
- [ ] Step 4: Green.
- [ ] Step 5: Commit `feat: review queue rejector with manual negative cache`.

### Task 14: Configuration + initializer

- [ ] Step 1: `config/initializers/anthropic.rb` exposes `Rails.configuration.anthropic.default_model`, `prompt_version` (mirrors `LlmMatcher::PROMPT_VERSION`), `max_calls_per_sync` (env-overridable), `api_base_url`.
- [ ] Step 2: `README.md` updates: `ANTHROPIC_API_KEY` env var (required for live LLM); review queue commands; explicit "LLM auto-skips when key is missing" note tied to `AnthropicClient.from_env`.
- [ ] Step 3: RED — spec for `AnthropicClient.from_env` blank-vs-set-env behavior (already covered in Task 1; this verifies the resolver wiring honors it).
- [ ] Step 4: Implement.
- [ ] Step 5: Commit `feat: anthropic initializer + README`.

### Task 15: Integration test — ambiguous track → LLM auto-apply → cache hit on rerun

- [ ] Step 1: `spec/support/fake_anthropic_client.rb` — records `complete(...)` calls and returns canned tool_use blocks indexed by source title.
- [ ] Step 2: `spec/integration/llm_matcher_review_loop_spec.rb`. Scenario: Spotify has "Wonderwall (Live at Wembley) — Oasis", no ISRC. YTM search returns 3 candidates: studio (ISRC mismatch), live, cover-by-other. Cascade returns ambiguous. FakeAnthropicClient returns `{same_recording: true, candidate_id: "wonderwall-live", confidence: 0.94, reason: "..."}`.
- [ ] Step 3: First run: assert `TrackMapping(canonical, "ytm", "wonderwall-live")`; `MatchCache(method: "llm", decision: "same")` row exists with `prompt_hash`; `FakeAnthropicClient.calls.size == 1`; no `MatchReview` row.
- [ ] Step 4: Second run on identical state: `FakeAnthropicClient.calls.size == 1` still (TrackMapping short-circuits); no new mapping rows.
- [ ] Step 5: Tertiary scenario: clear the TrackMapping but keep the cache row → second run resolves via positive cache lookup (Task 7 path), still no LLM call.
- [ ] Step 6: Quaternary scenario: separate spec body for review-tier LLM safety. FakeAnthropicClient returns `{acceptable_substitute: true, confidence: 0.81}`. First run writes MatchReview + `match_cache(decision: "ambiguous")`. Second run hits Task 7 ambiguous short-circuit → no Anthropic call, no TrackMapping created — proves the cache row's "ambiguous" decision prevents the unsafe auto-apply codex flagged.
- [ ] Step 7: Commit `test: LLM auto-apply + ambiguous cache hit on rerun`.

### Task 16: Integration test — review-tier verdict, operator resolve, mapping picked up

- [ ] Step 1: `spec/integration/review_resolve_round_trip_spec.rb`.
- [ ] Step 2: Scenario: same Wonderwall but FakeAnthropicClient returns `{same_recording: false, acceptable_substitute: true, candidate_id: "wonderwall-studio", confidence: 0.81, reason: "..."}` — review-tier (substitute below 0.95).
- [ ] Step 3: First run: assert one `MatchReview` row with plural `candidate_payload` (3 candidates) and `decision_features` containing both cascade and llm sections. No `TrackMapping`. No YTM playlist add for the track.
- [ ] Step 4: Operator action: `ReviewQueue::Resolver.call(review_id: review.id, chosen_external_id: "wonderwall-studio")`. Assert `TrackMapping` written; `MatchCache(method: "manual", decision: "same")`.
- [ ] Step 5: Second run: no new review rows; `TrackMapping` resolver short-circuit fires; YTM playlist gets the track. LLM client receives **zero new calls** (mapping + cache).
- [ ] Step 6: Re-run a third time after deleting the TrackMapping but keeping the manual cache row → resolver materializes a new mapping via Task 7's positive-cache path; LLM still not called.
- [ ] Step 7: Commit `test: review resolve picks up mapping on next sync`.

### Task 17: Final verification + tag phase-4

- [ ] Step 1: `bin/rspec` — all green.
- [ ] Step 2: `bin/rubocop` — clean.
- [ ] Step 3: `git diff --check` — clean.
- [ ] Step 4: Tag `phase-4` annotated message `Phase 4: LLM matcher + review queue`.
- [ ] Step 5: Commit any plan-doc edits made during execution.

---

## Acceptance Criteria

1. With `ANTHROPIC_API_KEY` unset, `bin/rails song_sync:run[local]` behaves exactly as Phase 3 (no LLM, deterministic cascade only).
2. With a valid key and at least one ambiguous track, the resolver consults Anthropic at most `MAX_LLM_CALLS_PER_SYNC` times per (sync_run, target_service); each call is cached in `match_cache` (with `prompt_hash`). Reruns hit cache for **both** auto-apply verdicts (`decision: "same"|"substitute"`) and review-tier verdicts (`decision: "ambiguous"`). Cached ambiguous rows never auto-materialize a `TrackMapping` — they only re-touch the `MatchReview` row.
3. Ambiguous tracks the LLM cannot auto-apply land in `match_reviews` with **plural** `candidate_payload` and audit-rich `decision_features`.
4. Operator can `song_sync:review:list/show/resolve/reject` from the rake CLI.
5. Resolved reviews produce a `track_mapping` that the next sync run uses immediately. Resolve respects `with_lock` and raises `Conflict` on cross-canonical collision.
6. Rejected reviews write a 30-day `match_cache` negative scoped to the rejected (canonical, target, candidate) pair only.
7. Full RSpec suite green; RuboCop clean; Python helper py_compile clean.
8. `phase-4` tag points at the verifying commit.

---

## Open Questions for Reviewer

1. **`LlmBudget` scope: per-(sync_run, target_service) vs per-(user, day)?** I picked per-run; willing to switch if the reviewer can show a real failure mode. Codex did not push back here.
2. **`ReviewQueue::Resolver` rejects off-list `chosen_external_id`.** A future `--force` flag for operator paste-in is explicitly Phase 6. Confirm we're aligned that strict validation in Phase 4 is correct.

---

## Do Not

- Do not introduce the `anthropic` gem dependency in Phase 4 — see Decision 1.
- Do not move `LlmMatcher` into `MatcherCascade::TIER_ORDER` without updating Decision 2 here first.
- Do not re-enable Sonnet escalation in Phase 4 (Decision 3).
- Do not merge `decision_features` into `candidate_payload` (Decision 6).
- Do not skip the positive-cache short-circuit (Decision 5; codex caught this gap).
- Do not commit any real `ANTHROPIC_API_KEY` to test fixtures or env files.
- Do not run live LLM calls from automated tests; use `FakeAnthropicClient`.
- Do not rely on `ActiveRecord::RecordNotUnique` to surface resolver conflicts — use the explicit `ReviewQueue::Resolver::Conflict` class (Decision 8).
- Do not cache review-tier LLM verdicts as `same` or `substitute` (Decision 5). Review-tier is `ambiguous`. Mixing this up auto-applies unresolved reviews on rerun.
- Do not surface `llm_calls_count` in `SyncRunService` summaries without the migration in Task 10.

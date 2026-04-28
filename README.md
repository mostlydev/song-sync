# song-sync

Additive playlist sync for Spotify, YouTube Music, and Pandora.

See `docs/superpowers/specs/2026-04-23-song-sync-design.md` for the design and `docs/superpowers/plans/2026-04-23-song-sync-phase-1-foundation.md` for the current implementation plan.

## Local Setup

This project uses Ruby 4.0.3. On this machine, Homebrew's Ruby must be first on `PATH`:

```bash
export PATH=/opt/homebrew/opt/ruby/bin:$PATH
```

Then install dependencies and prepare the database:

```bash
bundle install
bin/rails db:create db:migrate
cp .env.example .env
```

Prepare the Python helper environment for YouTube Music:

```bash
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt
```

Fill in `SPOTIFY_CLIENT_ID` in `.env`. The default `SPOTIFY_REDIRECT_URI` is:

```text
http://localhost:3000/callback/spotify
```

LLM matching is optional. Set `ANTHROPIC_API_KEY` to enable live Anthropic calls for ambiguous track matches:

```bash
ANTHROPIC_API_KEY=sk-ant-...
MAX_LLM_CALLS_PER_SYNC=50
```

`ANTHROPIC_MODEL` and `ANTHROPIC_BASE_URL` can override the defaults. If `ANTHROPIC_API_KEY` is missing or blank, `AnthropicClient.from_env` returns `nil`; the resolver auto-skips LLM matching and keeps the deterministic matcher/review-queue behavior.

## Local Auth

The rake commands use the same Rails service objects that later API endpoints and jobs will call.

```bash
bin/rails 'song_sync:auth[local,spotify]'
bin/rails 'song_sync:ytm_setup[local]'
```

Spotify auth prints an authorization URL, prompts for the `code` query parameter from the redirect, and saves encrypted credentials for the local user.

YouTube Music auth uses browser headers, captured via your `$EDITOR`:

1. Log in to YouTube Music at <https://music.youtube.com>.
2. DevTools (Cmd-Opt-I) → Network → filter `/browse` → click around so a `POST /youtubei/v1/browse` request fires.
3. Right-click that request → Copy → **Copy as cURL**.
4. Run `bin/rails 'song_sync:ytm_setup[local]'`. This opens `$EDITOR` (or `nano` if unset) on a temp file with instructions; paste the cURL there, save and quit.
5. Alternatively, prepare the headers file yourself and pass its path: `bin/rails 'song_sync:ytm_setup[local,/tmp/ytm-headers.txt]'`.

The setup task strips comment lines, runs `ytmusicapi.setup()`, validates the generated bundle, and saves encrypted credentials. Both the headers file and the intermediate JSON bundle are deleted after import.

## Local Sync

List and canonicalize a service:

```bash
bin/rails 'song_sync:list_playlists[local,spotify]'
bin/rails 'song_sync:canonicalize[local,spotify]'
bin/rails 'song_sync:list_playlists[local,ytm]'
bin/rails 'song_sync:canonicalize[local,ytm]'
```

Run the full sync loop:

```bash
bin/rails 'song_sync:run[local]'
bin/rails 'song_sync:run[local,true,200]'
bin/rails 'song_sync:run[local,false,5]'
```

`song_sync:run[local]` is a dry-run by default. Remote writes only happen when the second argument is the literal string `false`; any other value stays in dry-run mode. The third argument caps additions per service for that run and defaults to `200`.

To do the first-stage Spotify → YouTube Music rollout only, use the safer directional task:

```bash
# Preview: create missing YTM playlists and add up to 10 Spotify-origin tracks, but write nothing.
bin/rails 'song_sync:spotify_to_ytm[local,true,10]'

# Live: perform up to 10 YTM additions/playlist creates.
bin/rails 'song_sync:spotify_to_ytm[local,false,10]'

# Live uncapped: keep adding until no Spotify-origin additions remain or a service fails/rate-limits.
bin/rails 'song_sync:spotify_to_ytm[local,false,all]'
```

This canonicalizes both Spotify and YouTube Music so existing corresponding YTM playlists are detected, then writes only to YouTube Music. It does not write YTM-origin tracks back to Spotify.

The current Spotify write path needs upgraded scopes. If an older Spotify token was created before playlist-write and user-library scopes were added, run `bin/rails 'song_sync:auth[local,spotify]'` again and replace the saved credentials.

## Review Queue

Ambiguous matches land in `match_reviews`. Use these commands to inspect, resolve, or reject them:

```bash
bin/rails 'song_sync:review:list[local]'
bin/rails 'song_sync:review:show[42]'
bin/rails 'song_sync:review:resolve[42,yt_video_id]'
bin/rails 'song_sync:review:reject[42]'
```

`resolve` creates a manual positive cache/mapping for the chosen candidate. `reject` closes the review and records a manual negative cache row for the recommended candidate.

## Verification

```bash
bin/rspec
```

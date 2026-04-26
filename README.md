# song-sync

Additive playlist sync for Spotify, YouTube Music, and Pandora.

See `docs/superpowers/specs/2026-04-23-song-sync-design.md` for the design and `docs/superpowers/plans/2026-04-23-song-sync-phase-1-foundation.md` for the current implementation plan.

## Phase 1 Setup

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

Fill in `SPOTIFY_CLIENT_ID` in `.env`. The default `SPOTIFY_REDIRECT_URI` is:

```text
http://localhost:3000/callback/spotify
```

## Local Spotify Smoke

The rake commands use the same Rails service objects that later API endpoints and jobs will call.

```bash
bin/rails 'song_sync:auth[local,spotify]'
bin/rails 'song_sync:list_playlists[local,spotify]'
bin/rails 'song_sync:canonicalize[local,spotify]'
```

The auth task prints a Spotify authorization URL, prompts for the `code` query parameter from the redirect, and saves encrypted credentials for the local user.
The canonicalize task reads Spotify playlists and liked tracks, then populates local canonical playlist/track state. It does not write to Spotify.

## Verification

```bash
bin/rspec
```

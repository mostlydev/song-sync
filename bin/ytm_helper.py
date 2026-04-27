#!/usr/bin/env python3
"""Subprocess JSON helper for ytmusicapi.

Reads one JSON envelope from stdin:
  {"command": "<name>", "auth": {...}, "args": {...}}

Writes a single JSON object to stdout. On error, exits non-zero with a
structured JSON error on stdout. stderr is reserved for diagnostic text only;
clients must not rely on stderr for protocol parsing.

Auth bundle shape (Phase 3):
  {"auth_type": "browser" | "oauth",
   "auth_json": "{...}",      # ytmusicapi browser.json or oauth.json content
   "headers_raw": "...",      # optional, browser flow only
   "oauth_client_id": "...",  # optional, OAuth flow
   "oauth_client_secret": "..."}

Fixture mode: if auth contains {"fixture": true}, the helper bypasses
ytmusicapi entirely and returns the JSON file at
spec/fixtures/ytm_helper/<command>.json. This lets Ruby specs exercise the
helper protocol without a real YouTube Music account.
"""

import json
import os
import sys
from pathlib import Path

USAGE = """\
Usage: ytm_helper.py [--help]

Reads a JSON envelope from stdin and dispatches to a command.

Envelope shape:
  {"command": "<name>", "auth": {...}, "args": {...}}

Available commands:
  validate_auth          Verify the auth bundle and return the YTM account.
  list_playlists         Return library playlists.
  list_playlist_tracks   Return tracks of a playlist (args.playlist_id required).
  liked_tracks           Return library songs (the YTM "Likes" set).

On success: prints a JSON object to stdout and exits 0.
On error: prints a JSON object {"error": ..., ...} to stdout and exits 1.
"""

REPO_ROOT = Path(__file__).resolve().parent.parent
FIXTURES_DIR = REPO_ROOT / "spec" / "fixtures" / "ytm_helper"


def emit_error(code: str, **fields) -> None:
    payload = {"error": code, **fields}
    sys.stdout.write(json.dumps(payload))
    sys.stdout.flush()


def emit_ok(payload: dict) -> None:
    sys.stdout.write(json.dumps(payload))
    sys.stdout.flush()


def is_fixture_mode(auth: dict) -> bool:
    return bool(auth) and bool(auth.get("fixture"))


def load_fixture(command: str) -> dict | None:
    path = FIXTURES_DIR / f"{command}.json"
    if not path.exists():
        return None
    with path.open() as fh:
        return json.load(fh)


def build_ytmusic(auth: dict):
    """Instantiate ytmusicapi.YTMusic from our stored bundle shape.

    The bundle has ``auth_type`` (``"browser"`` or ``"oauth"``) and ``auth_json``
    (the raw JSON content of ytmusicapi's browser.json or oauth.json file).
    YTMusic accepts the parsed dict directly, so no on-disk credentials file
    is required.
    """
    from ytmusicapi import YTMusic, OAuthCredentials

    auth_dict = json.loads(auth.get("auth_json") or "{}")
    if auth.get("auth_type") == "oauth":
        creds = OAuthCredentials(
            client_id=auth.get("oauth_client_id"),
            client_secret=auth.get("oauth_client_secret"),
        )
        return YTMusic(auth=auth_dict, oauth_credentials=creds)
    return YTMusic(auth=auth_dict)


def normalize_playlist(p: dict) -> dict:
    return {
        "external_id": p.get("playlistId") or p.get("id"),
        "name": p.get("title"),
        "description": p.get("description"),
        "track_count": p.get("count") or p.get("trackCount"),
        "owner_id": (p.get("author") or {}).get("id") if isinstance(p.get("author"), dict) else None,
    }


def normalize_track(t: dict) -> dict:
    duration_seconds = t.get("duration_seconds")
    duration_ms = duration_seconds * 1000 if duration_seconds is not None else None
    artists = t.get("artists") or []
    artist_names = ", ".join(a.get("name", "") for a in artists if a.get("name"))
    album = t.get("album") or {}
    return {
        "external_id": t.get("videoId"),
        "title": t.get("title"),
        "artist": artist_names,
        "album": album.get("name") if isinstance(album, dict) else None,
        "duration_ms": duration_ms,
        "isrc": None,
    }


def cmd_validate_auth(auth: dict, args: dict) -> int:
    if is_fixture_mode(auth):
        emit_ok(load_fixture("validate_auth"))
        return 0
    try:
        ytm = build_ytmusic(auth)
        info = ytm.get_account_info()
        emit_ok({
            "ok": True,
            "account": {
                "external_user_id": info.get("channelHandle") or info.get("accountName"),
                "name": info.get("accountName"),
            },
        })
        return 0
    except Exception as exc:
        emit_ok({"ok": False, "reason": str(exc)})
        return 0


def cmd_list_playlists(auth: dict, args: dict) -> int:
    if is_fixture_mode(auth):
        emit_ok(load_fixture("list_playlists"))
        return 0
    try:
        ytm = build_ytmusic(auth)
        raw = ytm.get_library_playlists(limit=200)
        emit_ok({"playlists": [normalize_playlist(p) for p in raw]})
        return 0
    except Exception as exc:
        emit_error("ytm_call_failed", command="list_playlists", message=str(exc))
        return 1


def cmd_list_playlist_tracks(auth: dict, args: dict) -> int:
    playlist_id = args.get("playlist_id")
    if not playlist_id:
        emit_error("missing_arg", arg="playlist_id")
        return 1
    if is_fixture_mode(auth):
        emit_ok(load_fixture("list_playlist_tracks"))
        return 0
    try:
        ytm = build_ytmusic(auth)
        result = ytm.get_playlist(playlistId=playlist_id, limit=None)
        tracks = result.get("tracks") or []
        emit_ok({"tracks": [normalize_track(t) for t in tracks]})
        return 0
    except Exception as exc:
        emit_error("ytm_call_failed", command="list_playlist_tracks", message=str(exc))
        return 1


def cmd_liked_tracks(auth: dict, args: dict) -> int:
    if is_fixture_mode(auth):
        emit_ok(load_fixture("liked_tracks"))
        return 0
    try:
        ytm = build_ytmusic(auth)
        # YTM "Likes" is a synthetic playlist returned by get_liked_songs(),
        # not the library songs tab. The synthetic playlist's tracks are the
        # likes feed.
        result = ytm.get_liked_songs(limit=5000)
        tracks = result.get("tracks") or []
        emit_ok({"tracks": [normalize_track(t) for t in tracks]})
        return 0
    except Exception as exc:
        emit_error("ytm_call_failed", command="liked_tracks", message=str(exc))
        return 1


COMMANDS = {
    "validate_auth": cmd_validate_auth,
    "list_playlists": cmd_list_playlists,
    "list_playlist_tracks": cmd_list_playlist_tracks,
    "liked_tracks": cmd_liked_tracks,
}


def main(argv: list[str]) -> int:
    if "--help" in argv or "-h" in argv:
        sys.stdout.write(USAGE)
        return 0

    raw = sys.stdin.read()
    if not raw.strip():
        emit_error("missing_input")
        return 1

    try:
        envelope = json.loads(raw)
    except json.JSONDecodeError as exc:
        emit_error("invalid_input", message=str(exc))
        return 1

    command = envelope.get("command")
    if not command:
        emit_error("missing_command")
        return 1

    handler = COMMANDS.get(command)
    if handler is None:
        emit_error("unknown_command", command=command)
        return 1

    auth = envelope.get("auth") or {}
    args = envelope.get("args") or {}
    return handler(auth, args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

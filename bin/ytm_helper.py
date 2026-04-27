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


def cmd_validate_auth(auth: dict, args: dict) -> int:
    if is_fixture_mode(auth):
        emit_ok(load_fixture("validate_auth"))
        return 0
    emit_error("not_implemented", message="real validate_auth lands in a later task")
    return 1


def cmd_list_playlists(auth: dict, args: dict) -> int:
    if is_fixture_mode(auth):
        emit_ok(load_fixture("list_playlists"))
        return 0
    emit_error("not_implemented", message="real list_playlists lands in a later task")
    return 1


def cmd_list_playlist_tracks(auth: dict, args: dict) -> int:
    playlist_id = args.get("playlist_id")
    if not playlist_id:
        emit_error("missing_arg", arg="playlist_id")
        return 1
    if is_fixture_mode(auth):
        emit_ok(load_fixture("list_playlist_tracks"))
        return 0
    emit_error("not_implemented", message="real list_playlist_tracks lands in a later task")
    return 1


def cmd_liked_tracks(auth: dict, args: dict) -> int:
    if is_fixture_mode(auth):
        emit_ok(load_fixture("liked_tracks"))
        return 0
    emit_error("not_implemented", message="real liked_tracks lands in a later task")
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

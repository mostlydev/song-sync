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
  search_tracks          Search YTM songs.
  create_playlist        Create a YTM playlist.
  add_tracks             Add songs to a playlist.
  add_to_liked           Like songs.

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
    duration_ms = duration_to_ms(t)
    artists = t.get("artists") or []
    artist_names = ", ".join(artist_name(a) for a in artists if artist_name(a))
    album = t.get("album") or {}
    return {
        "external_id": t.get("videoId"),
        "title": t.get("title"),
        "artist": artist_names,
        "album": album.get("name") if isinstance(album, dict) else None,
        "duration_ms": duration_ms,
        "isrc": None,
    }


def artist_name(artist) -> str | None:
    if isinstance(artist, dict):
        return artist.get("name")
    if isinstance(artist, str):
        return artist
    return None


def duration_to_ms(t: dict) -> int | None:
    duration_seconds = t.get("duration_seconds")
    if duration_seconds is not None:
        return int(duration_seconds) * 1000

    duration = t.get("duration")
    if not duration:
        return None

    try:
        parts = [int(part) for part in str(duration).split(":")]
    except ValueError:
        return None

    seconds = 0
    for part in parts:
        seconds = (seconds * 60) + part
    return seconds * 1000


def int_arg(args: dict, name: str, default: int) -> int:
    value = args.get(name, default)
    return int(value)


def require_string_arg(args: dict, name: str) -> str | None:
    value = args.get(name)
    if not value:
        emit_error("missing_arg", arg=name)
        return None
    return str(value)


def require_list_arg(args: dict, name: str) -> list | None:
    if name not in args or args.get(name) is None:
        emit_error("missing_arg", arg=name)
        return None
    value = args.get(name)
    if not isinstance(value, list):
        emit_error("invalid_arg", arg=name, message="must be an array")
        return None
    return value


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


def cmd_search_tracks(auth: dict, args: dict) -> int:
    query = require_string_arg(args, "query")
    if query is None:
        return 1
    try:
        limit = int_arg(args, "limit", 20)
    except ValueError:
        emit_error("invalid_arg", arg="limit", message="must be an integer")
        return 1
    if is_fixture_mode(auth):
        emit_ok(load_fixture("search_tracks"))
        return 0
    try:
        ytm = build_ytmusic(auth)
        raw = ytm.search(query=query, filter="songs", limit=limit)
        emit_ok({"tracks": [normalize_track(t) for t in raw]})
        return 0
    except Exception as exc:
        emit_error("ytm_call_failed", command="search_tracks", message=str(exc))
        return 1


def cmd_create_playlist(auth: dict, args: dict) -> int:
    name = require_string_arg(args, "name")
    if name is None:
        return 1
    description = args.get("description") or ""
    privacy = args.get("privacy") or "PRIVATE"
    if is_fixture_mode(auth):
        emit_ok(load_fixture("create_playlist"))
        return 0
    try:
        ytm = build_ytmusic(auth)
        result = ytm.create_playlist(title=name, description=description, privacy_status=privacy)
        emit_ok({"external_id": playlist_id_from_create_result(result)})
        return 0
    except Exception as exc:
        emit_error("ytm_call_failed", command="create_playlist", message=str(exc))
        return 1


def cmd_add_tracks(auth: dict, args: dict) -> int:
    playlist_id = require_string_arg(args, "playlist_id")
    if playlist_id is None:
        return 1
    track_ids = require_list_arg(args, "track_ids")
    if track_ids is None:
        return 1
    if not track_ids:
        emit_ok({"added": 0, "duplicates": 0})
        return 0
    if is_fixture_mode(auth):
        emit_ok(load_fixture("add_tracks"))
        return 0
    try:
        ytm = build_ytmusic(auth)
        ytm.add_playlist_items(playlistId=playlist_id, videoIds=track_ids, duplicates=False)
        emit_ok({"added": len(track_ids), "duplicates": 0})
        return 0
    except Exception as exc:
        emit_error("ytm_call_failed", command="add_tracks", message=str(exc))
        return 1


def cmd_add_to_liked(auth: dict, args: dict) -> int:
    track_ids = require_list_arg(args, "track_ids")
    if track_ids is None:
        return 1
    if not track_ids:
        emit_ok({"liked": 0})
        return 0
    if is_fixture_mode(auth):
        emit_ok(load_fixture("add_to_liked"))
        return 0
    try:
        from ytmusicapi import LikeStatus

        ytm = build_ytmusic(auth)
        for track_id in track_ids:
            ytm.rate_song(track_id, LikeStatus.LIKE)
        emit_ok({"liked": len(track_ids)})
        return 0
    except Exception as exc:
        emit_error("ytm_call_failed", command="add_to_liked", message=str(exc))
        return 1


def playlist_id_from_create_result(result) -> str | None:
    if isinstance(result, str):
        return result
    if isinstance(result, dict):
        return result.get("playlistId") or result.get("id")
    return None


COMMANDS = {
    "validate_auth": cmd_validate_auth,
    "list_playlists": cmd_list_playlists,
    "list_playlist_tracks": cmd_list_playlist_tracks,
    "liked_tracks": cmd_liked_tracks,
    "search_tracks": cmd_search_tracks,
    "create_playlist": cmd_create_playlist,
    "add_tracks": cmd_add_tracks,
    "add_to_liked": cmd_add_to_liked,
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

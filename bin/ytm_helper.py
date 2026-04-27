#!/usr/bin/env python3
"""Subprocess JSON helper for ytmusicapi.

Reads one JSON envelope from stdin:
  {"command": "<name>", "auth": {...}, "args": {...}}

Writes a single JSON object to stdout. On error, exits non-zero with a
structured JSON error on stdout. stderr is reserved for diagnostic text only;
clients must not rely on stderr for protocol parsing.
"""

import json
import sys

USAGE = """\
Usage: ytm_helper.py [--help]

Reads a JSON envelope from stdin and dispatches to a command. Commands are
added in subsequent Phase 3 tasks. The envelope shape is:

  {"command": "<name>", "auth": {...}, "args": {...}}

On success: prints a JSON object to stdout and exits 0.
On error: prints a JSON object {"error": ..., ...} to stdout and exits 1.
"""


def emit_error(code: str, **fields) -> None:
    payload = {"error": code, **fields}
    sys.stdout.write(json.dumps(payload))
    sys.stdout.flush()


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

    # Commands are registered in subsequent Phase 3 tasks. The skeleton
    # rejects unknown names with a structured error.
    emit_error("unknown_command", command=command)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

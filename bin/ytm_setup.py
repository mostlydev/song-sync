#!/usr/bin/env python3
"""Interactive YouTube Music browser-auth setup.

This script converts raw browser request headers into the JSON auth bundle
that ytmusicapi expects. Prompts and diagnostics go to stderr. The auth bundle
is written as JSON to stdout by default, or to --output when a caller needs to
keep stdout/stderr attached to the operator's terminal.
"""

import argparse
import json
import sys
from pathlib import Path


END_MARKER = "END"


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Create a YTM browser-auth bundle.")
    parser.add_argument("--headers-file", help="Read raw browser headers from this file instead of stdin.")
    parser.add_argument("--output", help="Write the normalized auth bundle JSON to this file instead of stdout.")
    parser.add_argument(
        "--end-marker",
        default=END_MARKER,
        help=f"Line that ends pasted headers when reading stdin (default: {END_MARKER}).",
    )
    return parser.parse_args(argv)


def read_headers(args: argparse.Namespace) -> str:
    if args.headers_file:
        return Path(args.headers_file).read_text()

    print("Paste the raw YouTube Music request headers.", file=sys.stderr)
    print(f"Finish with a line containing only {args.end_marker!r}.", file=sys.stderr)

    lines: list[str] = []
    for line in sys.stdin:
        if line.rstrip("\n") == args.end_marker:
            break
        lines.append(line)
    return "".join(lines)


def build_bundle(headers_raw: str) -> dict:
    if not headers_raw.strip():
        raise ValueError("missing browser headers")

    import ytmusicapi

    auth_json = ytmusicapi.setup(headers_raw=headers_raw)
    return {
        "auth_type": "browser",
        "auth_json": auth_json,
        "headers_raw": headers_raw,
    }


def emit_bundle(bundle: dict, output: str | None) -> None:
    payload = json.dumps(bundle)
    if output:
        Path(output).write_text(payload)
        return

    sys.stdout.write(payload)
    sys.stdout.flush()


def main(argv: list[str]) -> int:
    args = parse_args(argv)

    try:
        headers_raw = read_headers(args)
        bundle = build_bundle(headers_raw)
        emit_bundle(bundle, args.output)
        return 0
    except Exception as exc:
        print(f"ytm_setup failed: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

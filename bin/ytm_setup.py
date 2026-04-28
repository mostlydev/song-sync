#!/usr/bin/env python3
"""Interactive YouTube Music browser-auth setup.

This script converts raw browser request headers into the JSON auth bundle
that ytmusicapi expects. Prompts and diagnostics go to stderr. The auth bundle
is written as JSON to stdout by default, or to --output when a caller needs to
keep stdout/stderr attached to the operator's terminal.
"""

import argparse
import json
import shlex
import sys
from pathlib import Path


END_MARKER = "END"


def normalize_curl_to_headers(raw: str) -> str:
    """Convert a `Copy as cURL` blob into a plain `Header: value` block.

    Chrome's modern cURL output puts cookies under `-b 'k=v; ...'` and uses `-H`
    only for non-cookie headers. ytmusicapi's parser only reads `-H` lines, so
    we normalize first. If the input does not look like a cURL invocation we
    return it unchanged so a hand-typed header block still works.
    """
    text = raw.strip()
    looks_like_curl = text.startswith("curl ") or " -H " in text or " -b " in text or "\n-H " in text or "\n-b " in text
    if not looks_like_curl:
        return raw

    flat = text.replace("\\\n", " ").replace("\n", " ")
    try:
        tokens = shlex.split(flat)
    except ValueError:
        return raw

    headers: list[tuple[str, str]] = []
    seen: set[str] = set()
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        if tok in ("-H", "--header") and i + 1 < len(tokens):
            i += 1
            name, sep, value = tokens[i].partition(":")
            if sep and name.strip():
                key = name.strip().lower()
                seen.add(key)
                headers.append((name.strip(), value.strip()))
        elif tok in ("-b", "--cookie") and i + 1 < len(tokens):
            i += 1
            seen.add("cookie")
            headers.append(("cookie", tokens[i].strip()))
        i += 1

    if not headers:
        return raw

    if "cookie" in seen and "x-goog-authuser" not in seen:
        print(
            "ytm_setup: x-goog-authuser missing from request; defaulting to 0 (first signed-in Google account). "
            "Override by editing the headers file and adding `x-goog-authuser: <n>` if you use multiple accounts.",
            file=sys.stderr,
        )
        headers.append(("x-goog-authuser", "0"))

    return "\n".join(f"{k}: {v}" for k, v in headers) + "\n"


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

    normalized = normalize_curl_to_headers(headers_raw)
    auth_json = ytmusicapi.setup(headers_raw=normalized)
    return {
        "auth_type": "browser",
        "auth_json": auth_json,
        "headers_raw": normalized,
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

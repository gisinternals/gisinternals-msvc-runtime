#!/usr/bin/env python3
"""Collect and compare published zlib and Microsoft update metadata."""

import argparse
from datetime import datetime, timezone
import hashlib
import html
from http.client import HTTPException
import json
import os
from pathlib import Path
import re
import sys
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from upstream_microsoft import collect_microsoft


ZLIB_API = "https://api.github.com/repos/madler/zlib"
GITHUB_HOSTS = frozenset({"api.github.com"})
USER_AGENT = "GISInternals upstream update monitor"
JSON_LIMIT = 2 * 1024 * 1024


def check_url(url, allowed_hosts):
    endpoint = urlsplit(url)
    if (endpoint.scheme != "https" or endpoint.hostname not in allowed_hosts
            or endpoint.username is not None or endpoint.password is not None
            or endpoint.port not in (None, 443)):
        raise ValueError(f"Unexpected metadata endpoint: {url}")


class MetadataRedirects(HTTPRedirectHandler):
    def __init__(self, allowed_hosts):
        self.allowed_hosts = allowed_hosts

    def redirect_request(self, request, response, code, message, headers, new_url):
        check_url(new_url, self.allowed_hosts)
        # Preserve HEAD and let urllib set the Host header for the new URL.
        return Request(new_url, headers=request.headers, method=request.get_method())


def fetch_metadata(url, allowed_hosts, method):
    check_url(url, allowed_hosts)
    opener = build_opener(MetadataRedirects(allowed_hosts))
    request = Request(url, headers={"User-Agent": USER_AGENT}, method=method)
    token = os.environ.get("UPSTREAM_GITHUB_TOKEN")
    if token and urlsplit(url).hostname == "api.github.com":
        request.add_unredirected_header("Authorization", f"Bearer {token}")
    with opener.open(request, timeout=30) as response:
        final_url = response.geturl()
        check_url(final_url, allowed_hosts)
        if method == "HEAD":
            return {key.lower(): value for key, value in response.headers.items()}, final_url
        data = response.read(JSON_LIMIT + 1)
        if len(data) > JSON_LIMIT:
            raise ValueError(f"Metadata response exceeded the size limit: {url}")
        return json.loads(data), final_url


def fetch_json(url, allowed_hosts):
    return fetch_metadata(url, allowed_hosts, "GET")


def fetch_head(url, allowed_hosts):
    return fetch_metadata(url, allowed_hosts, "HEAD")


def git_object(value):
    if not isinstance(value, dict) or not re.fullmatch(r"[a-f0-9]{40}|[a-f0-9]{64}", value.get("sha", "")):
        raise ValueError("The upstream zlib Git object has an invalid SHA.")
    return value


def collect_zlib(get_json):
    release, _ = get_json(f"{ZLIB_API}/releases/latest", GITHUB_HOSTS)
    tag = release["tag_name"]
    if not re.fullmatch(r"v[0-9]+(?:\.[0-9]+){1,2}", tag) or release["draft"] or release["prerelease"]:
        raise ValueError("The upstream zlib release did not identify a stable version tag.")

    ref, _ = get_json(f"{ZLIB_API}/git/ref/tags/{tag}", GITHUB_HOSTS)
    if ref["ref"] != f"refs/tags/{tag}":
        raise ValueError("The upstream zlib Git reference does not match the release tag.")
    target = git_object(ref["object"])
    if target["type"] == "tag":
        annotated, _ = get_json(f"{ZLIB_API}/git/tags/{target['sha']}", GITHUB_HOSTS)
        if annotated["tag"] != tag:
            raise ValueError("The annotated zlib tag name does not match the release tag.")
        target = git_object(annotated["object"])
    if target["type"] != "commit":
        raise ValueError("The stable zlib tag does not resolve to a commit.")

    return {
        "tag": tag,
        "commit": target["sha"],
        "releasedAt": release["published_at"],
        "releaseUrl": f"https://github.com/madler/zlib/releases/tag/{tag}",
        "releaseNotesSha256": hashlib.sha256((release.get("body") or "").encode("utf-8")).hexdigest(),
    }


def make_snapshot():
    return {
        "schemaVersion": 1,
        "observedAtUtc": datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
        "sources": {
            "zlib": collect_zlib(fetch_json),
            "microsoft": collect_microsoft(fetch_json, fetch_head),
        },
    }


def field_changes(previous, current, prefix=""):
    for key in sorted(previous.keys() | current.keys()):
        path = f"{prefix}.{key}" if prefix else key
        before, after = previous.get(key), current.get(key)
        if isinstance(before, dict) and isinstance(after, dict):
            yield from field_changes(before, after, path)
        elif before != after or (key in previous) != (key in current):
            yield {"field": path, "before": before, "after": after}


def compare_snapshots(previous, current):
    changes = [] if previous is None else list(field_changes(previous["sources"], current["sources"]))
    status = "baseline" if previous is None else "changed" if changes else "unchanged"
    return {
        "schemaVersion": 1,
        "status": status,
        "previousObservedAtUtc": None if previous is None else previous["observedAtUtc"],
        "observedAtUtc": current["observedAtUtc"],
        "changes": changes,
    }


def read_snapshot(path):
    snapshot = json.loads(path.read_text(encoding="utf-8"))
    if (not isinstance(snapshot, dict) or snapshot.get("schemaVersion") != 1
            or not isinstance(snapshot.get("observedAtUtc"), str)
            or not isinstance(snapshot.get("sources"), dict)
            or not all(isinstance(snapshot["sources"].get(key), dict) for key in ("zlib", "microsoft"))):
        raise ValueError(f"The previous snapshot has an unsupported structure: {path}")
    return snapshot


def summary_for(snapshot, report):
    zlib = snapshot["sources"]["zlib"]
    status = {
        "baseline": "Recorded a baseline. No previous snapshot was available.",
        "unchanged": "No changes since the previous snapshot.",
        "changed": "Upstream metadata changed.",
    }[report["status"]]
    lines = ["# Upstream update report", "", status, "",
             f"Observed at `{snapshot['observedAtUtc']}`.",
             f"- zlib stable release [{zlib['tag']}]({zlib['releaseUrl']}) at `{zlib['commit']}`."]
    microsoft = snapshot["sources"]["microsoft"]
    for key, name in (("vs2022Current", "Visual Studio 2022"), ("vsStable", "Visual Studio Stable")):
        channel = microsoft["visualStudioChannels"][key]
        lines.append(f"- {name} channel `{html.escape(channel['productDisplayVersion'])}`.")
    lines.append("- VC14 x86 and x64 installer links checked by HEAD.")
    if report["changes"]:
        lines.extend(("", "## Changes", ""))
        for change in report["changes"]:
            before = html.escape(json.dumps(change["before"], ensure_ascii=True))
            after = html.escape(json.dumps(change["after"], ensure_ascii=True))
            lines.append(f"- `{change['field']}` changed from <code>{before}</code> to <code>{after}</code>.")
    return "\n".join(lines) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--previous", type=Path, help="Previous snapshot for comparison")
    args = parser.parse_args(argv)
    try:
        previous = read_snapshot(args.previous) if args.previous else None
        current = make_snapshot()
        report = compare_snapshots(previous, current)
        summary = summary_for(current, report)
        args.output_dir.mkdir(parents=True, exist_ok=True)
        for name, value in (("snapshot.json", current), ("changes.json", report)):
            (args.output_dir / name).write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8")
        (args.output_dir / "summary.md").write_text(summary, encoding="utf-8")
        print(summary.rstrip())
    except HTTPError as error:
        print(f"Upstream update collection failed at {error.url}: {error}", file=sys.stderr)
        return 1
    except (OSError, HTTPException, ValueError, KeyError, TypeError) as error:
        print(f"Upstream update collection failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

"""Inspect an AWIeffect simulator run without extracting any artifacts to disk.

Usage: python scripts/ci_report.py 49727105612 [--shard core] [--metrics]
Uses the signed-in gh CLI. No checkout, test results, or runner state are modified.
"""

import argparse
import io
import json
import subprocess
import sys
from collections import Counter
from zipfile import BadZipFile, ZipFile

LIMIT = 8 * 1024 * 1024


def api(url):
    return subprocess.check_output(["gh", "api", url])


def read_member(artifact, filename, crashes=False):
    """Bound both the archive and the selected member, ignoring all other files."""
    if artifact["expired"] or artifact["size_in_bytes"] > LIMIT:
        raise ValueError(f"{artifact['name']} expired or exceeds the 8 MiB report limit")
    with ZipFile(io.BytesIO(api(f"repos/{{owner}}/{{repo}}/actions/artifacts/{artifact['id']}/zip"))) as z:
        candidates = [m for m in z.infolist() if m.filename.split("/")[-1] == filename]
        if len(candidates) != 1 or candidates[0].file_size > LIMIT:
            raise ValueError(f"Expected one small {filename} in {artifact['name']}")
        if crashes:
            signatures = Counter()
            for entry in z.infolist():
                if not entry.filename.endswith(".ips") or entry.file_size > LIMIT:
                    continue
                try:
                    raw = z.read(entry).decode()
                    _, offset = json.JSONDecoder().raw_decode(raw)
                    info = json.loads(raw[offset:].strip() or raw)
                    thread = info["threads"][info["faultingThread"]]
                    queue = str(thread.get("queue", "thread"))[:70]
                    code = info.get("exception", {}).get("type", "unknown")
                    if "--->  Stack Guard" in info.get("vmRegionInfo", ""):
                        code = "stack overflow"
                    images = info.get("usedImages", [])
                    symbols = []
                    for frame in thread.get("frames", []):
                        idx = frame.get("imageIndex", -1)
                        if 0 <= idx < len(images) and images[idx].get("name", "").startswith("AWIeffect"):
                            symbols.append(frame.get("symbol", "unsymbolicated").split("(")[0][:60])
                    signatures[(code, queue, " -> ".join(symbols[:3]))] += 1
                except (ValueError, KeyError, TypeError, IndexError):
                    print("   Unreadable simulator diagnostic", file=sys.stderr)
            for (code, queue, location), total in signatures.most_common(5):
                print(f"    {total}x {code} on {queue} {location}")
        return z.read(candidates[0])


def report(run, shard=None, metrics=False):
    prefix = f"repos/{{owner}}/{{repo}}/actions/runs/{run}"
    meta = json.loads(api(prefix))
    print(run, meta["head_sha"][:8], meta["conclusion"] or meta["status"])
    items = json.loads(api(prefix + "/artifacts?per_page=100"))
    artifacts = {a["name"]: a for a in items["artifacts"]}
    totals = [0, 0, 0]
    count = 0
    for key, artifact in sorted(artifacts.items()):
        if not key.startswith("test-results-"):
            continue
        name = key[len("test-results-"):]
        if shard and name != shard:
            continue
        try:
            summary = json.loads(read_member(artifact, "test-summary.json", crashes=True))
            values = [summary[k] for k in ("passedTests", "failedTests", "skippedTests")]
            print(f"  {name:<16} {values[0]} passed, {values[1]} failed, {values[2]} skipped")
            totals = [a + b for a, b in zip(totals, values)]
            count += 1
            for failure in summary.get("testFailures", [])[:8]:
                print("   ", failure.get("testIdentifierString", "?"), failure.get("failureText", "")[:240])
            log = artifacts.get("test-log-" + name)
            if metrics and log:
                for line in read_member(log, "test.log").decode(errors="replace").splitlines():
                    if any(x in line for x in ("SKIP-INFO PREVIEW", "SKIP-INFO RENDER-SPEED", "SKIP-INFO POOL", "SKIP-INFO TEXT-SIZES")):
                        print("   ", line[:300])
        except (ValueError, KeyError, BadZipFile) as exc:
            print("  ", name, "unavailable", str(exc), file=sys.stderr)
    print(f"Reported only ({count} shards) · {totals[0]} passed, {totals[1]} failed, {totals[2]} skipped")
    if meta["conclusion"] != "success":
        jobs = json.loads(api(prefix + "/jobs?per_page=100"))
        for job in jobs["jobs"]:
            if job["conclusion"] != "success":
                print("  ", job["name"], job["conclusion"] or job["status"], job["html_url"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", type=int)
    parser.add_argument("--shard")
    parser.add_argument("--metrics", action="store_true")
    args = parser.parse_args()
    report(args.run, args.shard, args.metrics)

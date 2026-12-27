#!/usr/bin/env python3
"""Fail when a PR's image changes add a fixable CRITICAL vulnerability.

Usage: scan-image-changes.py <base-ref>

Scans only the images that a changed app gains compared with the base.
A finding that the version in use already has does not block: merging or
not merging makes no difference to it. The weekly scan reports those.
"""

import json
import os
import subprocess
import sys
import tempfile
from functools import cache

APP_IMAGES = os.path.abspath(os.path.join(os.path.dirname(__file__), "app-images.sh"))


def run(*cmd: str, cwd: str | None = None) -> str:
    return subprocess.run(cmd, cwd=cwd, check=True, stdout=subprocess.PIPE, text=True).stdout


def images(root: str, app: str) -> set[str]:
    if not os.path.isfile(f"{root}/{app}/kustomization.yaml"):
        return set()
    return set(run(APP_IMAGES, app, cwd=root).split())


def repo(image: str) -> str:
    """Drop the digest and the tag, keep a registry port."""
    name = image.split("@")[0]
    head, _, last = name.rpartition("/")
    return f"{head}/{last.split(':')[0]}"


@cache
def findings(image: str) -> dict[tuple[str, str], dict]:
    """Fixable CRITICALs by (CVE, package). Honors .trivyignore."""
    report = json.loads(
        run("trivy", "image", "--quiet", "--scanners", "vuln", "--severity", "CRITICAL",
            "--ignore-unfixed", "--format", "json", image)
    )
    return {
        (v["VulnerabilityID"], v["PkgName"]): v
        for result in report.get("Results") or []
        for v in result.get("Vulnerabilities") or []
    }


def table(title: str, rows: list[tuple[str, dict]]) -> list[str]:
    lines = [f"### {title}", "", "| Image | CVE | Package | Installed | Fixed in |", "|---|---|---|---|---|"]
    for image, v in rows:
        cve = f"[{v['VulnerabilityID']}]({v.get('PrimaryURL', '')})"
        lines.append(
            f"| `{image.split('@')[0]}` | {cve} | {v['PkgName']} "
            f"| {v['InstalledVersion']} | {v.get('FixedVersion', '')} |"
        )
    return lines + [""]


def main() -> int:
    base = run("git", "merge-base", sys.argv[1], "HEAD").strip()
    changed = run("git", "diff", "--name-only", base, "HEAD", "--", "kubernetes/apps").split("\n")
    apps = sorted({"/".join(p.split("/")[:4]) for p in changed if p.count("/") >= 4})

    added, existing = {}, {}
    scanned = set()
    with tempfile.TemporaryDirectory() as tmp:
        run("git", "worktree", "add", "--quiet", "--detach", tmp, base)
        try:
            for app in apps:
                old, new = images(tmp, app), images(".", app)
                for image in sorted(new - old):
                    print(f"scan {app}: {image}", flush=True)
                    scanned.add(image)
                    found = findings(image)
                    known = set()
                    if found:  # only then does the old version matter
                        for prev in old:
                            if repo(prev) == repo(image):
                                print(f"  compare with {prev}", flush=True)
                                known |= findings(prev).keys()
                    for key, v in found.items():
                        (existing if key in known else added)[(image, *key)] = (image, v)
        finally:
            run("git", "worktree", "remove", "--force", tmp)

    out = [f"{len(scanned)} new or updated image(s) scanned.", ""]
    if added:
        out += table("Blocking: this change adds these", list(added.values()))
        out += [
            "Leave the PR open and wait for a later release of the image, or accept the "
            "risk: add the CVE to `.trivyignore` with the reason.",
            "",
        ]
    if existing:
        out += table("Not blocking: the version in use has these too", list(existing.values()))
    text = "\n".join(out)
    print(text)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a") as f:
            f.write(text + "\n")
    return 1 if added else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except subprocess.CalledProcessError as e:
        sys.exit(f"::error::Scan did not run, this is not a finding: {' '.join(e.cmd)} failed")

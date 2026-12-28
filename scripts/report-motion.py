"""Publish only verified regressions. A dry run is the default."""
import argparse
import json
import os
import subprocess
from pathlib import Path

TITLE = "Daily UI smoothness regression"


def gh(*args, body=None):
    return subprocess.run(
        ["gh", "issue", *args, "--repo", "jai/prhub"],
        check=True, text=True, input=body, stdout=subprocess.PIPE,
    ).stdout


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("results", type=Path, nargs="+")
    parser.add_argument("--publish", action="store_true")
    args = parser.parse_args()
    findings = []
    for path in args.results:
        result = json.loads(path.read_text())
        for message in result["failures"]:
            findings.append(f"- {path.parent.name} — {message}")
    if not findings:
        return
    run = os.environ.get("GITHUB_RUN_ID", "")
    if args.publish and (os.environ.get("GITHUB_EVENT_NAME") != "schedule" or
                         os.environ.get("GITHUB_REF") != "refs/heads/main" or not run.isdigit()):
        raise SystemExit("Publishing requires a scheduled run on main")
    link = f"https://github.com/jai/prhub/actions/runs/{run}" if run.isdigit() else "Local fixture run"
    body = "\n".join([*findings, "", link, "", "Cosmo, Jai's AI assistant"])
    if not args.publish:
        print(body)
        return
    issues = json.loads(gh("list", "--state", "open", "--search", f'in:title "{TITLE}"', "--json", "title,number"))
    matches = [item["number"] for item in issues if item["title"] == TITLE]
    if len(matches) > 1:
        raise SystemExit("Multiple matching issues")
    if matches:
        gh("edit", str(matches[0]), "--body-file", "-", body=body)
    else:
        gh("create", "--title", TITLE, "--body-file", "-", body=body)


if __name__ == "__main__":
    main()

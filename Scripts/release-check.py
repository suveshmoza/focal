"""Build a local candidate, keeping evidence even when one of the checks fails."""
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

DIST = Path("dist")
QUALITY = Path(".build/quality")
STEPS = ("check", "sandbox-check", "volume-check", "analyze", "address", "thread",
         "ui-check", "accessibility-check", "visual-check", "stress-check", "performance-check", "dmg", "launch-smoke")


def run(step, folder):
    print(f"Running make {step}", flush=True)
    with (folder / f"{step}.log").open("w") as log:
        process = subprocess.Popen(["make", "-s", step], stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True, errors="replace")
        for line in process.stdout:
            print(line, end="", flush=True)
            log.write(line)
        return process.wait() == 0


def capture(*cmd):
    return subprocess.check_output(cmd, text=True).strip()


def inputs():
    # Detect branch changes and edits even if the checkout was already dirty.
    revision = capture("git", "rev-parse", "HEAD")
    paths = ("Makefile", "Config", "Focal", "Focal.xcodeproj", "Tests", "UITests", "Scripts")
    delta = subprocess.check_output(["git", "diff", "--no-ext-diff", "--binary", "HEAD", "--", *paths])
    files = subprocess.check_output(["git", "ls-files", "-z", "--others", "--exclude-standard", "--", *paths])
    signature = hashlib.sha256(delta)
    for path in files.split(b"\0"):
        if path:
            signature.update(path)
            signature.update(hashlib.sha256(Path(os.fsdecode(path)).read_bytes()).digest())
    return revision, signature.digest() if delta or files else None


def report(folder, results, initial, changed):
    revision = initial[0][:12]
    if initial[1]:
        revision += " with local changes"
    host = " · ".join([capture("sysctl", "-n", "hw.model"), capture("uname", "-m"),
                       "macOS " + capture("sw_vers", "-productVersion"),
                       capture("xcodebuild", "-version").splitlines()[0]])
    lines = ["# Focal release report", "", "**Publication blocked pending manual review**", "",
             f"Built {datetime.now(timezone.utc):%Y-%m-%d %H:%M UTC} from `{revision}`", "", host, "",
             "| Check | Result |", "| --- | --- |"]
    for step in STEPS:
        status = {True: "Passed", False: "**Failed**", None: "Pending"}[results.get(step)]
        lines.append(f"| `make {step}` | {status} |")
    if changed:
        lines += ["", "**Inputs changed during this run. Discard these artifacts and rerun the checks.**"]
    if results.get("dmg"):
        with (DIST / "Focal.app/Contents/Info.plist").open("rb") as stream:
            version = plistlib.load(stream)["CFBundleShortVersionString"]
        checksum = (DIST / "Focal-macOS.dmg.sha256").read_text().strip()
        style = "Finder" if os.getenv("FOCAL_DMG_STYLE", "finder") == "finder" else "plain"
        lines += ["", "## Local installer", "", f"Focal {version} · Universal ad-hoc build with {style} layout.",
                  "", "```text", checksum, "```"]
    if results.get("launch-smoke"):
        launch = (folder / "launch-smoke.log").read_text().splitlines()
        lines += ["", "## Isolated Release launches", "",
                  "Three launches of a re-signed copy with private settings, no Finder associations and an empty catalog.", "",
                  "```text", *[line for line in launch if line.startswith(("Launch ", "Median:"))], "```"]
    lines += ["", "## Interface checks"]
    if results.get("ui-check"):
        cases = (folder / "ui-check.log").read_text().count("]' passed (")
        lines += ["", f"{cases} UI journeys passed."]
        warnings = (folder / "ui-check.log").read_text().count("Investigate ways to avoid priority inversions")
        if warnings:
            lines += ["", f"Inspect {warnings} thread priority warnings in the UI test log and XCTest result bundle."]
    if results.get("accessibility-check"):
        audit = (folder / "accessibility-check.log").read_text()
        counts = re.findall(r"Accessibility: .+?, (\d+) advisory", audit)
        if counts:
            lines += ["", f"Review {sum(map(int, counts))} advisory observations across {len(counts)} scenes in the XCTest attachments."]
    if results.get("visual-check"):
        visual = (folder / "visual-check.log").read_text()
        diffs = re.findall(r"([\d.]+)% changed", visual)
        if "::warning::No reviewed" in visual:
            lines += ["", "Compared regional layouts against macOS 27. Review the captures on this OS before publishing."]
        elif diffs:
            lines += ["", f"Compared {len(diffs)} captures. Largest difference {max(map(float, diffs)):.3f}%."]
    if results.get("stress-check"):
        lines += ["", "## Interaction stress", "", "```text",
                  (QUALITY / "stress-check.log").read_text().strip(), "```"]
    if results.get("performance-check"):
        data = json.loads((QUALITY / "performance/results.json").read_text())
        lines += ["", "## Performance", "", "Three-run medians. Scroll layout excludes thumbnail decoding.", "",
                  "| Measurement | Median |", "| --- | ---: |"]
        for key, value in data["medians"].items():
            lines.append(f"| `{key}` | {value} |")
        if not data["comparable"]:
            lines += ["", "Trend only. Reference hardware or software differs."]
        for key, title in (("regressions", "Review changes over 10%"), ("missed_targets", "Missed targets")):
            if data[key]:
                lines += ["", title, ""] + [f"- `{name}`" for name in data[key]]
    lines += ["", "## Publication checklist", "", "Complete the manual checks in `docs/RELEASE.md`.",
              "Resolve licensing separately before publication. Confirm installer behavior on a clean Mac,",
              "Finder permissions, accessibility, Intel and macOS 14 coverage, endurance, and hosted CI results.",
              "", f"Local logs are in `{folder}`. No release was published."]
    (DIST / "release-report.md").write_text("\n".join(lines) + "\n")


def main():
    DIST.mkdir(exist_ok=True)
    QUALITY.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="candidate-", dir=QUALITY))
    initial = inputs()
    results = {}
    report(folder, results, initial, False)
    for step in STEPS:
        if step == "launch-smoke" and not results["dmg"]:
            break  # Never launch a leftover candidate after a failed package step.
        results[step] = run(step, folder)
        changed = inputs() != initial
        report(folder, results, initial, changed)
        if changed:
            sys.exit("Candidate inputs changed during verification.")
    print("Review dist/release-report.md")
    if not all(results.values()):
        sys.exit("One or more automated checks failed.")


if __name__ == "__main__":
    main()

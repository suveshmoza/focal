"""Summarize three optimized fixture runs, retaining each sample for comparison."""
import argparse
import json
from pathlib import Path
import re
import statistics
import subprocess
import sys

# Every metric is smaller-is-better. Layout excludes asynchronous image work.
METRICS = {
    "cold_index_s": (r"cold index ([0-9.]+) s", 5),
    "first_page_ms": (r"first-page ([0-9.]+) ms", 3),
    "rescan_s": (r"warm reconcile ([0-9.]+) s", 2.5),
    "index_peak_MiB": (r"peak RSS ([0-9.]+) MiB", None),
    "select_main_ms": (r"photos: ([0-9.]+) ms on main", 50),
    "select_total_s": (r"main, ([0-9.]+) s to resolve", 0.25),
    "first_thumbnail_s": (r"new window: ([0-9.]+) s", 0.1),
    "grid_median_ms": (r"median ([0-9.]+) ms", 5),
    "grid_p95_ms": (r"p95 ([0-9.]+) ms", 10),
    "thumbnail_s": (r"thumbnail in ([0-9.]+) s", None),
    "preview_s": (r"viewer preview ([0-9.]+) s", 0.1),
    "crop_export_s": (r"crop and export ([0-9.]+) s", None),
}


def parse(log):
    values = {}
    for name, (pattern, _) in METRICS.items():
        match = re.search(pattern, log)
        if not match:
            raise ValueError("Missing benchmark measurement for " + name)
        values[name] = float(match[1])
    grid, images = re.findall(r"(\d+)\s+maximum resident set size", log)
    values.update(grid_peak_MiB=round(int(grid) / 2**20, 2), images_peak_MiB=round(int(images) / 2**20, 2))
    return values


def capture(*command):
    return subprocess.check_output(command, text=True).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, default=Path(".build/quality/performance"))
    parser.add_argument("--summarize", action="store_true", help="Read existing logs only")
    parser.add_argument("--reference", type=Path, default=Path("Tests/PerformanceBaseline.json"))
    parser.add_argument("--enforce", action="store_true", help="Require comparable hardware and no regression over 10%%")
    args = parser.parse_args()
    args.directory.mkdir(parents=True, exist_ok=True)
    machine = {"model": capture("sysctl", "-n", "hw.model"), "memory": int(capture("sysctl", "-n", "hw.memsize")),
               "os": capture("sw_vers", "-buildVersion"), "arch": capture("uname", "-m"),
               "toolchain": capture("xcodebuild", "-version").replace("\n", " ")}
    samples = []
    for number in range(1, 4):
        path = args.directory / f"{number}.log"
        if not args.summarize:
            print(f"Running sample {number}/3", flush=True)
            with path.open("w") as log:
                for cmd in (["make", "-s", "benchmark"], ["/usr/bin/time", "-l", ".build/checks/images"]):
                    result = subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT)
                    if result.returncode:
                        print(path.read_text(), file=sys.stderr, end="")
                        sys.exit(f"Performance sample {number} failed with exit code {result.returncode}.")
        samples.append(parse(path.read_text()))
    medians = {name: statistics.median(run[name] for run in samples) for name in samples[0]}
    reference = json.loads(args.reference.read_text()) if args.reference.exists() else {}
    comparable = machine == reference.get("machine")
    regressed, missed = [], []
    print("Three-run medians. " + ("Reference hardware matched." if comparable else "Trend only, different host."))
    for key, value in medians.items():
        target = METRICS.get(key, (None, None))[1]
        change = ""
        if target is not None and value > target:
            missed.append(key)
        if comparable:
            base = reference["medians"][key]
            change = f"{value / base - 1:+.1%}" if base else "n/a"
            if base and value > 1.1 * base:
                regressed.append(key)
        print(f"{key:22} {value:9.3f} {change:>9}" + (f"   target <= {target}" if target else ""))
    result = dict(machine=machine, samples=samples, medians=medians, comparable=comparable,
                  regressions=regressed, missed_targets=missed)
    (args.directory / "results.json").write_text(json.dumps(result, indent=2) + "\n")
    if regressed:
        print("Check regressions over 10% on an idle reference Mac: " + ", ".join(regressed))
    if args.enforce and (not comparable or regressed):
        sys.exit("Performance gate failed. See results.json.")


if __name__ == "__main__":
    main()

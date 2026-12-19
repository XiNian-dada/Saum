"""Compare isolated Saum idle_profile logs from the same Mac against prior runs."""
import argparse
import json
import math
import re
from pathlib import Path
from statistics import median

PHASES = ("idle_profile_base", "idle_profile_enhanced")
# Absolute noise floors are important when a reference has almost no CPU load.
TOLERANCE = {"cpuPercent": (0.35, 0.5), "childCPUPercent": (0.35, 0.5),
             "footprintMB": (0.2, 12.0), "wakeupsPerSecond": (0.35, 1.0)}


def profile(path):
    lines = path.read_text().splitlines()
    reports = [json.loads(line.split(" ", 1)[1]) for line in lines if line.startswith("UI_BENCH_JSON ")]
    if len(reports) != 1 or "UI_BENCH_RESULT exitStatus=0" not in lines:
        raise ValueError(f"{path} must contain one successful benchmark")
    report = reports[0]
    if report["filter"] != "idle_profile" or report["summary"] != {"passed": 2, "skipped": 0, "failed": 0}:
        raise ValueError(f"{path} is not a complete idle_profile")
    metrics = {row["name"]: row for row in report["metrics"]}
    if set(metrics) != set(PHASES) or len(report["metrics"]) != 2:
        raise ValueError(f"{path} has missing or duplicate measurements")
    for phase in PHASES:
        row = metrics[phase]
        matches = [m for line in lines if (m := re.fullmatch(
            rf"IDLE_PROFILE phase={phase} wakeupsPerSecond=(\S+) notchPanel=(true|false)", line))]
        if len(matches) != 1 or not 59.9 <= row["wallSeconds"] <= 66:
            raise ValueError(f"{path} has an invalid sampling window for {phase}")
        row["wakeupsPerSecond"] = float(matches[0][1])
        expected_panel = phase.endswith("enhanced") and report["environment"]["hasHardwareNotch"]
        if (matches[0][2] == "true") != expected_panel:
            raise ValueError(f"{path} has an unexpected panel state")
        if any(not math.isfinite(row[k]) or row[k] < 0 for k in TOLERANCE):
            raise ValueError(f"{path} has invalid metrics")
    return report["environment"], metrics


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("references", type=Path, nargs="+")
    args = parser.parse_args()
    try:
        env, current = profile(args.candidate)
        references = [profile(path) for path in args.references]
    except (OSError, ValueError, TypeError, KeyError) as error:
        parser.error(f"Invalid idle profile: {error}")
    if any(previous != env for previous, _ in references):
        parser.error("Use logs with matching OS, architecture and display configuration")
    passed = True
    for phase in PHASES:
        for metric, (fraction, margin) in TOLERANCE.items():
            baseline = median(result[phase][metric] for _, result in references)
            ceiling = baseline + max(baseline * fraction, margin)
            observed = current[phase][metric]
            ok = observed <= ceiling
            print(f"{'PASS' if ok else 'FAIL'} {phase} {metric} {baseline:.3f} -> {observed:.3f} (limit {ceiling:.3f})")
            passed = passed and ok
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())

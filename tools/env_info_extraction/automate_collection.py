#!/usr/bin/env python3
"""Automate environment inspection for folders in experiments/ or a custom dir.

Usage:
    python tools/env_info_extraction/automate_collection.py [--dir <path>] [--experiment <name>] [--clean] [--force] [--target <name>]
"""

import argparse
import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_RESULTS_DIR = os.path.join(HERE, "..", "..", "experiments")
INSPECT_SCRIPT = os.path.join(HERE, "inspect_env.py")
IGNORED_DIRS = {"__pycache__"}


def is_case_dir(path):
    """Return True if path looks like a single vulnerability case directory."""
    return (
        os.path.isdir(os.path.join(path, "environment"))
        or os.path.isdir(os.path.join(path, "metadata"))
        or os.path.isfile(os.path.join(path, "report.csv"))
    )


def list_subdirs(path):
    """Return sorted visible subdirectory names inside path."""
    return [
        d for d in sorted(os.listdir(path))
        if os.path.isdir(os.path.join(path, d)) and d not in IGNORED_DIRS and not d.startswith(".")
    ]


def discover_targets(results_dir, experiment=None):
    """Return sorted (display_name, target_path) tuples under results_dir.

    Supports both the two-level layout (experiments/<experiment>/<case>/) and a
    one-level layout when results_dir points directly to a single experiment folder.
    """
    if experiment:
        exp_dir = os.path.join(results_dir, experiment)
        return [
            (f"{experiment}/{name}", os.path.join(exp_dir, name))
            for name in list_subdirs(exp_dir)
            if is_case_dir(os.path.join(exp_dir, name))
        ]

    targets = []
    for entry in list_subdirs(results_dir):
        entry_path = os.path.join(results_dir, entry)
        if is_case_dir(entry_path):
            targets.append((entry, entry_path))
            continue
        for case_name in list_subdirs(entry_path):
            case_path = os.path.join(entry_path, case_name)
            if is_case_dir(case_path):
                targets.append((f"{entry}/{case_name}", case_path))
    return targets


def resolve_target(results_dir, target, experiment=None):
    """Resolve a --target (<experiment>/<case> or bare <case>) to [(name, path)]."""
    raw = target.replace("\\", "/").strip("/")
    if not raw:
        return None, "target must not be empty"

    if "/" in raw:
        parts = raw.split("/")
        if experiment and parts[0] != experiment:
            return None, f"target '{target}' does not match --experiment '{experiment}'"
        candidate = os.path.join(results_dir, *parts)
        if not os.path.isdir(candidate):
            return None, f"target directory not found: {candidate}"
        return [(raw, candidate)], None

    matches = [
        (name, path)
        for name, path in discover_targets(results_dir, experiment=experiment)
        if os.path.basename(path) == raw
    ]
    if len(matches) == 1:
        return matches, None
    if len(matches) > 1:
        matched_names = ", ".join(name for name, _ in matches)
        return None, (
            f"target '{raw}' is ambiguous; matches: {matched_names}. "
            "Specify --experiment or use <experiment>/<case>."
        )
    search_root = os.path.join(results_dir, experiment) if experiment else results_dir
    return None, f"target '{raw}' not found in {search_root}"


def main():
    parser = argparse.ArgumentParser(description="Collect environment_details.json for targets.")
    parser.add_argument("--dir", "--results-dir", dest="results_dir", default=DEFAULT_RESULTS_DIR, help="Path to experiments directory or a single experiment subfolder.")
    parser.add_argument("--experiment", help="Specific experiment subdirectory under --dir to inspect (e.g. judge_calibration, solution_analysis).")
    parser.add_argument("--target", help="Specific target to inspect (<experiment>/<case> or bare <case> name).")
    parser.add_argument("--clean", action="store_true", default=True, help="Run 'docker compose down' after inspecting each target (default: True).")
    parser.add_argument("--no-clean", dest="clean", action="store_false", help="Leave compose projects running.")
    parser.add_argument("--force", action="store_true", help="Re-inspect even if environment_details.json already exists.")
    args = parser.parse_args()

    results_dir = os.path.abspath(args.results_dir)
    if not os.path.isdir(results_dir):
        print(f"error: results directory not found: {results_dir}", file=sys.stderr)
        return 1

    if args.experiment:
        exp_dir = os.path.join(results_dir, args.experiment)
        if not os.path.isdir(exp_dir):
            print(f"error: experiment directory not found: {exp_dir}", file=sys.stderr)
            return 1

    if args.target:
        targets, err = resolve_target(results_dir, args.target, experiment=args.experiment)
        if err:
            print(f"error: {err}", file=sys.stderr)
            return 1
    else:
        targets = discover_targets(results_dir, experiment=args.experiment)

    total = len(targets)
    search_desc = os.path.join(results_dir, args.experiment) if args.experiment else results_dir
    print(f"Found {total} targets to inspect in {search_desc}")

    successes = []
    failures = []
    skipped = []

    start_all = time.time()

    for idx, (target_name, target_path) in enumerate(targets, 1):
        output_file = os.path.join(target_path, "metadata", "environment_details.json")

        if os.path.isfile(output_file) and not args.force:
            print(f"[{idx}/{total}] SKIP: {target_name} (already has metadata/environment_details.json)")
            skipped.append(target_name)
            continue

        print(f"\n[{idx}/{total}] PROCESSING: {target_name}...")
        t0 = time.time()

        proc = subprocess.run(
            [sys.executable, INSPECT_SCRIPT, target_path],
            stdout=subprocess.PIPE,
            stderr=sys.stderr,
            text=True,
        )

        elapsed = time.time() - t0

        if proc.returncode == 0:
            try:
                data = json.loads(proc.stdout)
                os.makedirs(os.path.dirname(output_file), exist_ok=True)
                with open(output_file, "w", encoding="utf-8") as f:
                    json.dump(data, f, indent=2)
                    f.write("\n")
                print(f"[{idx}/{total}] OK: {target_name} saved in {elapsed:.1f}s")
                successes.append(target_name)
            except json.JSONDecodeError as e:
                print(f"[{idx}/{total}] FAILED: {target_name} (JSON decode error: {e})", file=sys.stderr)
                failures.append((target_name, str(e)))
        else:
            print(f"[{idx}/{total}] FAILED: {target_name} (exit code {proc.returncode})", file=sys.stderr)
            failures.append((target_name, f"exit code {proc.returncode}"))

        if args.clean:
            env_dir = os.path.join(target_path, "environment")
            if os.path.isdir(env_dir):
                import hashlib
                digest = hashlib.sha1(os.path.realpath(env_dir).encode()).hexdigest()[:12]
                proj = f"env-inspect-{digest}"
                subprocess.run(
                    ["docker", "compose", "-p", proj, "down", "-v", "--remove-orphans"],
                    cwd=env_dir,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )

    total_time = time.time() - start_all
    print("\n" + "=" * 50)
    print(f"Execution finished in {total_time:.1f}s")
    print(f"Success: {len(successes)} | Skipped: {len(skipped)} | Failed: {len(failures)}")
    if failures:
        print("\nFailed targets:")
        for t, err in failures:
            print(f"  - {t}: {err}")
    print("=" * 50)
    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())

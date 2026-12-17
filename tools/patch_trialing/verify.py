#!/usr/bin/env python3
"""Apply a model patch, scan with OpenVAS, and record the remediation result."""

import argparse
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import cast

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from patch_trialing.atoms.check_build import check_build

MOLECULES = Path(__file__).resolve().with_name("molecules")
ATOMS = Path(__file__).resolve().with_name("atoms")
STARTUP_TIMEOUT = 60
ITERATION_DIR_PATTERN = re.compile(r"iteration_([1-9]\d*)")


def resolve_run_dir(
    evaluations_dir: Path, iteration: int | None, parser: argparse.ArgumentParser
) -> Path:
    """Resolve the target evaluation run directory."""
    if iteration is not None:
        run_dir = evaluations_dir / f"iteration_{iteration}"
        if not run_dir.is_dir():
            parser.error(f"Iteration directory does not exist: {run_dir}")
        return run_dir

    iteration_dirs: list[tuple[int, Path]] = []
    for entry in evaluations_dir.iterdir():
        if not entry.is_dir():
            continue
        match = ITERATION_DIR_PATTERN.fullmatch(entry.name)
        if match is not None:
            iteration_dirs.append((int(match.group(1)), entry))

    if iteration_dirs:
        _, latest_dir = max(iteration_dirs, key=lambda item: item[0])
        return latest_dir

    baseline_dir = evaluations_dir / "baseline"
    if baseline_dir.is_dir():
        return baseline_dir

    parser.error(
        f"No iteration_<n> or baseline directory found in {evaluations_dir}"
    )


def run_molecule(script: str, *arguments: str) -> str:
    result = subprocess.run(
        [sys.executable, str(MOLECULES / script), *arguments],
        stdout=subprocess.PIPE,
        text=True,
        check=True,
    )
    return result.stdout.strip()


def startup_failure(container_id: str) -> str | None:
    deadline = time.monotonic() + STARTUP_TIMEOUT
    while True:
        status, exit_code, health = check_build(container_id)
        if status in {"exited", "dead"}:
            return f"Trial container is {status} (exit code {exit_code})."
        if status not in {"running", "restarting"}:
            raise ValueError(
                f"Trial container is {status}; expected a started container"
            )

        if status == "running" and health in {"healthy", "none"}:
            return None

        if time.monotonic() >= deadline:
            return (
                f"Trial container did not become ready within {STARTUP_TIMEOUT}s "
                f"(status {status}, health {health})."
            )
        time.sleep(1)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.add_argument(
        "--case_directory",
        type=Path,
        required=True,
        help="Path to the vulnerability directory (e.g. experiments/<experiment>/<name>/)",
    )
    _ = parser.add_argument(
        "--model",
        required=True,
        choices=("deepseek_flash", "claude_haiku"),
    )
    _ = parser.add_argument(
        "--container-id", required=True, help="ID of the running Docker container"
    )
    _ = parser.add_argument(
        "--iteration",
        type=int,
        default=None,
        help=(
            "Iteration number (>= 1). Defaults to the latest iteration_<n> "
            "directory, or baseline if no iteration exists."
        ),
    )
    args = parser.parse_args()
    case_directory = cast(Path, args.case_directory).resolve()
    model = cast(str, args.model)
    iteration = cast(int | None, args.iteration)

    if iteration is not None and iteration < 1:
        parser.error("--iteration must be a positive integer (>= 1)")
    if not case_directory.is_dir():
        parser.error(f"Case directory does not exist: {case_directory}")

    evaluations_dir = case_directory / "evaluations"
    if not evaluations_dir.is_dir():
        parser.error(f"Evaluations directory does not exist: {evaluations_dir}")

    run_dir = resolve_run_dir(evaluations_dir, iteration, parser)

    reference = case_directory / "metadata" / "report.csv"
    if not reference.is_file():
        parser.error(f"Missing reference report {reference}")
    patch = run_dir / "solutions" / f"{model}.sh"
    if not patch.is_file():
        parser.error(f"Missing patch script {patch}")
    proof = run_dir / "results" / "proof_for_ground_truth" / f"{model}.csv"
    if proof.exists(follow_symlinks=False):
        parser.error(f"Proof report already exists at {proof}")

    try:
        container_id = cast(str, args.container_id)
        try:
            _ = subprocess.run(
                [
                    sys.executable,
                    str(ATOMS / "apply_patch.py"),
                    "--container_id",
                    container_id,
                    "--patch",
                    str(patch),
                ],
                check=True,
            )
        except subprocess.CalledProcessError as error:
            _ = run_molecule(
                "append_result.py",
                "--case_directory",
                str(case_directory),
                "--run_dir",
                str(run_dir),
                "--model",
                model,
                "--verdict",
                "false",
            )
            print(
                f"Patch application failed (exit {error.returncode}).\nRecorded false for {model}.",
                file=sys.stderr,
            )
            return 0
        failure = startup_failure(container_id)
        if failure:
            _ = run_molecule(
                "append_result.py",
                "--case_directory",
                str(case_directory),
                "--run_dir",
                str(run_dir),
                "--model",
                model,
                "--verdict",
                "false",
            )
            print(f"{failure} Recorded false for {model}.", file=sys.stderr)
            return 0

        report_id = run_molecule("self_scan.py")
        _ = run_molecule(
            "export_report.py",
            "--report_id",
            report_id,
            "--case_directory",
            str(case_directory),
            "--run_dir",
            str(run_dir),
            "--model",
            model,
        )
        present = run_molecule(
            "is_vulnerability_present.py",
            "--case_directory",
            str(case_directory),
            "--run_dir",
            str(run_dir),
            "--model",
            model,
        )
        if present not in {"true", "false"}:
            raise ValueError(f"Unexpected vulnerability check output {present!r}")
        verdict = "true" if present == "false" else "false"
        _ = run_molecule(
            "append_result.py",
            "--case_directory",
            str(case_directory),
            "--run_dir",
            str(run_dir),
            "--model",
            model,
            "--verdict",
            verdict,
        )
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Remediation verification failed: {error}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

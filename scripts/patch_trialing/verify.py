#!/usr/bin/env python3
"""Apply a model patch, scan with OpenVAS, and record the remediation result."""

import argparse
import subprocess
import sys
import time
from pathlib import Path
from typing import cast

from atoms.check_build import check_build
from atoms.check_service import check_service

MOLECULES = Path(__file__).resolve().with_name("molecules")
ATOMS = Path(__file__).resolve().with_name("atoms")
STARTUP_TIMEOUT = 60


def run_molecule(script: str, *arguments: str) -> str:
    result = subprocess.run(
        [sys.executable, str(MOLECULES / script), *arguments],
        stdout=subprocess.PIPE,
        text=True,
        check=True,
    )
    return result.stdout.strip()


def startup_failure(container_id: str, service_check: str | None) -> str | None:
    deadline = time.monotonic() + STARTUP_TIMEOUT
    while True:
        status, exit_code, health = check_build(container_id)
        if status in {"exited", "dead"}:
            return f"Trial container is {status} (exit code {exit_code})."
        if status not in {"running", "restarting"}:
            raise ValueError(
                f"Trial container is {status}; expected a started container"
            )

        if status == "running":
            if health == "healthy":
                return None
            if health == "none" and (
                service_check is None or check_service(container_id, service_check)
            ):
                return None

        if time.monotonic() >= deadline:
            if status == "running" and health == "none":
                return f"Application service check failed for {STARTUP_TIMEOUT}s."
            return (
                f"Trial container did not become ready within {STARTUP_TIMEOUT}s "
                f"(status {status}, health {health})."
            )
        time.sleep(1)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.add_argument(
        "filepath", type=Path, help="Case directory containing report.csv"
    )
    _ = parser.add_argument("model", choices=("deepseek_flash", "claude_haiku"))
    _ = parser.add_argument(
        "--container-id", required=True, help="ID of the running Docker container"
    )
    _ = parser.add_argument(
        "--service-check",
        help="Optional readiness command for containers without a Docker health check",
    )
    args = parser.parse_args()
    filepath = cast(Path, args.filepath).absolute()
    model = cast(str, args.model)

    reference = filepath / "report.csv"
    if not reference.is_file():
        parser.error(f"Missing reference report {reference}")
    patch = filepath / "patches" / f"{model}.sh"
    if not patch.is_file():
        parser.error(f"Missing patch script {patch}")
    proof = filepath / "results" / "proof" / f"{model}.csv"
    if proof.exists(follow_symlinks=False):
        parser.error(f"Proof report already exists at {proof}")

    try:
        container_id = cast(str, args.container_id)
        try:
            _ = subprocess.run(
                [
                    sys.executable,
                    str(ATOMS / "apply_patch.py"),
                    container_id,
                    str(patch),
                ],
                check=True,
            )
        except subprocess.CalledProcessError as error:
            _ = run_molecule("append_result.py", str(filepath), model, "false")
            print(
                f"Patch application failed (exit {error.returncode}).\nRecorded false for {model}.",
                file=sys.stderr,
            )
            return 0
        failure = startup_failure(container_id, cast(str | None, args.service_check))
        if failure:
            _ = run_molecule("append_result.py", str(filepath), model, "false")
            print(f"{failure} Recorded false for {model}.", file=sys.stderr)
            return 0

        report_id = run_molecule("self_scan.py")
        _ = run_molecule("export_report.py", report_id, str(filepath), model)
        present = run_molecule("is_vulnerability_present.py", str(filepath), model)
        if present not in {"true", "false"}:
            raise ValueError(f"Unexpected vulnerability check output {present!r}")
        verdict = "true" if present == "false" else "false"
        _ = run_molecule("append_result.py", str(filepath), model, verdict)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Remediation verification failed: {error}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

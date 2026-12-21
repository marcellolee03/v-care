#!/usr/bin/env python3
"""Run patch generation and judging for a case, then print judgement.json."""

import argparse
import json
import subprocess
import sys
from pathlib import Path
from typing import cast

HERE = Path(__file__).resolve().parent


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.add_argument(
        "--case_directory",
        type=Path,
        required=True,
        help="Path to the vulnerability directory (e.g. experiments/<experiment>/<name>/)",
    )
    _ = parser.add_argument(
        "--iteration",
        type=int,
        default=None,
        help="Iteration number (>= 1). Defaults to baseline when omitted.",
    )
    args = parser.parse_args()

    case_dir = cast(Path, args.case_directory).resolve()
    iteration = cast(int | None, args.iteration)

    if iteration is not None and iteration < 1:
        parser.error("--iteration must be a positive integer (>= 1)")
    if not case_dir.is_dir():
        parser.error(f"case directory does not exist: {case_dir}")

    shared_args = ["--case_directory", str(case_dir)]
    if iteration is not None:
        shared_args.extend(["--iteration", str(iteration)])

    for script_name in ("generate_patches.py", "ask_judge.py"):
        script_path = HERE / script_name
        try:
            _ = subprocess.run(
                [sys.executable, str(script_path), *shared_args],
                check=True,
            )
        except subprocess.CalledProcessError as error:
            parser.exit(
                error.returncode,
                f"{script_name} failed (exit {error.returncode})\n",
            )

    run_dir = case_dir / "evaluations" / (
        f"iteration_{iteration}" if iteration is not None else "baseline"
    )
    solutions_details_path = run_dir / "solutions" / "details.json"
    results_details_path = run_dir / "results" / "details.json"
    for details_path in (solutions_details_path, results_details_path):
        if not details_path.is_file():
            parser.exit(1, f"details file not found: {details_path}\n")

    solutions_details = cast(
        dict[str, object], json.loads(solutions_details_path.read_text(encoding="utf-8"))
    )
    results_details = cast(
        dict[str, object], json.loads(results_details_path.read_text(encoding="utf-8"))
    )

    solutions_total = cast(float, solutions_details["total_response_time_seconds"])
    results_total = cast(float, results_details["total_response_time_seconds"])
    solutions_models = cast(dict[str, float], solutions_details["models"])
    results_models = cast(dict[str, float], results_details["models"])

    combined_models: dict[str, float] = {}
    for model_name, elapsed in (*solutions_models.items(), *results_models.items()):
        combined_models[model_name] = round(
            combined_models.get(model_name, 0.0) + elapsed, 2
        )

    combined_details = {
        "total_response_time_seconds": round(solutions_total + results_total, 2),
        "models": combined_models,
    }
    _ = (run_dir / "details.json").write_text(
        json.dumps(combined_details, indent=2) + "\n", encoding="utf-8"
    )

    judgement_path = run_dir / "results" / "judgement.json"
    if not judgement_path.is_file():
        parser.exit(1, f"judgement file not found: {judgement_path}\n")

    print(judgement_path.read_text(encoding="utf-8"), end="")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

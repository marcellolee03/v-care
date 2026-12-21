#!/usr/bin/env python3
"""Run the full patch trialing pipeline with up to 3 reiterations."""

import argparse
import json
import subprocess
import sys
from pathlib import Path
from typing import cast

HERE = Path(__file__).resolve().parent
MAX_ITERATIONS = 3


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.add_argument(
        "--case_directory",
        type=Path,
        required=True,
        help="Path to the vulnerability directory (e.g. experiments/<experiment>/<name>/)",
    )
    args = parser.parse_args()

    case_dir = cast(Path, args.case_directory).resolve()
    if not case_dir.is_dir():
        parser.error(f"case directory does not exist: {case_dir}")

    reduced_pipeline_script = HERE / "run_reduced_pipeline.py"
    define_winner_script = HERE / "define_winner.py"
    evaluations_dir = case_dir / "evaluations"

    executed_run_dirs: list[Path] = []
    iterations: tuple[int | None, ...] = (None, *range(1, MAX_ITERATIONS + 1))

    for iteration in iterations:
        cmd = [
            sys.executable,
            str(reduced_pipeline_script),
            "--case_directory",
            str(case_dir),
        ]
        if iteration is not None:
            cmd.extend(["--iteration", str(iteration)])

        try:
            result = subprocess.run(
                cmd,
                stdout=subprocess.PIPE,
                text=True,
                check=True,
            )
        except subprocess.CalledProcessError as error:
            parser.exit(
                error.returncode,
                f"run_reduced_pipeline.py failed (exit {error.returncode})\n",
            )

        run_dir = evaluations_dir / (
            f"iteration_{iteration}" if iteration is not None else "baseline"
        )
        executed_run_dirs.append(run_dir)

        try:
            parsed = json.loads(result.stdout)
        except json.JSONDecodeError as error:
            parser.exit(
                1,
                f"failed to parse judgement JSON from run_reduced_pipeline.py: {error}\n",
            )

        if not isinstance(parsed, list):
            parser.exit(
                1,
                "expected judgement JSON from run_reduced_pipeline.py to be a list\n",
            )

        judgements = cast(list[dict[str, object]], parsed)
        if any(entry.get("fixes_vulnerability") is True for entry in judgements):
            break

    try:
        _ = subprocess.run(
            [
                sys.executable,
                str(define_winner_script),
                "--case_directory",
                str(case_dir),
            ],
            check=True,
        )
    except subprocess.CalledProcessError as error:
        parser.exit(
            error.returncode,
            f"define_winner.py failed (exit {error.returncode})\n",
        )

    total_response_time = 0.0
    combined_models: dict[str, float] = {}
    for run_dir in executed_run_dirs:
        details_path = run_dir / "details.json"
        if not details_path.is_file():
            parser.exit(1, f"details file not found: {details_path}\n")

        details = cast(
            dict[str, object], json.loads(details_path.read_text(encoding="utf-8"))
        )
        run_total = cast(float, details["total_response_time_seconds"])
        run_models = cast(dict[str, float], details["models"])

        total_response_time += run_total
        for model_name, elapsed in run_models.items():
            combined_models[model_name] = round(
                combined_models.get(model_name, 0.0) + elapsed, 2
            )

    combined_details = {
        "total_response_time_seconds": round(total_response_time, 2),
        "models": combined_models,
    }
    _ = (evaluations_dir / "details.json").write_text(
        json.dumps(combined_details, indent=2) + "\n", encoding="utf-8"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Select the winning remediation patch(es) from an evaluation run."""

import argparse
import json
import re
from pathlib import Path
from typing import cast

from pydantic import BaseModel

from v_care.ai.models import ModelName
from v_care.models.correction_patch import CorrectionPatch
from v_care.models.judgement import BaseJudgement, Judgement, Reason
from v_care.utils.define_winner import define_winner


class _JudgementEntry(BaseJudgement):
    fixes_vulnerability: bool
    reasons: list[Reason] | None = None


class _JudgementList(BaseModel):
    items: list[_JudgementEntry]

ITERATION_DIR_PATTERN = re.compile(r"iteration_([1-9]\d*)")


def resolve_run_dir(
    evaluations_dir: Path, iteration: int | None, parser: argparse.ArgumentParser
) -> tuple[Path, Path]:
    """Resolve the target evaluation run directory and output file path."""
    if iteration is not None:
        run_dir = evaluations_dir / f"iteration_{iteration}"
        if not run_dir.is_dir():
            parser.error(f"iteration directory does not exist: {run_dir}")
        return run_dir, evaluations_dir / f"winner_on_iteration_{iteration}.json"

    iteration_dirs: list[tuple[int, Path]] = []
    for entry in evaluations_dir.iterdir():
        if not entry.is_dir():
            continue
        match = ITERATION_DIR_PATTERN.fullmatch(entry.name)
        if match is not None:
            iteration_dirs.append((int(match.group(1)), entry))

    if iteration_dirs:
        _, latest_dir = max(iteration_dirs, key=lambda item: item[0])
        return latest_dir, evaluations_dir / "winner.json"

    baseline_dir = evaluations_dir / "baseline"
    if baseline_dir.is_dir():
        return baseline_dir, evaluations_dir / "winner.json"

    parser.error(
        f"no iteration_<n> or baseline directory found in {evaluations_dir}"
    )


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Determine the winning remediation patch(es) from judge verdicts."
    )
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
        help=(
            "Iteration number to evaluate (writes winner_on_iteration_<n>.json; "
            "defaults to auto-detecting the latest iteration or baseline and writing winner.json)"
        ),
    )
    args = parser.parse_args()

    case_dir = cast(Path, args.case_directory).resolve()
    iteration = cast(int | None, args.iteration)

    if iteration is not None and iteration < 1:
        parser.error("--iteration must be a positive integer (>= 1)")
    if not case_dir.is_dir():
        parser.error(f"case directory does not exist: {case_dir}")

    evaluations_dir = case_dir / "evaluations"
    if not evaluations_dir.is_dir():
        parser.error(f"evaluations directory does not exist: {evaluations_dir}")

    run_dir, output_path = resolve_run_dir(evaluations_dir, iteration, parser)

    solutions_dir = run_dir / "solutions"
    patch_files = sorted(path for path in solutions_dir.glob("*.sh") if path.is_file())
    if not patch_files:
        parser.error(f"no .sh patches found in {solutions_dir}")

    judgement_path = run_dir / "results" / "judgement.json"
    if not judgement_path.is_file():
        parser.error(f"missing judgement file: {judgement_path}")

    patches = [
        CorrectionPatch(
            author=cast(ModelName, path.stem),
            script=path.read_text(encoding="utf-8"),
        )
        for path in patch_files
    ]
    verdict = cast(
        list[Judgement],
        _JudgementList.model_validate(
            {"items": json.loads(judgement_path.read_text(encoding="utf-8"))}
        ).items,
    )

    result = define_winner(patches=patches, verdict=verdict)
    if result is None:
        winners: list[CorrectionPatch] = []
    elif isinstance(result, list):
        winners = result
    else:
        winners = [result]

    output = json.dumps(
        [patch.model_dump(mode="json") for patch in winners], indent=2
    )
    _ = output_path.write_text(output + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()

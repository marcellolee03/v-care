import argparse
import json
import time
from pathlib import Path
from typing import cast, get_args

from v_care.ai.models import ModelName


def main() -> None:
    model_choices = cast(tuple[ModelName, ...], get_args(ModelName.__value__))  # pyright: ignore[reportAny]
    parser = argparse.ArgumentParser(
        description="Ask a judge model to review remediation patches."
    )
    _ = parser.add_argument(
        "--case_directory",
        type=Path,
        required=True,
        help="Path to the vulnerability directory (e.g. experiments/<experiment>/<name>/)",
    )
    _ = parser.add_argument(
        "--model",
        choices=model_choices,
        default=None,
        help=(
            "Judge model to use (defaults to gpt_sol; saves to judgement_<model>.json "
            "when provided, otherwise judgement.json)"
        ),
    )
    _ = parser.add_argument(
        "--iteration",
        type=int,
        default=None,
        help=(
            "Iteration number (reads solutions from evaluations/iteration_<n>/solutions/ "
            "and saves results under evaluations/iteration_<n>/results/; defaults to baseline)"
        ),
    )
    args = parser.parse_args()
    case_dir = cast(Path, args.case_directory).resolve()
    selected_model = cast(ModelName | None, args.model)
    iteration = cast(int | None, args.iteration)
    if iteration is not None and iteration < 1:
        parser.error("--iteration must be a positive integer (>= 1)")

    if not case_dir.is_dir():
        parser.error(f"case directory does not exist: {case_dir}")

    metadata_dir = case_dir / "metadata"
    vuln_details_path = metadata_dir / "vulnerability_details.json"
    env_details_path = metadata_dir / "environment_details.json"
    if not vuln_details_path.is_file():
        parser.error(f"missing metadata file: {vuln_details_path}")
    if not env_details_path.is_file():
        parser.error(f"missing metadata file: {env_details_path}")

    vulnerability_details = vuln_details_path.read_text(encoding="utf-8")
    environment_details = env_details_path.read_text(encoding="utf-8")

    run_dir = (
        case_dir / "evaluations" / f"iteration_{iteration}"
        if iteration is not None
        else case_dir / "evaluations" / "baseline"
    )
    solutions_dir = run_dir / "solutions"
    patch_files = sorted(path for path in solutions_dir.glob("*.sh") if path.is_file())
    if not patch_files:
        parser.error(f"no .sh patches found in {solutions_dir}")

    from v_care.ai.judge import Judge
    from v_care.models.correction_patch import CorrectionPatch

    patches: dict[ModelName, str] = {}
    for path in patch_files:
        patch = CorrectionPatch(
            author=cast(ModelName, path.stem),
            script=path.read_text(encoding="utf-8"),
        )
        patches[patch.author] = patch.script

    model: ModelName = selected_model or "gpt_sol"
    judge = Judge(model)
    start = time.perf_counter()
    judgements = judge.judge(
        patches=patches,
        vulnerability_details=vulnerability_details,
        environment_details=environment_details,
    )
    elapsed = round(time.perf_counter() - start, 2)

    results_dir = run_dir / "results"
    results_dir.mkdir(parents=True, exist_ok=True)
    details = {
        "total_response_time_seconds": elapsed,
        "models": {
            model: elapsed,
        },
    }
    _ = (results_dir / "details.json").write_text(
        json.dumps(details, indent=2) + "\n", encoding="utf-8"
    )
    output = json.dumps(
        [judgement.model_dump(mode="json") for judgement in judgements], indent=2
    )
    output_filename = (
        f"judgement_{selected_model}.json" if selected_model else "judgement.json"
    )
    _ = (results_dir / output_filename).write_text(output + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()

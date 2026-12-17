import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import cast


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Generate or reiterate patches for a vulnerability."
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
            "Iteration number (>= 1). When omitted, generates baseline patches into "
            "evaluations/baseline/solutions/. When provided, reiterates patches from "
            "the previous iteration into evaluations/iteration_<n>/solutions/."
        ),
    )
    args = parser.parse_args()
    case_dir = cast(Path, args.case_directory).resolve()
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

    from v_care.ai.generator import Generator
    from v_care.utils.save_patch import save_patch

    if iteration is None:
        deepseek_generator = Generator("deepseek_flash")
        haiku_generator = Generator("claude_haiku")

        with ThreadPoolExecutor(max_workers=2) as executor:
            deepseek_future = executor.submit(
                deepseek_generator.generate,
                vulnerability_details=vulnerability_details,
                environment_details=environment_details,
            )
            haiku_future = executor.submit(
                haiku_generator.generate,
                vulnerability_details=vulnerability_details,
                environment_details=environment_details,
            )

            patches = [deepseek_future.result(), haiku_future.result()]

        solutions_dir = case_dir / "evaluations" / "baseline" / "solutions"
    else:
        from pydantic import TypeAdapter, ValidationError

        from v_care.models.correction_patch import CorrectionPatch
        from v_care.models.judgement import FailedJudgement, Judgement

        prev_dir = (
            case_dir / "evaluations" / "baseline"
            if iteration == 1
            else case_dir / "evaluations" / f"iteration_{iteration - 1}"
        )
        prev_solutions_dir = prev_dir / "solutions"
        judgement_path = prev_dir / "results" / "judgement.json"

        if not judgement_path.is_file():
            parser.error(f"judgement file not found: {judgement_path}")

        try:
            judgements = TypeAdapter(list[Judgement]).validate_json(
                judgement_path.read_text(encoding="utf-8"), strict=True
            )
        except ValidationError as exc:
            parser.error(f"invalid judgement.json at {judgement_path}: {exc}")

        if not judgements:
            parser.error(f"no judgement entries found in {judgement_path}")

        if not any(isinstance(entry, FailedJudgement) for entry in judgements):
            parser.error(f"no failed judgements found in {judgement_path}")

        tasks: list[tuple[Judgement, CorrectionPatch]] = []
        for entry in judgements:
            patch_path = prev_solutions_dir / f"{entry.author}.sh"
            if not patch_path.is_file():
                parser.error(f"previous patch not found: {patch_path}")
            rejected_patch = CorrectionPatch(
                author=entry.author,
                script=patch_path.read_text(encoding="utf-8"),
            )
            tasks.append((entry, rejected_patch))

        with ThreadPoolExecutor(max_workers=len(tasks)) as executor:
            futures = [
                executor.submit(
                    Generator(entry.author).reiterate,
                    environment_details=environment_details,
                    vulnerability_details=vulnerability_details,
                    rejected_script=rejected_patch,
                    rejection_reasons=(
                        entry.reasons if isinstance(entry, FailedJudgement) else []
                    ),
                )
                for entry, rejected_patch in tasks
            ]
            patches = [future.result() for future in futures]

        solutions_dir = case_dir / "evaluations" / f"iteration_{iteration}" / "solutions"

    solutions_dir.mkdir(parents=True, exist_ok=True)
    for patch in patches:
        _ = save_patch(correction_patch=patch, filepath=solutions_dir)


if __name__ == "__main__":
    main()

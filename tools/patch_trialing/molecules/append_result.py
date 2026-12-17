#!/usr/bin/env python3
"""Record a model verdict in an evaluation run's results/ground_truth.json."""

import argparse
import fcntl
import json
import os
from pathlib import Path
from tempfile import NamedTemporaryFile
from typing import cast


def append_result(filepath: Path, model: str, verdict: bool) -> None:
    directory = filepath / "results"
    directory.mkdir(parents=True, exist_ok=True)
    output = directory / "ground_truth.json"

    # Lock the directory so the lock survives replacing the results file.
    lock = os.open(directory, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            current = cast(object, json.loads(output.read_text(encoding="utf-8")))
        except FileNotFoundError:
            current = {}
        if not isinstance(current, dict):
            raise TypeError(f"Expected a JSON object in {output}")
        results = cast(dict[str, object], current)
        results[model] = verdict

        with NamedTemporaryFile(
            mode="w", encoding="utf-8", dir=directory, delete_on_close=False
        ) as handle:
            json.dump(results, handle, indent=2)
            _ = handle.write("\n")
            handle.close()
            _ = Path(handle.name).replace(output)
    finally:
        os.close(lock)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.add_argument(
        "--case_directory", type=Path, required=True, help="Case directory"
    )
    _ = parser.add_argument(
        "--run_dir",
        type=Path,
        default=None,
        help="Evaluation run directory (defaults to --case_directory)",
    )
    _ = parser.add_argument(
        "--model", required=True, choices=("deepseek_flash", "claude_haiku")
    )
    _ = parser.add_argument(
        "--verdict", required=True, type=str.lower, choices=("true", "false")
    )
    args = parser.parse_args()
    case_directory = cast(Path, args.case_directory)
    run_dir = cast(Path | None, args.run_dir) or case_directory
    model = cast(str, args.model)
    verdict = cast(str, args.verdict) == "true"
    try:
        append_result(run_dir, model, verdict)
    except (OSError, TypeError, ValueError) as error:
        parser.exit(1, f"Could not record result: {error}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

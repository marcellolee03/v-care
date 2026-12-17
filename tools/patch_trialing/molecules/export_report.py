#!/usr/bin/env -S uv run
"""Download an OpenVAS report to a model's proof CSV."""

import argparse
import base64
import os
import subprocess
import sys
import xml.etree.ElementTree as ET
from collections.abc import Callable
from functools import partial
from pathlib import Path
from tempfile import NamedTemporaryFile
from typing import cast
from uuid import UUID

from dotenv import load_dotenv

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from patch_trialing.atoms import openvas_docker

ROOT = Path(__file__).resolve().parents[3]


def download_csv(report_id: UUID, gmp: Callable[[str], ET.Element]) -> bytes:
    formats = gmp('<get_report_formats filter="rows=-1"/>')
    csv_format = formats.find("report_format[name='CSV Results'][@id]")
    if csv_format is None:
        raise ValueError("Greenbone's CSV Results report format is unavailable")

    request = ET.Element(
        "get_reports",
        report_id=str(report_id),
        format_id=csv_format.attrib["id"],
        details="1",
        ignore_pagination="1",
    )
    report = gmp(ET.tostring(request, encoding="unicode")).find("report")
    if report is None or report.get("extension") != "csv":
        raise ValueError(f"Greenbone did not return a CSV for report {report_id}")

    payload = "".join([report.text or "", *(child.tail or "" for child in report)])
    if not payload.strip():
        raise ValueError(
            f"Greenbone returned an empty CSV payload for report {report_id}"
        )
    return base64.b64decode("".join(payload.split()), validate=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.add_argument(
        "--report_id", type=UUID, required=True, help="Greenbone report UUID"
    )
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
    args = parser.parse_args()
    report_id = cast(UUID, args.report_id)
    case_directory = cast(Path, args.case_directory)
    run_dir = cast(Path | None, args.run_dir) or case_directory
    model = cast(str, args.model)
    output = run_dir / "results" / "proof_for_ground_truth" / f"{model}.csv"

    _ = load_dotenv(ROOT / ".env", interpolate=False)
    password = os.environ.get("GMP_PASSWORD")
    if not password:
        parser.error("Set GMP_PASSWORD in the project .env file or environment")

    gmp = partial(
        openvas_docker.gmp_request,
        os.environ.get("GVMD_CONTAINER", "greenbone-community-edition-gvmd-1"),
        os.environ.get("GMP_USERNAME", "admin"),
        password,
    )
    try:
        data = download_csv(report_id, gmp)
        output.parent.mkdir(parents=True, exist_ok=True)
        with NamedTemporaryFile(dir=output.parent) as temporary:
            _ = temporary.write(data)
            temporary.flush()
            # Publish the complete file without replacing an existing export.
            os.link(temporary.name, output)
    except (OSError, ValueError, ET.ParseError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"OpenVAS export failed: {error}\n")

    print(output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

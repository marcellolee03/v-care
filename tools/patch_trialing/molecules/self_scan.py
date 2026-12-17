#!/usr/bin/env -S uv run
"""Run the existing OpenVAS self-scan and print its completed report ID."""

import argparse
import os
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from functools import partial
from pathlib import Path
from uuid import UUID

from dotenv import load_dotenv

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from patch_trialing.atoms import openvas_docker

ROOT = Path(__file__).resolve().parents[3]
TASK_ID = "d2b20ac5-3610-43d6-b83d-1f3aa7048376"
ACTIVE_STATUSES = {"Requested", "Queued", "Processing", "Running", "Stop Requested"}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.parse_args()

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
        raw_report_id = gmp(f'<start_task task_id="{TASK_ID}"/>').findtext("report_id")
        if not raw_report_id:
            raise RuntimeError("Greenbone did not return a report ID")
        report_id = str(UUID(raw_report_id))

        while True:
            response = gmp(f'<get_reports report_id="{report_id}" details="0"/>')
            status = response.findtext("report/report/scan_run_status")
            if status == "Done":
                print(report_id)
                return 0
            if status not in ACTIVE_STATUSES:
                raise RuntimeError(
                    f"Report {report_id} status is {status or 'missing'}"
                )
            time.sleep(5)
    except (
        ET.ParseError,
        OSError,
        RuntimeError,
        ValueError,
        subprocess.CalledProcessError,
    ) as error:
        parser.exit(1, f"OpenVAS scan failed: {error}\n")
    except KeyboardInterrupt:
        parser.exit(130, "OpenVAS scan wait interrupted\n")


if __name__ == "__main__":
    raise SystemExit(main())

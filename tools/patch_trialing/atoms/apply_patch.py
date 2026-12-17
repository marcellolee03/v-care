#!/usr/bin/env python3
"""Copy a patch into a Docker container, run it, and restart on success."""

import argparse
import subprocess
from pathlib import Path
from typing import cast


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.add_argument(
        "--container_id", required=True, help="ID of the running Docker container"
    )
    _ = parser.add_argument(
        "--patch", type=Path, required=True, help="Local patch script with a shebang"
    )
    args = parser.parse_args()
    container_id = cast(str, args.container_id)
    patch = cast(Path, args.patch).resolve()
    if not patch.is_file():
        parser.error(f"Patch file does not exist: {patch}")

    docker_exec = ["docker", "exec", "--user", "0", "--", container_id]
    action = "stage patch"
    try:
        directory = subprocess.check_output(
            [*docker_exec, "mktemp", "-d", "/tmp/v-care-patch.XXXXXXXXXX"], text=True
        ).strip()
        destination = f"{directory}/{patch.name}"
        try:
            _ = subprocess.run(
                [
                    "docker",
                    "cp",
                    "--",
                    str(patch),
                    f"{container_id}:{destination}",
                ],
                check=True,
            )
            _ = subprocess.run([*docker_exec, "chmod", "u+x", destination], check=True)
            action = "execute patch"
            _ = subprocess.run([*docker_exec, destination], check=True)
        finally:
            _ = subprocess.run(
                [*docker_exec, "rm", "-rf", "--", directory], check=False
            )

        action = "restart container"
        _ = subprocess.run(["docker", "restart", "--", container_id], check=True)
    except subprocess.CalledProcessError as error:
        parser.exit(error.returncode, f"Could not {action} (exit {error.returncode})\n")
    except OSError as error:
        parser.exit(1, f"Could not {action}: {error}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

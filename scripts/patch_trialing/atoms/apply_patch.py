#!/usr/bin/env python3
"""Copy a patch into a Docker container, run it, and restart on success."""

import argparse
import subprocess
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("container_id", help="ID of the running Docker container")
    parser.add_argument("patch", type=Path, help="Local patch script with a shebang")
    args = parser.parse_args()

    patch = args.patch.resolve()
    if not patch.is_file():
        parser.error(f"Patch file does not exist: {patch}")

    docker_exec = ["docker", "exec", "--user", "0", "--", args.container_id]
    action = "stage patch"
    try:
        directory = subprocess.check_output(
            [*docker_exec, "mktemp", "-d", "/tmp/v-care-patch.XXXXXXXXXX"], text=True
        ).strip()
        destination = f"{directory}/{patch.name}"
        try:
            subprocess.run(
                [
                    "docker",
                    "cp",
                    "--",
                    str(patch),
                    f"{args.container_id}:{destination}",
                ],
                check=True,
            )
            subprocess.run([*docker_exec, "chmod", "u+x", destination], check=True)
            action = "execute patch"
            subprocess.run([*docker_exec, destination], check=True)
        finally:
            subprocess.run([*docker_exec, "rm", "-rf", "--", directory], check=False)

        action = "restart container"
        subprocess.run(["docker", "restart", "--", args.container_id], check=True)
    except subprocess.CalledProcessError as error:
        parser.exit(error.returncode, f"Could not {action} (exit {error.returncode})\n")
    except OSError as error:
        parser.exit(1, f"Could not {action}: {error}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

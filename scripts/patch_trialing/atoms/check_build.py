"""Read a trial container's Docker state and health status."""

import subprocess


def check_build(container_id: str) -> tuple[str, str, str]:
    state_format = (
        "{{.State.Status}} {{.State.ExitCode}} "
        "{{with .State.Health}}{{.Status}}{{else}}none{{end}}"
    )
    status, exit_code, health = subprocess.check_output(
        [
            "docker",
            "inspect",
            "--type",
            "container",
            "--format",
            state_format,
            "--",
            container_id,
        ],
        text=True,
        timeout=5,
    ).split()
    return status, exit_code, health

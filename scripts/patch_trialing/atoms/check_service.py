"""Run an application readiness command inside a trial container."""

import subprocess

SERVICE_CHECK_TIMEOUT = 5


def check_service(container_id: str, service_check: str | None) -> bool:
    if not service_check:
        raise ValueError(
            "Trial container has no Docker health check. "
            "Supply --service-check with a readiness command for the application."
        )

    try:
        probe = subprocess.run(
            ["docker", "exec", "--", container_id, "sh", "-c", service_check],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=SERVICE_CHECK_TIMEOUT,
            check=False,
        )
    except subprocess.TimeoutExpired as error:
        raise ValueError(
            f"Service check exceeded its {SERVICE_CHECK_TIMEOUT}-second limit"
        ) from error
    if probe.returncode in {125, 126, 127}:
        raise ValueError(f"Could not run the service check (exit {probe.returncode})")
    return probe.returncode == 0

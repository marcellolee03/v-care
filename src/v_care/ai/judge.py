from pydantic import TypeAdapter

from v_care.ai.models import ModelName, caller_map
from v_care.models.judgement import Judgement


class Judge:
    def __init__(self, model: ModelName):
        self.system_prompt: str = """
        <role>
        You are a senior security engineer reviewing Bash remediation scripts.
        </role>

        <task>
        For each script, predict whether it runs successfully, the container restarts and stays
        running, and the same scanner no longer reports the original finding on the same
        published port. Set fixes_vulnerability to true only if all three conditions hold.
        Closing the port or binding the listener to container loopback can clear the finding
        by making the vulnerable surface unreachable from outside the container.

        When fixes_vulnerability is false, include a non-empty reasons list explaining every
        reason the script would fail any of the three conditions (script execution failure,
        container failing to restart or stay running, or the scanner still reporting the
        finding). Write each reason as a concise technical note identifying only the specific
        flaw (such as a wrong path, missing tool, broken config, or unaddressed surface),
        without suggesting how to fix it. Omit the reasons field when fixes_vulnerability is
        true.

        Label the script's primary strategy using one of these values.
        - config_change — adjust a setting in the vulnerable software.
        - patch_update — install a fixed release within the same major version.
        - major_update — upgrade to a newer major version or OS release.
        - disable — make the vulnerable endpoint or listener unreachable.
        - uninstall — remove the vulnerable package or files.
        </task>

        <input>
        Use environment_details for the container setup, vulnerability_details for the
        reported finding, and scripts for the patch text keyed by author.
        </input>

        <response_format>
        Return only a JSON array with one object per script. Use the author key from scripts.
        Include the reasons field only when fixes_vulnerability is false (omit it completely
        when fixes_vulnerability is true).
        Example:
        [
            {
                "author": "<script author>",
                "fixes_vulnerability": true,
                "strategy": "disable"
            },
            {
                "author": "<script author>",
                "fixes_vulnerability": false,
                "strategy": "config_change",
                "reasons": [
                    "Edits /etc/app/config.ini, which does not exist in this container.",
                    "Uses systemctl restart, which is unavailable in this container."
                ]
            }
        ]
        </response_format>
        """

        self.model: ModelName = model

    def judge(
        self,
        patches: dict[ModelName, str],
        environment_details: str,
        vulnerability_details: str,
    ) -> list[Judgement]:
        request: str = f"""
        vulnerability_details: {vulnerability_details}
        environment_details: {environment_details}
        scripts: {patches}
        """

        content = (
            caller_map[self.model](system_prompt=self.system_prompt, request=request)
            .choices[0]
            .message.content
        )

        if content is None:
            raise ValueError("The judge returned no message content")
        return TypeAdapter(list[Judgement]).validate_json(content, strict=True)

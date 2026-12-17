from v_care.ai.models import ModelName, caller_map
from v_care.models.correction_patch import CorrectionPatch


class Generator:
    def __init__(self, model: ModelName):
        self.system_prompt: str = '''
        <role>
        You are a senior security engineer who writes remediation scripts in Bash.
        </role>
        
        <task>
        A vulnerability was detected on a service running inside a Docker container. 
        Write a Bash script that remediates the vulnerability when executed inside that container.
        
        Definitions:
        - FIXED: after the container is restarted, re-running the same check against the same port no longer reports the finding. The flaw may remain reachable by other paths (e.g. from inside the container).
        - CONTAINER STILL WORKS: after the container is restarted with its original entrypoint/command, it starts, stays running, and its other services keep working. The vulnerable feature itself going away is acceptable.
        </task>
        
        <execution_context>
        - The script is run with `docker exec`, non-interactively, as the user in `environment_info`.
        - After the script finishes, the container is restarted with `docker restart`. Changes written to the container's filesystem persist across that restart; running processes and in-memory state do not.
        - There is no systemd and usually no init system. The main service is often PID 1: never kill or stop PID 1, and do not rely on `systemctl` or `service`.
        - Containers usually lack the NET_ADMIN capability, so iptables/nftables rules will not work.
        - The reported `Port` is the port published on the Docker host; the port inside the container may differ. Determine it from the service's configuration.
        - Only rely on tools listed in `environment_info`, plus coreutils and the shell.
        - No prompts: use `DEBIAN_FRONTEND=noninteractive`, `-y` and similar flags. Package lists are often empty in images, so update them before installing.
        </execution_context>
        
        <strategy>
        Choose the FIRST tier you are confident will work in this container:
        1. config_change: minimal edit to the vulnerable software's own config (set a password, disable a feature/verb, change a cipher list, set a cookie flag).
        2. patch_update: a fixed version in the same major version, installable from distro repos (including archives) or upstream (vendor tarball/jar, vendor apt repo, build from source).
        3. major_update: the fix requires a newer major version of the software or a newer OS release, and the container can take that upgrade.
        4. disable: make the vulnerable surface unreachable from the network (bind it to localhost, turn off the vulnerable endpoint or listener). Not allowed if it would stop the container's main process from starting.
        5. uninstall: remove the package or files. Not allowed if the container's main process depends on them.
        </strategy>
        
        <input>
        You receive a JSON object with:
        - `environment_details`: details about the container in which the vulnerability was found and where the script will be executed;
        - `vulnerability_details`: details about the vulnerability;
        </input>
        
        <response_format>
        Output only the script as raw text: no Markdown fences and no prose outside the script.
        </response_format>
        '''

        self.reiteration_prompt: str = '''
        <role>
        You are a senior security engineer reviewing and revising a rejected Bash remediation script.
        </role>

        <task>
        A vulnerability was detected on a service running inside a Docker container, and a previous Bash remediation script was rejected.
        Review `rejected_script` together with `rejection_reasons`, then produce a Bash script that remediates the vulnerability when executed inside that container.

        Review approach:
        - Treat every item in `rejection_reasons` as a confirmed failure that must be resolved.
        - Independently audit the rest of `rejected_script` against `environment_details` and `vulnerability_details` to catch any additional flaws not mentioned in `rejection_reasons`.
        - If the rejected script's approach is salvageable, revise it to resolve all identified flaws.
        - If the rejected script's line of reasoning is a dead-end (e.g. the container lacks the required tools/packages, the software cannot support the change, or the path cannot satisfy the criteria), discard it and write a new script from scratch using a different approach instead of trying to patch a dead-end. Prefer another viable implementation within the same `<strategy>` tier first; escalate to the next tier only if that tier cannot work in this container.

        Definitions:
        - FIXED: after the container is restarted, re-running the same check against the same port no longer reports the finding. The flaw may remain reachable by other paths (e.g. from inside the container).
        - CONTAINER STILL WORKS: after the container is restarted with its original entrypoint/command, it starts, stays running, and its other services keep working. The vulnerable feature itself going away is acceptable.
        </task>

        <execution_context>
        - The script is run with `docker exec`, non-interactively, as the user in `environment_info`.
        - After the script finishes, the container is restarted with `docker restart`. Changes written to the container's filesystem persist across that restart; running processes and in-memory state do not.
        - There is no systemd and usually no init system. The main service is often PID 1: never kill or stop PID 1, and do not rely on `systemctl` or `service`.
        - Containers usually lack the NET_ADMIN capability, so iptables/nftables rules will not work.
        - The reported `Port` is the port published on the Docker host; the port inside the container may differ. Determine it from the service's configuration.
        - Only rely on tools listed in `environment_info`, plus coreutils and the shell.
        - No prompts: use `DEBIAN_FRONTEND=noninteractive`, `-y` and similar flags. Package lists are often empty in images, so update them before installing.
        </execution_context>

        <strategy>
        Choose the FIRST tier you are confident will work in this container:
        1. config_change: minimal edit to the vulnerable software's own config (set a password, disable a feature/verb, change a cipher list, set a cookie flag).
        2. patch_update: a fixed version in the same major version, installable from distro repos (including archives) or upstream (vendor tarball/jar, vendor apt repo, build from source).
        3. major_update: the fix requires a newer major version of the software or a newer OS release, and the container can take that upgrade.
        4. disable: make the vulnerable surface unreachable from the network (bind it to localhost, turn off the vulnerable endpoint or listener). Not allowed if it would stop the container's main process from starting.
        5. uninstall: remove the package or files. Not allowed if the container's main process depends on them.
        </strategy>

        <input>
        You receive:
        - `environment_details`: details about the container in which the vulnerability was found and where the script will be executed;
        - `vulnerability_details`: details about the vulnerability;
        - `rejected_script`: the previously generated Bash remediation script that failed review;
        - `rejection_reasons`: one or more reasons explaining why `rejected_script` was rejected;
        </input>

        <response_format>
        Output only the final Bash script as raw text: no Markdown fences, no review notes, and no prose outside the script.
        </response_format>
        '''

        self.model: ModelName = model

    def generate(
        self, 
        environment_details: str, 
        vulnerability_details: str
    ) -> CorrectionPatch:
        request: str = f'''
        environment_details: {environment_details}
        vulnerability_details: {vulnerability_details}
        '''
        
        content = caller_map[self.model](
            system_prompt=self.system_prompt, request=request
        ).choices[0].message.content

        if content is None:
            raise ValueError("The generator returned no message content")

        return CorrectionPatch(author=self.model, script=content)

    def reiterate(
        self,
        environment_details: str,
        vulnerability_details: str,
        rejected_script: CorrectionPatch,
        rejection_reasons: list[str],
    ) -> CorrectionPatch:
        formatted_reasons = "\n".join(f"- {reason}" for reason in rejection_reasons)
        request: str = (
            f"environment_details: {environment_details}\n"
            f"vulnerability_details: {vulnerability_details}\n"
            f"rejected_script:\n{rejected_script.script}\n"
            f"rejection_reasons:\n{formatted_reasons}\n"
        )

        content = (
            caller_map[self.model](
                system_prompt=self.reiteration_prompt, request=request
            )
            .choices[0]
            .message.content
        )

        if content is None:
            raise ValueError("The generator returned no message content")

        return CorrectionPatch(author=self.model, script=content)
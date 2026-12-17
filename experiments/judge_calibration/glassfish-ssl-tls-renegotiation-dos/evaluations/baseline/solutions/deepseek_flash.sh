#!/usr/bin/env bash
set -euo pipefail

process_domain() {
    local domain_xml="$1"
    local tmp="${domain_xml}.remediation.$$"
    local bak="${domain_xml}.bak.$$"

    cp -a "$domain_xml" "$bak" 2>/dev/null || true
    cp -a "$domain_xml" "$tmp"

    python3 - "$tmp" <<'PY' || { rm -f "$tmp"; return 1; }
import re
import sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as fh:
    data = fh.read()

def remove_option(text, prefix):
    pattern = re.compile(
        r"[ \t]*<jvm-options>\s*" + re.escape(prefix) +
        r"(?:\s*=\s*[^<]*)?\s*</jvm-options>[ \t]*\n?",
        re.IGNORECASE,
    )
    return pattern.sub("", text)

data = remove_option(data, "-Djdk.tls.rejectClientInitiatedRenegotiation")
data = remove_option(data, "-Dsun.security.ssl.allowUnsafeRenegotiation")

option_lines = (
    "<jvm-options>-Djdk.tls.rejectClientInitiatedRenegotiation=true</jvm-options>\n"
    "<jvm-options>-Dsun.security.ssl.allowUnsafeRenegotiation=false</jvm-options>\n"
)

open_re = re.compile(r"<java-config\b[^>]*>", re.IGNORECASE)
close_re = re.compile(r"</java-config\s*>", re.IGNORECASE)

out = []
pos = 0
inserted = 0

while True:
    match = open_re.search(data, pos)
    if not match:
        out.append(data[pos:])
        break

    start, end = match.start(), match.end()
    tag = match.group(0)
    out.append(data[pos:start])

    if re.search(r"/\s*>$", tag):
        open_tag = re.sub(r"/\s*>$", ">", tag)
        line_start = data.rfind("\n", 0, start) + 1
        base_indent = data[line_start:start]
        if base_indent.strip():
            base_indent = ""
        child_indent = base_indent + "    "
        out.append(open_tag + "\n")
        for line in option_lines.splitlines(True):
            out.append(child_indent + line)
        out.append(base_indent + "</java-config>")
        inserted += 1
        pos = end
        continue

    closing = close_re.search(data, end)
    if closing is None:
        out.append(data[start:])
        break

    close_start, close_end = closing.start(), closing.end()
    out.append(tag)

    close_line_start = data.rfind("\n", 0, close_start) + 1
    close_indent = data[close_line_start:close_start]

    if close_indent.strip() == "":
        before_close = data[end:close_line_start]
        child_indent = close_indent + "    "
        closing_line = close_indent + data[close_start:close_end]
    else:
        before_close = data[end:close_start]
        child_indent = "    "
        closing_line = data[close_start:close_end]

    if before_close and not before_close.endswith("\n"):
        before_close += "\n"

    out.append(before_close)
    for line in option_lines.splitlines(True):
        out.append(child_indent + line)
    out.append(closing_line)

    inserted += 1
    pos = close_end

if inserted == 0:
    sys.stderr.write("No <java-config> block found in %s\n" % path)
    sys.exit(2)

result = "".join(out)
if "-Djdk.tls.rejectClientInitiatedRenegotiation=true" not in result:
    sys.stderr.write("Failed to add TLS renegotiation setting to %s\n" % path)
    sys.exit(3)

with open(path, "w", encoding="utf-8") as fh:
    fh.write(result)
PY

    python3 - "$tmp" <<'PY' || { rm -f "$tmp"; return 1; }
import sys
import xml.etree.ElementTree as ET
ET.parse(sys.argv[1])
PY

    mv -f "$tmp" "$domain_xml"
}

found=0
while IFS= read -r -d '' f; do
    process_domain "$f"
    found=1
done < <(find /usr/local/glassfish4/glassfish/domains -type f -path '*/config/domain.xml' -print0 2>/dev/null || true)

if [ "$found" -eq 0 ]; then
    while IFS= read -r -d '' f; do
        process_domain "$f"
        found=1
    done < <(find /usr/local /opt -type f -path '*/glassfish*/config/domain.xml' -print0 2>/dev/null || true)
fi

if [ "$found" -eq 0 ]; then
    echo "Unable to locate GlassFish domain.xml" >&2
    exit 1
fi
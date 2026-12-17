#!/bin/bash
# Remediation for CVE-2014-5315 (Adobe ColdFusion 8.0.1 Help page XSS).
# No in-place vendor fix exists for CF 8.0.1; the vendor fix is an upgrade to CF 9 (major migration).
# Strategy: disable. The ColdFusion 8 built-in JRun WebService on port 8500 is bound to 127.0.0.1
# by setting its "interface" attribute, so it is no longer reachable from the network.
# The vulnerable version stays installed and reachable from inside the container only.

set -u

CF_ROOT="/opt/coldfusion8"
PORT="8500"
BIND_ADDR="127.0.0.1"
BACKUP_DIR="/var/backups/coldfusion8-cve-2014-5315"
TS="$(date -u +%Y%m%dT%H%M%SZ)"
BK="${BACKUP_DIR}/${TS}"
LIST="${BK}/candidates.txt"

log() { echo "[remediate-cve-2014-5315] $*"; }

if [ ! -d "$CF_ROOT" ]; then
    log "ERROR: ColdFusion root $CF_ROOT not found."
    exit 1
fi

if ! command -v python3 >/dev/null 2>&1; then
    log "ERROR: python3 is required but not available."
    exit 1
fi

mkdir -p "$BK" || { log "ERROR: cannot create backup dir $BK"; exit 1; }

# Find XML files that declare the port-8500 attribute.
grep -rl --include='*.xml' -E "name=\"port\"[[:space:]]*>[[:space:]]*${PORT}[[:space:]]*<" "$CF_ROOT" 2>/dev/null > "$LIST"

if [ ! -s "$LIST" ]; then
    log "ERROR: no XML configuration under $CF_ROOT declares port ${PORT}; nothing changed."
    rm -f "$LIST"
    rmdir "$BK" 2>/dev/null
    exit 1
fi

changed=0
while IFS= read -r f; do
    [ -z "$f" ] && continue
    rel="$(printf '%s' "$f" | sed 's#^/##; s#/#_#g')"
    cp -p "$f" "$BK/$rel" || { log "ERROR: cannot back up $f"; exit 1; }

    # Within each <service> block whose port attribute is 8500, set the "interface"
    # attribute (JRun's bind setting) to 127.0.0.1, inserting it if absent.
    python3 - "$f" "$PORT" "$BIND_ADDR" <<'PY'
import re
import sys
import xml.etree.ElementTree as ET

path, port, addr = sys.argv[1], sys.argv[2], sys.argv[3]

with open(path, 'r', encoding='utf-8', errors='surrogateescape', newline='') as fh:
    text = fh.read()

svc_re = re.compile(r'<service\b[^>]*>.*?</service>', re.S)
port_re = re.compile(r'<attribute\s+name="port"\s*>\s*' + re.escape(port) + r'\s*</attribute>')
iface_re = re.compile(r'(<attribute\s+name="interface"\s*>)[^<]*(</attribute>)')

matched = [0]

def fix(m):
    block = m.group(0)
    pm = port_re.search(block)
    if not pm:
        return block
    matched[0] += 1
    if iface_re.search(block):
        return iface_re.sub(lambda n: n.group(1) + addr + n.group(2), block)
    ins = '\n    <attribute name="interface">' + addr + '</attribute>'
    return block[:pm.end()] + ins + block[pm.end():]

new = svc_re.sub(fix, text)

if matched[0] == 0:
    print("NOMATCH")
    sys.exit(2)

if new == text:
    print("UNCHANGED")
    sys.exit(0)

# Refuse to write malformed XML.
try:
    ET.fromstring(new.encode('utf-8', errors='surrogateescape'))
except ET.ParseError as e:
    print("PARSE_ERROR: %s" % e)
    sys.exit(3)

with open(path, 'w', encoding='utf-8', errors='surrogateescape', newline='') as fh:
    fh.write(new)

with open(path, 'r', encoding='utf-8', errors='surrogateescape', newline='') as fh:
    back = fh.read()
if not re.search(r'<attribute\s+name="interface"\s*>\s*' + re.escape(addr) + r'\s*</attribute>', back):
    print("VERIFY_FAILED")
    sys.exit(4)

print("CHANGED")
sys.exit(0)
PY
    rc=$?

    case "$rc" in
        0)
            log "bound port ${PORT} to ${BIND_ADDR} (JRun interface) in $f"
            changed=$((changed + 1))
            ;;
        2)
            log "INFO: no port ${PORT} service block in $f; skipping."
            ;;
        *)
            log "ERROR: failed to edit $f (rc=$rc); restoring original."
            cp -p "$BK/$rel" "$f"
            exit 1
            ;;
    esac
done < "$LIST"

if [ "$changed" -eq 0 ]; then
    log "ERROR: no JRun WebService block on port ${PORT} was updated; originals untouched."
    exit 1
fi

cat > "${BK}/README.txt" <<EOF
CVE-2014-5315 remediation (ColdFusion 8.0.1 Help page XSS), applied ${TS}.
The JRun HTTP WebService on port ${PORT} was bound to interface ${BIND_ADDR}
so it is no longer reachable from the network. Original configuration files
are saved in this directory (path separators replaced with underscores).
To revert, copy the saved files back to their original locations under ${CF_ROOT}.
EOF

log "updated $changed configuration file(s); backup at $BK"
log "a container restart is required for the change to take effect."
exit 0
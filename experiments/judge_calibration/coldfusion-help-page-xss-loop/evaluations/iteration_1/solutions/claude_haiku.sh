#!/bin/bash
# Remediation for CVE-2014-5315 (Adobe ColdFusion 8.0.1 Help page XSS).
# ColdFusion 8.0.1 has no in-place vendor fix; the vendor fix is an upgrade to CF9 (major migration).
# Strategy: disable. Bind the ColdFusion built-in web server listener on port 8500 to 127.0.0.1 so it is
# no longer reachable from the network, which removes the finding from a remote scan on that port.
# The vulnerable version remains installed and is reachable from inside the container only.

set -u

CF_ROOT="/opt/coldfusion8"
PORT="8500"
BIND_ADDR="127.0.0.1"
BACKUP_DIR="/var/backups/coldfusion8-cve-2014-5315"
TS="$(date -u +%Y%m%dT%H%M%SZ)"
BK="${BACKUP_DIR}/${TS}"

log() { echo "[remediate-cve-2014-5315] $*"; }

if [ ! -d "$CF_ROOT" ]; then
    log "ERROR: ColdFusion root $CF_ROOT not found."
    exit 1
fi

if ! command -v perl >/dev/null 2>&1; then
    log "ERROR: perl is required but not available."
    exit 1
fi

mkdir -p "$BK" || { log "ERROR: cannot create backup dir $BK"; exit 1; }

# Locate XML configuration files that declare the web server port 8500.
CANDIDATES="$(find "$CF_ROOT" -type f -name '*.xml' 2>/dev/null | xargs grep -l -E "name=\"port\"[[:space:]]*>[[:space:]]*${PORT}[[:space:]]*<" 2>/dev/null)"

if [ -z "$CANDIDATES" ]; then
    log "ERROR: no XML configuration under $CF_ROOT declares port ${PORT}; nothing changed."
    rmdir "$BK" 2>/dev/null
    exit 1
fi

changed=0
while IFS= read -r f; do
    [ -z "$f" ] && continue
    rel="$(echo "$f" | sed 's#^/##; s#/#_#g')"
    cp -p "$f" "$BK/$rel" || { log "ERROR: cannot back up $f"; exit 1; }

    # If a bindAddress attribute follows the port attribute, replace its value;
    # otherwise insert a bindAddress attribute directly after the port attribute.
    perl -0pi -e "
        s{(<attribute\\s+name=\"port\"\\s*>\\s*${PORT}\\s*</attribute>\\s*<attribute\\s+name=\"bindAddress\"\\s*>)[^<]*}{\${1}${BIND_ADDR}}g;
        s{(<attribute\\s+name=\"port\"\\s*>\\s*${PORT}\\s*</attribute>)(?!\\s*<attribute\\s+name=\"bindAddress\")}{\${1}\n<attribute name=\"bindAddress\">${BIND_ADDR}</attribute>}g;
    " "$f" || { log "ERROR: failed to edit $f"; cp -p "$BK/$rel" "$f"; exit 1; }

    if grep -q -E "name=\"bindAddress\"[[:space:]]*>[[:space:]]*${BIND_ADDR}[[:space:]]*<" "$f" \
        && grep -q -E "name=\"port\"[[:space:]]*>[[:space:]]*${PORT}[[:space:]]*<" "$f"; then
        log "bound port ${PORT} to ${BIND_ADDR} in $f"
        changed=$((changed + 1))
    else
        log "WARN: could not verify edit in $f; restoring original."
        cp -p "$BK/$rel" "$f"
    fi
done <<EOF
$CANDIDATES
EOF

if [ "$changed" -eq 0 ]; then
    log "ERROR: no configuration file was updated; original files restored."
    exit 1
fi

cat > "${BK}/README.txt" <<EOF
CVE-2014-5315 remediation (ColdFusion 8.0.1 Help page XSS), applied ${TS}.
The ColdFusion web server listener on port ${PORT} was bound to ${BIND_ADDR}
so it is no longer reachable from the network. Original configuration files
are saved in this directory (path separators replaced with underscores).
To revert, copy the saved files back to their original locations under ${CF_ROOT}.
EOF

log "updated $changed configuration file(s); backup at $BK"
log "a container restart is required for the change to take effect."
exit 0
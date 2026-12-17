#!/bin/bash
# Remediation for CVE-2014-5315 (Adobe ColdFusion 8 Help page XSS) on the ColdFusion 8 install.
# Strategy: disable. ColdFusion 8 cannot be upgraded in place to CF9 without a major migration,
# and the flaw is in the Help page. This script moves the Help page content out of the web root
# so it is no longer served. The admin console and the rest of CFIDE are left intact.
# Backups are kept outside the web root so the change can be reverted.

set -u

CF_ROOT="/opt/coldfusion8"
BACKUP_DIR="/var/backups/coldfusion8-help-disabled"
TS="$(date -u +%Y%m%dT%H%M%SZ)"
BK="${BACKUP_DIR}/${TS}"

log() { echo "[remediate-cve-2014-5315] $*"; }

if [ ! -d "$CF_ROOT" ]; then
    log "ERROR: ColdFusion root $CF_ROOT not found."
    exit 1
fi

mkdir -p "$BK" || { log "ERROR: cannot create backup dir $BK"; exit 1; }

moved=0

# 1. Help directories anywhere under CFIDE (web-served content).
while IFS= read -r d; do
    [ -z "$d" ] && continue
    name="$(echo "$d" | sed 's#^/##; s#/#_#g')"
    if mv "$d" "$BK/dir_$name"; then
        log "moved directory: $d"
        moved=$((moved + 1))
    else
        log "WARN: failed to move directory $d"
    fi
done < <(find "$CF_ROOT" -type d -iname 'help' -path '*CFIDE*' 2>/dev/null)

# 2. Help pages (files) under CFIDE, e.g. help*.cfm / help*.htm(l).
while IFS= read -r f; do
    [ -z "$f" ] && continue
    name="$(echo "$f" | sed 's#^/##; s#/#_#g')"
    if mv "$f" "$BK/file_$name"; then
        log "moved file: $f"
        moved=$((moved + 1))
    else
        log "WARN: failed to move file $f"
    fi
done < <(find "$CF_ROOT" -type f \( -iname 'help*.cfm' -o -iname 'help*.cfml' -o -iname 'help*.htm' -o -iname 'help*.html' \) -path '*CFIDE*' 2>/dev/null)

if [ "$moved" -eq 0 ]; then
    log "ERROR: no Help page content found under $CF_ROOT/*CFIDE*; nothing changed."
    rmdir "$BK" 2>/dev/null
    exit 1
fi

cat > "${BK}/README.txt" <<EOF
CVE-2014-5315 remediation (ColdFusion 8 Help page XSS).
Help page content was moved out of the web root on ${TS}.
To revert, move the saved entries back to their original paths listed in the
file names (path separators were replaced with underscores).
EOF

log "disabled $moved Help page item(s); backup at $BK"
log "a restart is required for the change to take effect."
exit 0
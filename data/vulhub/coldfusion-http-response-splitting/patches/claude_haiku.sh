#!/bin/bash
# Remediation for CVE-2012-2041 (APSB12-15) on Adobe ColdFusion 8.
# The vulnerable endpoint is CFIDE/adminapi/base.cfc, which reflects unvalidated
# HTTP headers. This script disables that endpoint by moving the component aside,
# so requests to it return 404. No vendor hotfix is applied, and the rest of the
# ColdFusion server is left running.

INSTALL_ROOT="/opt/coldfusion8"
TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
status=0
found=0

log() {
    printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"
}

if [ ! -d "$INSTALL_ROOT" ]; then
    log "ERROR: install root $INSTALL_ROOT not found"
    exit 1
fi

# Locate every copy of the vulnerable component (path match is case-insensitive
# because the webroot may be CFIDE or cfide).
while IFS= read -r -d '' target; do
    found=1

    # Resolve symlinks so the real file is the one disabled.
    real="$(readlink -f -- "$target" 2>/dev/null)"
    [ -n "$real" ] || real="$target"

    if [ ! -f "$real" ]; then
        log "SKIP: $target is not a regular file"
        continue
    fi

    disabled="${real}.disabled-${TIMESTAMP}"
    if mv -f -- "$real" "$disabled"; then
        log "DISABLED: $real -> $disabled"
    else
        log "ERROR: failed to move $real"
        status=1
    fi

    # If the path was a symlink, remove the dangling link so it cannot resolve.
    if [ "$target" != "$real" ] && [ -L "$target" ]; then
        rm -f -- "$target" && log "REMOVED symlink: $target"
    fi
done < <(find "$INSTALL_ROOT" \( -type f -o -type l \) -ipath '*/CFIDE/adminapi/base.cfc' -print0 2>/dev/null)

if [ "$found" -eq 0 ]; then
    log "WARNING: no CFIDE/adminapi/base.cfc found under $INSTALL_ROOT"
    exit 1
fi

# Remove compiled cache classes for the disabled component so the server cannot
# serve the old code from its work directory after restart. Only class files
# clearly tied to adminapi/base are touched.
while IFS= read -r -d '' cls; do
    if rm -f -- "$cls"; then
        log "REMOVED compiled cache: $cls"
    fi
done < <(find "$INSTALL_ROOT" -type f -iname '*adminapi*base*.class' -print0 2>/dev/null)

# Verify that no active base.cfc remains.
remaining="$(find "$INSTALL_ROOT" \( -type f -o -type l \) -ipath '*/CFIDE/adminapi/base.cfc' 2>/dev/null | wc -l)"
if [ "$remaining" -ne 0 ]; then
    log "ERROR: $remaining active base.cfc file(s) still present"
    status=1
else
    log "VERIFIED: no active CFIDE/adminapi/base.cfc remains"
fi

log "Remediation complete (status=$status). Restart the container to apply."
exit "$status"
#!/bin/bash
# Remediation: remove the end-of-life FCKeditor component from the ColdFusion 8 installation.
# Removed directories are moved (not deleted) to a backup location outside the web root for rollback.

set -uo pipefail

export DEBIAN_FRONTEND=noninteractive

INSTALL_ROOT="/opt/coldfusion8"
TIMESTAMP="$(date +%Y%m%d%H%M%S)"
BACKUP_DIR="/var/backups/fckeditor-removal-${TIMESTAMP}"

log() {
    echo "[fckeditor-remediation] $*"
}

if [ "$(id -u)" -ne 0 ]; then
    log "ERROR: must run as root."
    exit 1
fi

if [ ! -d "$INSTALL_ROOT" ]; then
    log "ERROR: install root ${INSTALL_ROOT} not found."
    exit 1
fi

# Locate every directory named FCKeditor (case-insensitive) inside the ColdFusion install tree.
mapfile -t TARGETS < <(find "$INSTALL_ROOT" -type d -iname 'FCKeditor' 2>/dev/null | sort)

if [ "${#TARGETS[@]}" -eq 0 ]; then
    log "No FCKeditor directories found under ${INSTALL_ROOT}; nothing to remove."
else
    log "Found ${#TARGETS[@]} FCKeditor director(y/ies)."
    mkdir -p "$BACKUP_DIR" || { log "ERROR: cannot create ${BACKUP_DIR}"; exit 1; }
    chmod 700 "$BACKUP_DIR"

    FAILED=0
    index=0
    for target in "${TARGETS[@]}"; do
        # Safety: refuse to touch anything that resolves outside the install root or is the root itself.
        real_target="$(readlink -f -- "$target" 2>/dev/null || true)"
        case "$real_target" in
            "$INSTALL_ROOT"/*) ;;
            *)
                log "SKIP: ${target} resolves outside ${INSTALL_ROOT} (${real_target})."
                continue
                ;;
        esac
        if [ "$real_target" = "$INSTALL_ROOT" ]; then
            log "SKIP: refusing to remove install root."
            continue
        fi

        index=$((index + 1))
        dest="${BACKUP_DIR}/${index}-$(basename -- "$real_target")"
        log "Moving ${real_target} -> ${dest}"
        if mv -- "$real_target" "$dest"; then
            log "Removed from served tree: ${real_target}"
        else
            log "ERROR: failed to move ${real_target}"
            FAILED=1
        fi
    done

    if [ "$FAILED" -ne 0 ]; then
        log "ERROR: one or more FCKeditor directories could not be removed."
        exit 1
    fi
fi

# Verify that no FCKeditor directory remains under the install tree.
REMAINING="$(find "$INSTALL_ROOT" -type d -iname 'FCKeditor' 2>/dev/null)"
if [ -n "$REMAINING" ]; then
    log "ERROR: FCKeditor directories still present:"
    echo "$REMAINING"
    exit 1
fi

log "Verification passed: no FCKeditor directories remain under ${INSTALL_ROOT}."
log "Backup of removed files (if any): ${BACKUP_DIR}"
exit 0
#!/usr/bin/env bash
# Remediation: upgrade Joomla! 3.4.2 -> 3.9.14 (fixes CVE-2019-19846 SQLi)
# Strategy: patch_update from the upstream vendor tarball.
# - Stage everything first. Nothing under the web root is touched until the
#   download, extraction, and version checks have all succeeded.
# - Preserve configuration.php, images/, tmp/, logs/, .htaccess, robots.txt,
#   and the installation/ directory is not restored.
# - Joomla 3.9 may require a database schema update from the administrator UI
#   after the file upgrade. Files are upgraded and the site keeps serving.

set -euo pipefail
umask 022

export DEBIAN_FRONTEND=noninteractive

readonly JOOMLA_ROOT="/var/www/html"
readonly TARGET_VERSION="3.9.14"
readonly PKG_URL="https://github.com/joomla/joomla-cms/releases/download/${TARGET_VERSION}/Joomla_${TARGET_VERSION}-Stable-Full_Package.tar.gz"
readonly TS="$(date -u +%Y%m%dT%H%M%SZ)"
readonly BACKUP_DIR="/root"
readonly BACKUP_FILE="${BACKUP_DIR}/joomla-pre-${TARGET_VERSION}-${TS}.tar.gz"
readonly WORK_DIR="$(mktemp -d /tmp/joomla-upgrade.XXXXXX)"
readonly PKG_FILE="${WORK_DIR}/joomla-${TARGET_VERSION}.tar.gz"
readonly STAGE_DIR="${WORK_DIR}/stage"

cleanup() {
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

log() {
    printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*"
}

die() {
    log "ERROR: $*"
    exit 1
}

# Returns 0 if version $1 is strictly lower than $2 (dotted numeric versions).
version_lt() {
    [ "$1" = "$2" ] && return 1
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]
}

get_installed_version() {
    local manifest="${JOOMLA_ROOT}/administrator/manifests/files/joomla.xml"
    [ -f "${manifest}" ] || return 1
    sed -n 's:.*<version>\([^<]*\)</version>.*:\1:p' "${manifest}" | head -n1
}

# 1. Verify this is a Joomla installation that needs the fix.
[ -d "${JOOMLA_ROOT}" ] || die "web root ${JOOMLA_ROOT} not found"

CURRENT_VERSION="$(get_installed_version || true)"
[ -n "${CURRENT_VERSION}" ] || die "could not determine installed Joomla version"
log "Installed Joomla version: ${CURRENT_VERSION}"

if ! version_lt "${CURRENT_VERSION}" "${TARGET_VERSION}"; then
    log "Joomla ${CURRENT_VERSION} is not older than ${TARGET_VERSION}; nothing to do."
    exit 0
fi

command -v curl >/dev/null 2>&1 || die "curl is required"
command -v tar  >/dev/null 2>&1 || die "tar is required"

# 2. Back up the current installation (web root and config) before changing anything.
log "Creating backup: ${BACKUP_FILE}"
tar -czf "${BACKUP_FILE}" -C "$(dirname "${JOOMLA_ROOT}")" "$(basename "${JOOMLA_ROOT}")" \
    || die "backup failed"

# 3. Download the official full package for the target version.
log "Downloading Joomla ${TARGET_VERSION} package"
curl -fsSL --retry 3 --retry-delay 5 -o "${PKG_FILE}" "${PKG_URL}" \
    || die "download failed from ${PKG_URL}"
[ -s "${PKG_FILE}" ] || die "downloaded package is empty"

# 4. Extract into the staging area.
mkdir -p "${STAGE_DIR}"
tar -xzf "${PKG_FILE}" -C "${STAGE_DIR}" || die "extraction failed"

# Confirm the staged package is the expected version.
STAGED_VERSION="$(sed -n 's:.*<version>\([^<]*\)</version>.*:\1:p' \
    "${STAGE_DIR}/administrator/manifests/files/joomla.xml" 2>/dev/null | head -n1 || true)"
[ "${STAGED_VERSION}" = "${TARGET_VERSION}" ] \
    || die "staged package version '${STAGED_VERSION}' does not match ${TARGET_VERSION}"

# 5. Overlay the new core files, excluding site-specific and sensitive paths.
#    configuration.php holds DB credentials and secrets and must not be replaced.
log "Applying core files (preserving configuration and user content)"
tar -cf - -C "${STAGE_DIR}" \
    --exclude='./configuration.php'  --exclude='configuration.php' \
    --exclude='./images'             --exclude='images' \
    --exclude='./tmp'                --exclude='tmp' \
    --exclude='./logs'               --exclude='logs' \
    --exclude='./.htaccess'          --exclude='.htaccess' \
    --exclude='./robots.txt'         --exclude='robots.txt' \
    --exclude='./installation'       --exclude='installation' \
    . \
    | tar -xf - -C "${JOOMLA_ROOT}" || die "failed to overlay new files"

# 6. Make sure the files are owned by the Apache user and not world-writable.
APACHE_USER="www-data"
if id "${APACHE_USER}" >/dev/null 2>&1; then
    chown -R "${APACHE_USER}:${APACHE_USER}" "${JOOMLA_ROOT}"
fi
mkdir -p "${JOOMLA_ROOT}/tmp" "${JOOMLA_ROOT}/logs"
if id "${APACHE_USER}" >/dev/null 2>&1; then
    chown -R "${APACHE_USER}:${APACHE_USER}" "${JOOMLA_ROOT}/tmp" "${JOOMLA_ROOT}/logs"
fi

# 7. Verify the result.
NEW_VERSION="$(get_installed_version || true)"
[ "${NEW_VERSION}" = "${TARGET_VERSION}" ] \
    || die "post-upgrade version check failed (found '${NEW_VERSION}')"

[ -f "${JOOMLA_ROOT}/configuration.php" ] \
    || die "configuration.php missing after upgrade; restore from ${BACKUP_FILE}"

log "Joomla upgraded from ${CURRENT_VERSION} to ${NEW_VERSION}."
log "Backup retained at ${BACKUP_FILE}."
log "Note: complete any pending database schema update in the Joomla administrator (System > Maintenance > Database)."
exit 0
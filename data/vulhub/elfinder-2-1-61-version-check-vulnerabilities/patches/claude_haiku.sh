#!/bin/bash
set -eu
export DEBIAN_FRONTEND=noninteractive

TARGET_VERSION="2.1.61"
WORK_DIR="$(mktemp -d /tmp/elfinder-remediation.XXXXXX)"
BACKUP_DIR="/var/backups/elfinder-remediation-$(date -u +%Y%m%dT%H%M%SZ)"
NEW_TREE="${WORK_DIR}/new"
ARCHIVE="${WORK_DIR}/elfinder.tar.gz"

log() { echo "[elfinder-remediation] $*"; }
die() { echo "[elfinder-remediation] ERROR: $*" >&2; exit 1; }

cleanup() { rm -rf "${WORK_DIR}" 2>/dev/null || true; }
trap cleanup EXIT

# Returns 0 if version $1 < version $2
version_lt() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]
}

# Extracts an x.y.z elFinder version from an installation root
get_version() {
    local root="$1" f v=""
    for f in "${root}/php/elFinder.class.php" "${root}/js/elfinder.full.js" \
             "${root}/js/elfinder.min.js" "${root}/js/elfinder.js"; do
        [ -f "${f}" ] || continue
        v=$(grep -m1 -oE 'elFinder[^0-9]{0,60}[0-9]+\.[0-9]+\.[0-9]+' "${f}" 2>/dev/null \
            | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)
        [ -n "${v}" ] && break
    done
    printf '%s' "${v}"
}

# Discover installations: a root directory containing php/connector.minimal.php
log "Searching for elFinder installations"
ROOTS=$(find /var/www /srv /opt /usr/share /usr/local /var/lib /home -type f \
        -name connector.minimal.php -path '*/php/*' 2>/dev/null \
        | while read -r p; do d=$(dirname "$p"); dirname "$d"; done | sort -u || true)

[ -n "${ROOTS}" ] || die "No elFinder installation (php/connector.minimal.php) found"

TO_UPDATE=""
for root in ${ROOTS}; do
    v=$(get_version "${root}")
    if [ -z "${v}" ]; then
        log "Version unknown for ${root}; treating as vulnerable"
        TO_UPDATE="${TO_UPDATE} ${root}"
    elif version_lt "${v}" "${TARGET_VERSION}"; then
        log "Vulnerable elFinder ${v} at ${root}"
        TO_UPDATE="${TO_UPDATE} ${root}"
    else
        log "elFinder ${v} at ${root} is not affected"
    fi
done

[ -n "${TO_UPDATE// /}" ] || { log "Nothing to remediate"; exit 0; }

# Download the fixed upstream release
log "Downloading elFinder ${TARGET_VERSION}"
DOWNLOADED=0
for url in \
    "https://github.com/Studio-42/elFinder/archive/refs/tags/${TARGET_VERSION}.tar.gz" \
    "https://github.com/Studio-42/elFinder/archive/refs/tags/v${TARGET_VERSION}.tar.gz" \
    "https://codeload.github.com/Studio-42/elFinder/tar.gz/refs/tags/${TARGET_VERSION}"; do
    if curl -fsSL --retry 3 --connect-timeout 20 -o "${ARCHIVE}" "${url}" 2>/dev/null; then
        DOWNLOADED=1
        break
    fi
done
[ "${DOWNLOADED}" -eq 1 ] || die "Could not download elFinder ${TARGET_VERSION} from upstream"

mkdir -p "${NEW_TREE}"
tar -xzf "${ARCHIVE}" -C "${NEW_TREE}" --strip-components=1 \
    || die "Failed to extract elFinder archive"

NEW_VERSION=$(get_version "${NEW_TREE}")
[ -n "${NEW_VERSION}" ] || die "Could not determine version of downloaded elFinder"
version_lt "${NEW_VERSION}" "${TARGET_VERSION}" && die "Downloaded version ${NEW_VERSION} is below ${TARGET_VERSION}"
[ -f "${NEW_TREE}/php/connector.minimal.php" ] || die "Downloaded archive lacks php/connector.minimal.php"
log "Downloaded elFinder ${NEW_VERSION}"

mkdir -p "${BACKUP_DIR}"

# Upgrade each vulnerable installation in place, preserving ownership
for root in ${TO_UPDATE}; do
    log "Backing up ${root}"
    tar -C "$(dirname "${root}")" -czf "${BACKUP_DIR}/$(echo "${root}" | tr '/' '_').tar.gz" \
        "$(basename "${root}")" || die "Backup of ${root} failed"

    owner=$(stat -c '%u:%g' "${root}")

    log "Upgrading ${root} to ${NEW_VERSION}"
    cp -a "${NEW_TREE}/." "${root}/" || die "Failed to copy new files into ${root}"
    chown -R "${owner}" "${root}"
    chmod -R a+rX "${root}"

    v_after=$(get_version "${root}")
    if [ -z "${v_after}" ] || version_lt "${v_after}" "${TARGET_VERSION}"; then
        die "Post-upgrade version check failed for ${root} (found '${v_after:-unknown}')"
    fi
    log "Verified ${root} is now elFinder ${v_after}"
done

log "Remediation complete; backups stored in ${BACKUP_DIR}"
exit 0
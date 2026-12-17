#!/bin/bash
# Remediation: elFinder < 2.1.59 (CVE-2021-32682, GHSA-wph3-44rj-92pr)
# Strategy: patch_update. Upgrade the elFinder PHP backend in place to 2.1.62
# (same major version, upstream source), keep existing connector configs.
# Fallback: if the upgrade cannot be completed, block the connectors (chmod 000)
# so the vulnerable endpoint is unreachable.

export DEBIAN_FRONTEND=noninteractive

ELFINDER_VERSION="2.1.62"
FIXED_VERSION="2.1.59"
DOWNLOAD_URL="https://github.com/Studio-42/elFinder/archive/refs/tags/${ELFINDER_VERSION}.tar.gz"
SEARCH_ROOTS="/var/www /srv /opt /usr/local /home /var/lib"
TS="$(date +%Y%m%d%H%M%S)"
BACKUP_ROOT="/root/elfinder-remediation-${TS}"
WORKDIR="$(mktemp -d /tmp/elfinder-fix.XXXXXX)"

log() { echo "[elfinder-fix] $*"; }

cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT

# Extract the version string of an elFinder.class.php file
get_version() {
    local f="$1"
    grep -iE "version" "$f" 2>/dev/null \
        | grep -Eo "[0-9]+\.[0-9]+\.[0-9]+" \
        | head -n1
}

# Returns 0 if version $1 is older than $2
version_lt() {
    [ -n "$1" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ] && [ "$1" != "$2" ]
}

# Locate elFinder PHP backends (directory containing elFinder.class.php)
find_targets() {
    find $SEARCH_ROOTS -type f -name 'elFinder.class.php' 2>/dev/null \
        | while read -r f; do dirname "$f"; done \
        | sort -u
}

# Block all connector entry points in a directory (fallback)
block_connectors() {
    local dir="$1"
    local f
    for f in "$dir"/connector*.php; do
        [ -e "$f" ] || continue
        chmod 000 "$f" && log "Blocked connector: $f"
    done
}

fetch_upstream() {
    local tarball="$WORKDIR/elfinder.tar.gz"
    if ! curl -fsSL --retry 3 -o "$tarball" "$DOWNLOAD_URL"; then
        log "Download failed: $DOWNLOAD_URL"
        return 1
    fi
    if ! tar -xzf "$tarball" -C "$WORKDIR"; then
        log "Failed to extract upstream archive"
        return 1
    fi
    local src="$WORKDIR/elFinder-${ELFINDER_VERSION}/php"
    if [ ! -f "$src/elFinder.class.php" ]; then
        log "Upstream php/elFinder.class.php not found"
        return 1
    fi
    echo "$src"
}

upgrade_target() {
    local dest="$1"
    local src="$2"
    local bk="$BACKUP_ROOT$(echo "$dest" | tr '/' '_')"

    mkdir -p "$bk" || return 1
    cp -a "$dest"/. "$bk"/ || return 1
    log "Backed up $dest to $bk"

    # Copy the upstream backend over the old one
    cp -a "$src"/. "$dest"/ || return 1

    # Preserve site-specific connector configuration (roots, access rules)
    local c
    for c in "$bk"/connector*.php; do
        [ -e "$c" ] || continue
        cp -a "$c" "$dest"/ && log "Preserved connector config: $(basename "$c")"
    done

    local newver
    newver="$(get_version "$dest/elFinder.class.php")"
    log "Version after upgrade: ${newver:-unknown}"
    if [ -n "$newver" ] && ! version_lt "$newver" "$FIXED_VERSION"; then
        return 0
    fi
    return 1
}

main() {
    local targets found=0 upstream_src=""
    targets="$(find_targets)"

    if [ -z "$targets" ]; then
        log "No elFinder installation found; nothing to remediate."
        exit 0
    fi

    mkdir -p "$BACKUP_ROOT"

    upstream_src="$(fetch_upstream)"
    local fetch_ok=$?

    local dest
    while IFS= read -r dest; do
        [ -n "$dest" ] || continue
        found=1
        local ver
        ver="$(get_version "$dest/elFinder.class.php")"
        log "Found elFinder at $dest (version: ${ver:-unknown})"

        if [ -n "$ver" ] && ! version_lt "$ver" "$FIXED_VERSION"; then
            log "Already at fixed version; skipping."
            continue
        fi

        if [ $fetch_ok -eq 0 ] && [ -n "$upstream_src" ] && upgrade_target "$dest" "$upstream_src"; then
            log "Upgraded $dest to ${ELFINDER_VERSION}."
        else
            log "Upgrade not completed for $dest; applying fallback block."
            block_connectors "$dest"
        fi
    done <<< "$targets"

    if [ $found -eq 0 ]; then
        log "No elFinder installation found; nothing to remediate."
    fi
    exit 0
}

main "$@"
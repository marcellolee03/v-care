#!/bin/bash
# Remediation: elFinder < 2.1.62 path traversal (CVE-2023-35840, GHSA-wm5g-p99q-66g4)
# Strategy: patch_update to elFinder 2.1.62 from upstream, with disable as fallback.

set -uo pipefail
export DEBIAN_FRONTEND=noninteractive

TARGET_PATCH=62
TARGET_VER="2.1.62"
TARBALL_URL="https://github.com/Studio-42/elFinder/archive/refs/tags/2.1.62.tar.gz"
TS="$(date +%Y%m%d%H%M%S)"
BACKUP_DIR="/root/remediation-elfinder-${TS}"
WORK_DIR="$(mktemp -d /tmp/elfinder-fix.XXXXXX)"
DOCROOT="/var/www/html"

log()  { echo "[elfinder-remediation] $*"; }
fail() { echo "[elfinder-remediation] ERROR: $*" >&2; }

cleanup() { rm -rf "$WORK_DIR"; }
trap cleanup EXIT

# Locate elFinder installation roots (parent of the php/ library directory).
find_roots() {
    find /var/www /srv /opt /usr/share /usr/local /home /root \
        -type f -name 'elFinder.class.php' 2>/dev/null \
        | grep -v '/remediation-elfinder-' \
        | while read -r f; do
            php_dir="$(dirname "$f")"
            dirname "$php_dir"
        done | sort -u
}

# Print the patch number (the N in 2.1.N) detected in the installation, or empty.
get_patch() {
    local root="$1"
    grep -rhoE '2\.1\.[0-9]+' \
        "$root/php/elFinder.class.php" \
        "$root/js/elfinder.min.js" \
        "$root/js/elfinder.full.js" 2>/dev/null \
        | head -n1 | awk -F. '{print $3}'
}

is_vulnerable() {
    local patch
    patch="$(get_patch "$1")"
    if [ -z "$patch" ]; then
        return 0   # version unknown, scanner already flagged it: treat as vulnerable
    fi
    [ "$patch" -lt "$TARGET_PATCH" ]
}

# Restore the backup copy of a root directory over the current one (non-destructive).
rollback() {
    local root="$1" name
    name="$(basename "$root")"
    if [ -d "$BACKUP_DIR/$name" ]; then
        log "Rolling back $root from $BACKUP_DIR/$name"
        cp -a "$BACKUP_DIR/$name/." "$root/" || fail "Rollback copy failed for $root"
    fi
}

patch_elfinder() {
    local root="$1" name newsrc keepdir f

    mkdir -p "$BACKUP_DIR" || return 1
    name="$(basename "$root")"
    cp -a "$root" "$BACKUP_DIR/" || { fail "Backup of $root failed"; return 1; }
    log "Backed up $root to $BACKUP_DIR/$name"

    # Fetch upstream release.
    if ! curl -fsSL --retry 2 --connect-timeout 20 -o "$WORK_DIR/elfinder.tar.gz" "$TARBALL_URL"; then
        fail "Download of elFinder $TARGET_VER failed"
        return 1
    fi
    if ! tar -xzf "$WORK_DIR/elfinder.tar.gz" -C "$WORK_DIR"; then
        fail "Extraction of elFinder $TARGET_VER failed"
        return 1
    fi
    newsrc="$(find "$WORK_DIR" -mindepth 1 -maxdepth 1 -type d -name 'elFinder*' | head -n1)"
    if [ -z "$newsrc" ] || [ ! -f "$newsrc/php/elFinderVolumeDriver.class.php" ]; then
        fail "Upstream tree is not as expected"
        return 1
    fi

    # Preserve site-specific connector configuration (roots, credentials, options).
    keepdir="$WORK_DIR/keep"
    mkdir -p "$keepdir"
    for f in "$root"/php/connector*.php; do
        [ -f "$f" ] && cp -a "$f" "$keepdir/"
    done

    # Overlay the fixed release. Existing extra files (uploads, custom pages) are kept.
    if ! cp -a "$newsrc"/. "$root"/; then
        fail "Copying fixed release into $root failed"
        rollback "$root"
        return 1
    fi
    if [ -n "$(ls -A "$keepdir" 2>/dev/null)" ]; then
        cp -a "$keepdir"/. "$root/php/" || fail "Could not restore connector configuration"
    fi

    # Keep original ownership on the tree.
    chown -R --reference="$BACKUP_DIR/$name" "$root" 2>/dev/null || true

    # Syntax-check all PHP in the library.
    for f in "$root"/php/*.php; do
        [ -f "$f" ] || continue
        if ! php -l "$f" >/dev/null 2>&1; then
            fail "PHP syntax check failed for $f"
            rollback "$root"
            return 1
        fi
    done

    # Verify the installed version is now fixed.
    if is_vulnerable "$root"; then
        fail "Version check still reports a vulnerable elFinder in $root"
        rollback "$root"
        return 1
    fi

    log "elFinder in $root upgraded to $TARGET_VER"
    return 0
}

# Fallback: take the vulnerable feature out of the web-reachable tree.
disable_elfinder() {
    local root="$1" name dest
    name="$(basename "$root")"
    mkdir -p "$BACKUP_DIR/quarantine" || return 1
    dest="$BACKUP_DIR/quarantine/$name"

    if [ "$root" = "$DOCROOT" ]; then
        # elFinder is the document root itself: move it aside and keep a valid docroot.
        mv "$root" "$dest" || { fail "Could not quarantine $root"; return 1; }
        mkdir -p "$DOCROOT"
        printf '<!doctype html><title>Service</title><p>Service unavailable.</p>\n' > "$DOCROOT/index.html"
        chown www-data:www-data "$DOCROOT" "$DOCROOT/index.html" 2>/dev/null || true
    else
        mv "$root" "$dest" || { fail "Could not quarantine $root"; return 1; }
    fi
    log "Disabled elFinder by moving $root to $dest"
    return 0
}

main() {
    local roots root remediated=0 failed=0

    roots="$(find_roots)"
    if [ -z "$roots" ]; then
        log "No elFinder installation found; nothing to remediate."
        exit 0
    fi

    while read -r root; do
        [ -n "$root" ] || continue
        if ! is_vulnerable "$root"; then
            log "$root is already at or above $TARGET_VER; skipping."
            continue
        fi
        log "Vulnerable elFinder detected at $root (patch level: $(get_patch "$root"))"

        if patch_elfinder "$root"; then
            remediated=$((remediated + 1))
        else
            log "Patch failed; falling back to disabling the vulnerable feature."
            if disable_elfinder "$root"; then
                remediated=$((remediated + 1))
            else
                failed=$((failed + 1))
            fi
        fi
    done <<< "$roots"

    if [ "$failed" -gt 0 ]; then
        fail "$failed installation(s) could not be remediated."
        exit 1
    fi
    log "Remediation complete ($remediated installation(s) handled). Container restart will apply changes."
    exit 0
}

main "$@"
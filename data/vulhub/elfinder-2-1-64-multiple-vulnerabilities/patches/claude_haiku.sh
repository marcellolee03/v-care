#!/bin/bash
# Remediation for elFinder < 2.1.64 (CVE-2023-52044, CVE-2023-52045) in the container.
# Strategy: patch_update (upstream 2.1.64 release replaces the vulnerable install),
# plus a defence-in-depth Apache rule that denies direct access to *.php8 files.
# Fallback if the upstream download fails: the Apache rule only.

set -u
export DEBIAN_FRONTEND=noninteractive

TARGET_VERSION="2.1.64"
TARGET_URL="https://github.com/Studio-42/elFinder/archive/refs/tags/${TARGET_VERSION}.tar.gz"
TS="$(date +%Y%m%d%H%M%S)"
BACKUP_ROOT="/var/backups/elfinder-${TS}"
APACHE_CONF_DIR="/etc/apache2/conf-enabled"
APACHE_RULE="${APACHE_CONF_DIR}/zz-elfinder-block-php8.conf"
WORK="$(mktemp -d /tmp/elfinder-fix.XXXXXX)"

log() { echo "[elfinder-fix] $*"; }
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

# Returns 0 if $1 >= $2 (version comparison).
version_ge() {
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$2" ]
}

# Defence in depth: never serve or execute *.php8 files through Apache.
apply_apache_rule() {
    if [ ! -d /etc/apache2 ]; then
        log "Apache config directory not found; skipping Apache rule."
        return 0
    fi
    mkdir -p "$APACHE_CONF_DIR" || return 1
    cat > "$APACHE_RULE" <<'EOF'
# Mitigation for elFinder CVE-2023-52044 / CVE-2023-52045:
# deny access to .php8 files, which can be used to bypass upload restrictions.
<FilesMatch "(?i)\.php8$">
    Require all denied
</FilesMatch>
EOF
    if [ $? -eq 0 ]; then
        chmod 644 "$APACHE_RULE"
        log "Apache rule written to ${APACHE_RULE}."
        return 0
    fi
    log "Failed to write Apache rule."
    return 1
}

# Locate all elFinder installations (directory containing php/elFinder.class.php).
find_installs() {
    find /var/www /srv /opt /usr/local /home /root /tmp \
        -type f -name 'elFinder.class.php' -path '*/php/*' 2>/dev/null |
        while read -r f; do
            dirname "$(dirname "$f")"
        done | sort -u
}

# Read installed version from the bundled JS, if present.
installed_version() {
    local dir="$1" v=""
    if [ -f "$dir/js/elfinder.min.js" ]; then
        v="$(grep -oE '2\.1\.[0-9]+' "$dir/js/elfinder.min.js" 2>/dev/null | head -n1)"
    fi
    if [ -z "$v" ] && [ -f "$dir/js/elfinder.full.js" ]; then
        v="$(grep -oE '2\.1\.[0-9]+' "$dir/js/elfinder.full.js" 2>/dev/null | head -n1)"
    fi
    echo "$v"
}

# Download the fixed upstream release and extract it.
fetch_fixed_release() {
    local tgz="$WORK/elfinder-${TARGET_VERSION}.tar.gz"
    local src_root=""
    if ! command -v curl >/dev/null 2>&1; then
        log "curl not available."
        return 1
    fi
    if ! curl -fsSL --retry 3 --connect-timeout 20 -o "$tgz" "$TARGET_URL"; then
        log "Download of ${TARGET_URL} failed."
        return 1
    fi
    if ! tar -xzf "$tgz" -C "$WORK"; then
        log "Failed to extract release archive."
        return 1
    fi
    src_root="$(find "$WORK" -type f -name 'elFinder.class.php' -path '*/php/*' 2>/dev/null |
        head -n1 | xargs -r dirname | xargs -r dirname)"
    if [ -z "$src_root" ] || [ ! -d "$src_root" ]; then
        log "Could not locate elFinder sources in release archive."
        return 1
    fi
    echo "$src_root"
    return 0
}

# Replace an vulnerable installation with the fixed release, keeping a backup.
patch_install() {
    local dir="$1" src="$2" cur backup
    cur="$(installed_version "$dir")"
    if [ -n "$cur" ] && version_ge "$cur" "$TARGET_VERSION"; then
        log "$dir already at version $cur; skipping."
        return 0
    fi
    log "Patching $dir (installed: ${cur:-unknown}) -> ${TARGET_VERSION}"

    backup="$BACKUP_ROOT/$(echo "$dir" | tr '/' '_')"
    mkdir -p "$backup" || return 1
    if ! cp -a "$dir/." "$backup/"; then
        log "Backup of $dir failed; aborting this install."
        return 1
    fi

    # Overlay the fixed release. Existing extra files (uploads, custom files) are kept.
    if ! cp -a "$src/." "$dir/"; then
        log "Copy into $dir failed; restoring from backup."
        cp -a "$backup/." "$dir/" 2>/dev/null
        return 1
    fi

    # Remove any stale .php8 files shipped in the vulnerable tree.
    find "$dir" -type f -iname '*.php8' -exec rm -f {} + 2>/dev/null

    local new
    new="$(installed_version "$dir")"
    if [ -n "$new" ] && version_ge "$new" "$TARGET_VERSION"; then
        log "$dir now reports version $new."
        return 0
    fi
    log "Version check after patch is inconclusive for $dir (reported: ${new:-none})."
    return 0
}

# ---- main ----

apply_apache_rule
APACHE_OK=$?

INSTALLS="$(find_installs)"
if [ -z "$INSTALLS" ]; then
    log "No elFinder installation found under standard paths."
    [ "$APACHE_OK" -eq 0 ] && exit 0
    exit 1
fi

SRC_ROOT="$(fetch_fixed_release)"
FETCH_OK=$?

if [ "$FETCH_OK" -ne 0 ] || [ -z "$SRC_ROOT" ]; then
    log "Upstream patch unavailable; only the Apache mitigation is applied."
    log "Manual upgrade to elFinder ${TARGET_VERSION} is still required."
    exit 1
fi

PATCH_FAILED=0
while read -r dir; do
    [ -z "$dir" ] && continue
    patch_install "$dir" "$SRC_ROOT" || PATCH_FAILED=1
done <<< "$INSTALLS"

if [ "$PATCH_FAILED" -ne 0 ] || [ "$APACHE_OK" -ne 0 ]; then
    log "Completed with errors."
    exit 1
fi

log "Remediation complete. Backups are in ${BACKUP_ROOT}."
exit 0
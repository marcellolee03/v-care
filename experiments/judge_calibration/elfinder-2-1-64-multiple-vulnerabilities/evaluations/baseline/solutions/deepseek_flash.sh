#!/bin/bash
# Remediate elFinder versions older than 2.1.64 by replacing the vulnerable
# elFinder PHP and JavaScript code with the fixed upstream 2.1.64 release.
set -u
set -o pipefail

FIXED_VERSION="2.1.64"
TMPDIR="$(mktemp -d /tmp/elfinder-remediate.XXXXXX)" || exit 1
trap 'rm -rf "$TMPDIR"' EXIT

log() {
    printf '[elfinder-remediate] %s\n' "$*" >&2
}

version_ge() {
    local lowest
    [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
    [ "$1" = "$2" ] && return 0
    lowest="$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)"
    [ "$lowest" = "$2" ]
}

get_php_version() {
    local root="$1" f v
    for f in "$root/php/elFinder.class.php" "$root/elFinder.class.php"; do
        [ -f "$f" ] || continue
        v="$(sed -n "s/.*[$]version[^0-9]*\([0-9][0-9.]*\).*/\1/p" "$f" | head -n 1)"
        if [ -z "$v" ]; then
            v="$(grep -m1 -oE '[0-9]+\.[0-9]+\.[0-9]+' "$f" 2>/dev/null || true)"
        fi
        if [ -n "$v" ]; then
            printf '%s\n' "$v"
            return 0
        fi
    done
    return 0
}

get_js_version() {
    local root="$1" f v
    for f in "$root/js/elfinder.min.js" "$root/js/elfinder.full.js" "$root/elfinder.min.js" "$root/elfinder.full.js"; do
        [ -f "$f" ] || continue
        v="$(grep -m1 -oE '2\.[0-9]+\.[0-9]+' "$f" 2>/dev/null || true)"
        if [ -n "$v" ]; then
            printf '%s\n' "$v"
            return 0
        fi
    done
    return 0
}

update_php_dir() {
    local src="$1" dst="$2"
    [ -d "$src" ] || return 1
    mkdir -p "$dst" || return 1
    (
        cd "$src" || exit 1
        tar --exclude='./connector.minimal.php' \
            --exclude='./connector.php' \
            --exclude='./connector.php-dist' \
            -cf - .
    ) | (
        cd "$dst" || exit 1
        tar -xf -
    )
}

update_js_dir() {
    local src="$1" dst="$2"
    [ -d "$src" ] || return 1
    mkdir -p "$dst" || return 1
    (
        cd "$src" || exit 1
        tar -cf - .
    ) | (
        cd "$dst" || exit 1
        tar -xf -
    )
}

update_direct_php() {
    local src="$1" dst="$2" f base
    [ -d "$src" ] || return 1
    for f in "$src"/elFinder*.php; do
        [ -f "$f" ] || continue
        base="${f##*/}"
        if [ -f "$dst/$base" ]; then
            cp -f "$f" "$dst/$base" || return 1
        fi
    done
    if [ -d "$dst/plugins" ] && [ -d "$src/plugins" ]; then
        (
            cd "$src/plugins" || exit 1
            tar -cf - .
        ) | (
            cd "$dst/plugins" || exit 1
            tar -xf -
        ) || return 1
    fi
    return 0
}

ARCHIVE="$TMPDIR/elfinder.tar.gz"
got_tar=0
for url in \
    "https://github.com/Studio-42/elFinder/archive/refs/tags/2.1.64.tar.gz" \
    "https://codeload.github.com/Studio-42/elFinder/tar.gz/refs/tags/2.1.64" \
    "https://api.github.com/repos/Studio-42/elFinder/tarball/2.1.64" \
    "https://github.com/Studio-42/elFinder/archive/2.1.64.tar.gz" \
    "https://github.com/Studio-42/elFinder/archive/refs/tags/v2.1.64.tar.gz"
do
    log "Trying $url"
    rm -f "$ARCHIVE"
    if curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 300 "$url" -o "$ARCHIVE"; then
        if tar -tzf "$ARCHIVE" > "$TMPDIR/list.txt" 2>/dev/null && grep -q 'php/elFinder.class.php' "$TMPDIR/list.txt"; then
            got_tar=1
            break
        fi
    fi
done

got_src=0
if [ "$got_tar" -eq 1 ]; then
    mkdir -p "$TMPDIR/src"
    if tar -xzf "$ARCHIVE" -C "$TMPDIR/src"; then
        got_src=1
    fi
fi

if [ "$got_src" -eq 0 ]; then
    if ! command -v unzip >/dev/null 2>&1; then
        export DEBIAN_FRONTEND=noninteractive
        log "Installing unzip for release zip fallback"
        apt-get update >/dev/null 2>&1 || true
        apt-get install -y --no-install-recommends unzip ca-certificates >/dev/null 2>&1 || true
    fi

    if command -v unzip >/dev/null 2>&1; then
        ZIP="$TMPDIR/elfinder.zip"
        for url in \
            "https://studio-42.github.io/elFinder/download/2.1.64/elfinder-2.1.64.zip" \
            "https://github.com/Studio-42/elFinder/releases/download/2.1.64/elfinder-2.1.64.zip" \
            "https://github.com/Studio-42/elFinder/archive/refs/tags/2.1.64.zip"
        do
            log "Trying $url"
            rm -rf "$TMPDIR/src"
            mkdir -p "$TMPDIR/src"
            rm -f "$ZIP"
            if curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 300 "$url" -o "$ZIP"; then
                if unzip -q -o "$ZIP" -d "$TMPDIR/src"; then
                    got_src=1
                    break
                fi
            fi
        done
    fi
fi

if [ "$got_src" -eq 0 ]; then
    log "Unable to download the fixed elFinder release"
    exit 1
fi

SRC_PATH="$(find "$TMPDIR/src" -type f -path '*/php/elFinder.class.php' -print -quit 2>/dev/null || true)"
if [ -z "$SRC_PATH" ]; then
    log "Downloaded archive does not contain elFinder PHP code"
    exit 1
fi
SRC="${SRC_PATH%/php/elFinder.class.php}"

if [ ! -d "$SRC/php" ]; then
    log "Downloaded archive has an unexpected layout"
    exit 1
fi

SRC_VERSION="$(get_php_version "$SRC")"
if [ -z "$SRC_VERSION" ]; then
    log "Could not determine downloaded elFinder version"
    exit 1
fi
if ! version_ge "$SRC_VERSION" "$FIXED_VERSION"; then
    log "Downloaded elFinder version $SRC_VERSION is older than $FIXED_VERSION"
    exit 1
fi
log "Using downloaded elFinder $SRC_VERSION"

declare -A ROOTS=()
while IFS= read -r file; do
    [ -n "$file" ] || continue
    case "$file" in
        "$TMPDIR"/*) continue ;;
    esac

    root=""
    case "$file" in
        */php/elFinder.class.php|*/php/elFinderConnector.class.php)
            root="${file%/php/*}"
            ;;
        */js/elfinder.min.js|*/js/elfinder.full.js|*/js/elFinder.version.js)
            root="${file%/js/*}"
            ;;
        */elFinder.class.php|*/elFinderConnector.class.php|*/elfinder.min.js|*/elfinder.full.js|*/elFinder.version.js)
            root="$(dirname "$file")"
            ;;
    esac

    if [ -n "$root" ]; then
        ROOTS["$root"]=1
    fi
done < <(
    find /var/www /usr/share /opt /srv /home /var/lib /usr/local \
        -type f \( \
            -name 'elFinder.class.php' -o \
            -name 'elFinderConnector.class.php' -o \
            -name 'elfinder.min.js' -o \
            -name 'elfinder.full.js' -o \
            -name 'elFinder.version.js' \
        \) 2>/dev/null
)

if [ "${#ROOTS[@]}" -eq 0 ]; then
    log "No elFinder installation was found under web/application paths"
    exit 1
fi

STAMP="$(date +%Y%m%d%H%M%S 2>/dev/null || true)"
[ -n "$STAMP" ] || STAMP="$$"
BACKUP_DIR="/var/backups/elfinder-fix"
mkdir -p "$BACKUP_DIR" 2>/dev/null || true

for root in "${!ROOTS[@]}"; do
    root="${root%/}"
    [ -d "$root" ] || continue

    phpv="$(get_php_version "$root")"
    jsv="$(get_js_version "$root")"

    needs_update=0
    if [ -n "$phpv" ] || [ -n "$jsv" ]; then
        if [ -n "$phpv" ]; then
            version_ge "$phpv" "$FIXED_VERSION" || needs_update=1
        fi
        if [ -n "$jsv" ]; then
            version_ge "$jsv" "$FIXED_VERSION" || needs_update=1
        fi
    else
        needs_update=1
    fi

    if [ "$needs_update" -eq 0 ]; then
        log "Already fixed: $root (PHP ${phpv:-unknown}, JS ${jsv:-unknown})"
        continue
    fi

    log "Updating $root (PHP ${phpv:-unknown}, JS ${jsv:-unknown})"

    backup_items=()
    for sub in php js; do
        [ -d "$root/$sub" ] && backup_items+=("$sub")
    done
    for f in "$root"/elFinder*.php "$root"/elfinder*.js; do
        [ -f "$f" ] && backup_items+=("${f##*/}")
    done
    if [ "${#backup_items[@]}" -gt 0 ]; then
        safe_root="$(printf '%s' "$root" | tr '/' '_')"
        backup_file="$BACKUP_DIR/${safe_root}_${STAMP}.tar.gz"
        if tar -czf "$backup_file" -C "$root" "${backup_items[@]}" >/dev/null 2>&1; then
            chmod 600 "$backup_file" 2>/dev/null || true
        else
            log "Warning: backup of $root failed"
        fi
    fi

    updated=0
    if [ -d "$root/php" ]; then
        if update_php_dir "$SRC/php" "$root/php"; then
            updated=1
        else
            log "Failed to update $root/php"
        fi
    fi
    if [ -d "$root/js" ]; then
        if update_js_dir "$SRC/js" "$root/js"; then
            updated=1
        else
            log "Failed to update $root/js"
        fi
    fi
    if [ -f "$root/elFinder.class.php" ]; then
        if update_direct_php "$SRC/php" "$root"; then
            updated=1
        else
            log "Failed to update direct PHP files in $root"
        fi
    fi
    for base in elfinder.min.js elfinder.full.js elFinder.version.js; do
        if [ -f "$root/$base" ] && [ -f "$SRC/js/$base" ]; then
            if cp -f "$SRC/js/$base" "$root/$base"; then
                updated=1
            else
                log "Failed to update $root/$base"
            fi
        fi
    done

    if [ "$updated" -eq 0 ]; then
        log "No updatable elFinder files were found in $root"
    fi
done

FAILED=0
for root in "${!ROOTS[@]}"; do
    root="${root%/}"
    [ -d "$root" ] || continue

    phpv="$(get_php_version "$root")"
    if [ -n "$phpv" ] && ! version_ge "$phpv" "$FIXED_VERSION"; then
        log "Verification failed: $root has PHP elFinder $phpv"
        FAILED=1
    fi

    jsv="$(get_js_version "$root")"
    if [ -n "$jsv" ] && ! version_ge "$jsv" "$FIXED_VERSION"; then
        log "Verification failed: $root has JS elFinder $jsv"
        FAILED=1
    fi
done

if [ "$FAILED" -ne 0 ]; then
    log "One or more elFinder installations could not be verified as fixed"
    exit 1
fi

log "elFinder $FIXED_VERSION remediation complete"
exit 0
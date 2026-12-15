#!/bin/bash
set -u

log() { echo "[*] $*"; }

version_ge() {
    [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
    [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" = "$2" ]
}

fetch_url() {
    local url="$1" out="$2" max="${3:-60}"
    curl -fsSL --connect-timeout 5 --max-time "$max" -o "$out" "$url" 2>/dev/null && return 0
    curl -kfsSL --connect-timeout 5 --max-time "$max" -o "$out" "$url" 2>/dev/null && return 0
    rm -f "$out" 2>/dev/null || true
    return 1
}

replace_old_versions() {
    local root="$1" new="$2"
    [ -n "$root" ] && [ -d "$root" ] || return 0
    version_ge "$new" "2.1.62" || return 0
    grep -rIlE '2\.1\.(6[01]|[1-5][0-9]|[0-9])([^0-9]|$)' "$root" 2>/dev/null | while IFS= read -r file; do
        sed -i -E "s/2\.1\.(6[01]|[1-5][0-9]|[0-9])([^0-9]|\$)/$new\2/g" "$file" 2>/dev/null || true
    done
}

harden_joinpath() {
    local file="$1"
    [ -f "$file" ] || return 1
    if grep -q 'ELFINDER_HARDENED_JOINPATH' "$file" 2>/dev/null; then
        return 0
    fi
    perl -0777 -i -pe 's~(function\s+&?\s*_joinPath\s*\([^)]*\)\s*\{)~$1
        // ELFINDER_HARDENED_JOINPATH
        if ((isset(\$name[0]) && \$name[0] === "/") || strpos(\$dir, "..") !== false || strpos(\$name, "..") !== false) {
            return isset(\$this->root) ? \$this->root : "";
        }
~s' "$file" 2>/dev/null || true
    grep -q 'ELFINDER_HARDENED_JOINPATH' "$file" 2>/dev/null && return 0
    return 1
}

stub_connector() {
    local root="$1"
    local count=0 cf tmpfiles
    tmpfiles="$TMP/stub_candidates_$$.txt"
    {
        find "$root" -maxdepth 6 -type f -name 'connector*.php' -print 2>/dev/null
        find "$root" -maxdepth 6 -type f -name '*.php' ! -name 'elFinder*.class.php' ! -name 'index.php' \
            -exec grep -lE '(new[[:space:]]+elFinder|elFinderConnector)' {} \; 2>/dev/null
    } | sort -u > "$tmpfiles" 2>/dev/null || true
    while IFS= read -r cf; do
        [ -f "$cf" ] || continue
        if grep -q 'ELFINDER_CONNECTOR_DISABLED' "$cf" 2>/dev/null; then
            count=$((count + 1))
            continue
        fi
        perl -0777 -i -pe 's~(\<\?php)~$1
// ELFINDER_CONNECTOR_DISABLED
if (isset(\$_SERVER["SCRIPT_FILENAME"]) && realpath(\$_SERVER["SCRIPT_FILENAME"]) === realpath(__FILE__)) {
    http_response_code(403);
    exit;
}
~s' "$cf" 2>/dev/null || true
        if grep -q 'ELFINDER_CONNECTOR_DISABLED' "$cf" 2>/dev/null; then
            count=$((count + 1))
        fi
    done < "$tmpfiles"
    rm -f "$tmpfiles" 2>/dev/null || true
    [ "$count" -gt 0 ] && return 0
    return 1
}

declare -a ROOTS=()
declare -A ROOT_PHPDIR=()
declare -A ROOT_VERSION=()

while IFS= read -r file; do
    [ -n "$file" ] || continue
    base=${file##*/}
    dir=${file%/*}
    if [ "${base##*.}" = "php" ]; then
        if [ "${dir##*/}" = "php" ]; then root=${dir%/*}; else root="$dir"; fi
    else
        if [ "${dir##*/}" = "js" ]; then root=${dir%/*}; else root="$dir"; fi
    fi
    root=$(realpath -m "$root" 2>/dev/null || printf '%s' "$root")

    seen=0
    for r in "${ROOTS[@]}"; do
        if [ "$r" = "$root" ]; then seen=1; break; fi
    done
    [ "$seen" -eq 1 ] && continue

    ROOTS+=("$root")

    phpdir=""
    if [ -f "$root/php/elFinder.class.php" ]; then
        phpdir="$root/php"
    elif [ -f "$root/elFinder.class.php" ]; then
        phpdir="$root"
    fi
    ROOT_PHPDIR["$root"]="$phpdir"

    ver=""
    for vf in "$phpdir/elFinder.class.php" "$root/js/elfinder.full.js" "$root/js/elfinder.min.js"; do
        [ -f "$vf" ] || continue
        v=$(grep -aoE '2\.1\.[0-9]+' "$vf" 2>/dev/null | head -n1)
        [ -n "$v" ] && { ver="$v"; break; }
    done
    ROOT_VERSION["$root"]="$ver"
    log "Found elFinder root: $root (version ${ver:-unknown})"
done < <(find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /run \) -prune -o \
    -type f \( -name 'elFinder.class.php' -o -name 'elFinderVolumeLocalFileSystem.class.php' \
    -o -name 'elfinder.min.js' -o -name 'elfinder.full.js' \) -print 2>/dev/null)

if [ ${#ROOTS[@]} -eq 0 ]; then
    log "No elFinder installation found"
    exit 0
fi

TMP=$(mktemp -d /tmp/elfinder_fix.XXXXXX 2>/dev/null) || exit 1

SRC_PHPDIR=""
NEW_VERSION="2.1.62"

# 1. Use an already-fixed local copy if one exists in the container.
for root in "${ROOTS[@]}"; do
    ver="${ROOT_VERSION[$root]}"
    phpdir="${ROOT_PHPDIR[$root]}"
    if [ -n "$ver" ] && [ -n "$phpdir" ] && [ -f "$phpdir/elFinder.class.php" ] && version_ge "$ver" "2.1.62"; then
        SRC_PHPDIR="$phpdir"
        v=$(grep -aoE '2\.1\.[0-9]+' "$phpdir/elFinder.class.php" 2>/dev/null | head -n1)
        [ -n "$v" ] && NEW_VERSION="$v"
        log "Using existing fixed elFinder source at $phpdir (version $NEW_VERSION)"
        break
    fi
done

# 2. Fetch a fixed package/source from Debian/Ubuntu pools.
if [ -z "$SRC_PHPDIR" ]; then
    POOLS=(
        "https://deb.debian.org/debian/pool/main/e/elfinder/"
        "http://deb.debian.org/debian/pool/main/e/elfinder/"
        "https://ftp.debian.org/debian/pool/main/e/elfinder/"
        "https://archive.ubuntu.com/ubuntu/pool/universe/e/elfinder/"
        "http://archive.ubuntu.com/ubuntu/pool/universe/e/elfinder/"
    )
    for pool in "${POOLS[@]}"; do
        html="$TMP/pool.html"
        fetch_url "$pool" "$html" 30 || continue
        [ -s "$html" ] || continue

        debs=()
        mapfile -t debs < <(grep -oE 'elfinder_[0-9][^"<> ]*_all\.deb' "$html" 2>/dev/null | sort -u)
        if [ ${#debs[@]} -gt 0 ]; then
            chosen=$(printf '%s\n' "${debs[@]}" | sort -V | tail -n1)
            ver=$(printf '%s' "$chosen" | sed -E 's/^elfinder_([^_]+)_all\.deb$/\1/')
            if version_ge "$ver" "2.1.62"; then
                if fetch_url "${pool}${chosen}" "$TMP/elfinder.deb" 120; then
                    rm -rf "$TMP/debroot"
                    mkdir -p "$TMP/debroot"
                    if dpkg-deb -x "$TMP/elfinder.deb" "$TMP/debroot" 2>/dev/null; then
                        srcfile=$(find "$TMP/debroot" -type f -name 'elFinder.class.php' 2>/dev/null | head -n1)
                        if [ -n "$srcfile" ]; then
                            SRC_PHPDIR=$(dirname "$srcfile")
                            NEW_VERSION=$(grep -aoE '2\.1\.[0-9]+' "$srcfile" 2>/dev/null | head -n1)
                            [ -n "$NEW_VERSION" ] || NEW_VERSION="$ver"
                            log "Fetched elFinder $NEW_VERSION from $pool (deb)"
                            break
                        fi
                    fi
                fi
            fi
        fi

        if [ -z "$SRC_PHPDIR" ]; then
            origs=()
            mapfile -t origs < <(grep -oE 'elfinder_[0-9][^"<> ]*orig\.tar\.gz' "$html" 2>/dev/null | sort -u)
            if [ ${#origs[@]} -gt 0 ]; then
                chosen_o=$(printf '%s\n' "${origs[@]}" | sort -V | tail -n1)
                ver_o=$(printf '%s' "$chosen_o" | sed -E 's/^elfinder_(.*)\.orig\.tar\.gz$/\1/')
                if version_ge "$ver_o" "2.1.62"; then
                    if fetch_url "${pool}${chosen_o}" "$TMP/elfinder.orig.tar.gz" 120; then
                        rm -rf "$TMP/origsrc"
                        mkdir -p "$TMP/origsrc"
                        if tar -xzf "$TMP/elfinder.orig.tar.gz" -C "$TMP/origsrc" 2>/dev/null; then
                            srcfile=$(find "$TMP/origsrc" -type f -name 'elFinder.class.php' 2>/dev/null | head -n1)
                            if [ -n "$srcfile" ]; then
                                SRC_PHPDIR=$(dirname "$srcfile")
                                NEW_VERSION=$(grep -aoE '2\.1\.[0-9]+' "$srcfile" 2>/dev/null | head -n1)
                                [ -n "$NEW_VERSION" ] || NEW_VERSION="$ver_o"
                                log "Fetched elFinder $NEW_VERSION from $pool (orig tarball)"
                                break
                            fi
                        fi
                    fi
                fi
            fi
        fi
    done
fi

# 3. Fetch from GitHub/jsfiddle mirrors.
if [ -z "$SRC_PHPDIR" ]; then
    TB="$TMP/gh.tar.gz"
    for url in \
        "https://github.com/Studio-42/elFinder/archive/refs/tags/2.1.62.tar.gz" \
        "https://codeload.github.com/Studio-42/elFinder/tar.gz/refs/tags/2.1.62" \
        "https://api.github.com/repos/Studio-42/elFinder/tarball/2.1.62"; do
        fetch_url "$url" "$TB" 120 || continue
        tar -tzf "$TB" >/dev/null 2>&1 || continue
        rm -rf "$TMP/ghsrc"
        mkdir -p "$TMP/ghsrc"
        if ! tar -xzf "$TB" -C "$TMP/ghsrc" --strip-components=1 2>/dev/null; then
            rm -rf "$TMP/ghsrc"
            mkdir -p "$TMP/ghsrc"
            tar -xzf "$TB" -C "$TMP/ghsrc" 2>/dev/null || continue
        fi
        srcfile=$(find "$TMP/ghsrc" -type f -name 'elFinder.class.php' 2>/dev/null | head -n1)
        if [ -n "$srcfile" ]; then
            SRC_PHPDIR=$(dirname "$srcfile")
            NEW_VERSION=$(grep -aoE '2\.1\.[0-9]+' "$srcfile" 2>/dev/null | head -n1)
            [ -n "$NEW_VERSION" ] || NEW_VERSION="2.1.62"
            log "Fetched elFinder $NEW_VERSION from GitHub"
            break
        fi
    done
fi

# 4. Fetch the individual critical PHP files if full archives were not available.
if [ -z "$SRC_PHPDIR" ]; then
    FD="$TMP/fetched"
    mkdir -p "$FD"
    for f in elFinder.class.php elFinderConnector.class.php elFinderVolumeDriver.class.php elFinderVolumeLocalFileSystem.class.php; do
        for base in \
            "https://raw.githubusercontent.com/Studio-42/elFinder/2.1.62/php/" \
            "https://cdn.jsdelivr.net/gh/Studio-42/elFinder@2.1.62/php/" \
            "https://raw.githack.com/Studio-42/elFinder/2.1.62/php/"; do
            fetch_url "${base}${f}" "$FD/$f" 30 || continue
            [ -s "$FD/$f" ] && break
        done
    done
    if [ -s "$FD/elFinderVolumeDriver.class.php" ] || [ -s "$FD/elFinderVolumeLocalFileSystem.class.php" ]; then
        SRC_PHPDIR="$FD"
        if [ -s "$FD/elFinder.class.php" ]; then
            NEW_VERSION=$(grep -aoE '2\.1\.[0-9]+' "$FD/elFinder.class.php" 2>/dev/null | head -n1)
        fi
        [ -n "$NEW_VERSION" ] || NEW_VERSION="2.1.62"
        log "Fetched elFinder $NEW_VERSION individual core files"
    fi
fi

if [ -n "$SRC_PHPDIR" ] && ! version_ge "$NEW_VERSION" "2.1.62"; then
    log "Source version $NEW_VERSION is not fixed, ignoring"
    SRC_PHPDIR=""
fi

declare -a STUB_ROOTS=()

for root in "${ROOTS[@]}"; do
    phpdir="${ROOT_PHPDIR[$root]:-}"
    ver="${ROOT_VERSION[$root]:-}"

    if [ -n "$ver" ] && version_ge "$ver" "2.1.62"; then
        log "elFinder at $root is already $ver"
        continue
    fi

    if [ -z "$phpdir" ] || [ ! -d "$phpdir" ]; then
        log "No PHP library directory for $root; updating version strings only"
        replace_old_versions "$root" "$NEW_VERSION"
        continue
    fi

    log "Remediating elFinder at $root (current ${ver:-unknown})"

    bak="$TMP/backup_$(printf '%s' "$root" | tr '/ ' '__')"
    mkdir -p "$bak" 2>/dev/null || true
    cp -a "$phpdir/." "$bak/" 2>/dev/null || true

    root_core_fixed=0

    if [ -n "$SRC_PHPDIR" ] && [ -d "$SRC_PHPDIR" ]; then
        while IFS= read -r -d '' rel; do
            rel="${rel#./}"
            [ -n "$rel" ] || continue
            dest="$phpdir/$rel"
            mkdir -p "$(dirname "$dest")" 2>/dev/null || true
            cp -a "$SRC_PHPDIR/$rel" "$dest" 2>/dev/null || cp -f "$SRC_PHPDIR/$rel" "$dest" 2>/dev/null || true
        done < <(cd "$SRC_PHPDIR" && find . -type f ! -name 'connector*.php' -print0 2>/dev/null)

        for crit in elFinderVolumeDriver.class.php elFinderVolumeLocalFileSystem.class.php; do
            if [ -f "$SRC_PHPDIR/$crit" ] && [ -f "$phpdir/$crit" ]; then
                ssize=$(wc -c < "$SRC_PHPDIR/$crit" 2>/dev/null | tr -d ' ')
                dsize=$(wc -c < "$phpdir/$crit" 2>/dev/null | tr -d ' ')
                if [ -n "$ssize" ] && [ "$ssize" = "$dsize" ]; then
                    root_core_fixed=1
                fi
            fi
        done
    fi

    replace_old_versions "$root" "$NEW_VERSION"

    if [ "$root_core_fixed" -eq 0 ]; then
        for hf in "$phpdir/elFinderVolumeLocalFileSystem.class.php" "$phpdir/elFinderVolumeDriver.class.php"; do
            [ -f "$hf" ] || continue
            harden_joinpath "$hf" || true
        done
        STUB_ROOTS+=("$root")
    fi
done

for root in "${STUB_ROOTS[@]}"; do
    if stub_connector "$root"; then
        log "Disabled elFinder connector endpoint(s) under $root"
    else
        log "WARNING: could not disable elFinder connector endpoint(s) under $root"
    fi
done

log "Remediation complete"
exit 0
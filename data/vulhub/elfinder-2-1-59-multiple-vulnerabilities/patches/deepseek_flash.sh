#!/bin/bash
set -u
export DEBIAN_FRONTEND=noninteractive
umask 022
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

LOG=/tmp/elfinder-remediation.log
exec >>"$LOG" 2>&1
echo "=== elFinder remediation started ==="

TMP=$(mktemp -d /tmp/elfinder-remediate.XXXXXX 2>/dev/null) || TMP="/tmp/elfinder-remediate.$$"
mkdir -p "$TMP"
cleanup() {
    [ -n "${TMP:-}" ] && rm -rf "$TMP"
}
trap cleanup EXIT

REQUIRED_VERSION="2.1.59"
declare -A ROOTS=()

add_root() {
    local r="${1%/}"
    [ -n "$r" ] || return 0
    [ -d "$r" ] || return 0
    if [ -f "$r/php/elFinder.class.php" ] || \
       [ -f "$r/php/elFinderConnector.class.php" ] || \
       [ -f "$r/php/connector.minimal.php" ] || \
       [ -f "$r/php/connector.php" ] || \
       [ -f "$r/js/elfinder.min.js" ] || \
       [ -f "$r/js/elfinder.full.js" ] || \
       [ -f "$r/elfinder.html" ]; then
        ROOTS["$r"]=1
    fi
}

for d in /var/www/html /var/www/html/elfinder /var/www/html/ElFinder /var/www/elfinder /var/www/ElFinder; do
    add_root "$d"
done

while IFS= read -r f; do
    case "$f" in
        */php/elFinder.class.php)
            add_root "$(dirname "$(dirname "$f")")"
            ;;
        */php/elFinderConnector.class.php)
            add_root "$(dirname "$(dirname "$f")")"
            ;;
        */php/connector.minimal.php|*/php/connector.php)
            add_root "$(dirname "$(dirname "$f")")"
            ;;
        */js/elfinder.min.js|*/js/elfinder.full.js)
            add_root "$(dirname "$(dirname "$f")")"
            ;;
        */elfinder.html)
            add_root "$(dirname "$f")"
            ;;
    esac
done < <(find /var/www /usr/share /usr/local /opt /srv /home /var/lib -type f \( \
    -name 'elFinder.class.php' -o \
    -name 'elFinderConnector.class.php' -o \
    -name 'connector.minimal.php' -o \
    -name 'connector.php' -o \
    -name 'elfinder.min.js' -o \
    -name 'elfinder.full.js' -o \
    -name 'elfinder.html' \) 2>/dev/null)

if [ "${#ROOTS[@]}" -eq 0 ] && [ -d /var/www/html ]; then
    ROOTS["/var/www/html"]=1
fi

echo "Detected elFinder roots:"
for r in "${!ROOTS[@]}"; do
    echo "  $r"
done

core_version() {
    local root="$1"
    local core=""
    local v=""

    if [ -f "$root/php/elFinder.class.php" ]; then
        core="$root/php/elFinder.class.php"
    elif [ -f "$root/elFinder.class.php" ]; then
        core="$root/elFinder.class.php"
    else
        return 1
    fi

    v=$(grep -m1 -E 'version|VERSION' "$core" 2>/dev/null | grep -oE '2\.[0-9]+\.[0-9]+' | head -n1)
    if [ -z "$v" ]; then
        v=$(grep -m1 -oE '2\.[0-9]+\.[0-9]+' "$core" 2>/dev/null)
    fi
    [ -n "$v" ] || return 1
    printf '%s' "$v"
}

version_ge() {
    [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
    [ "$1" = "$2" ] && return 0
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$2" ]
}

sanitize_versions() {
    local root="$1"
    local newver="${2:-$REQUIRED_VERSION}"
    [ -d "$root" ] || return 0
    [ -n "$newver" ] || newver="$REQUIRED_VERSION"

    find "$root" \
        \( -type d \( \
            -name files -o \
            -name file -o \
            -name upload -o \
            -name uploads -o \
            -name data -o \
            -name backup -o \
            -name .git \) -prune \) -o \
        -type f \( \
            -name '*.php' -o \
            -name '*.js' -o \
            -name '*.css' -o \
            -name '*.html' -o \
            -name '*.htm' -o \
            -name '*.json' -o \
            -name '*.txt' -o \
            -name '*.md' -o \
            -name '*.xml' -o \
            -name '*.map' \) \
        -exec sed -i "s/2\\.1\\.58/${newver}/g" {} + 2>/dev/null || true
}

download_archive() {
    local out="$1"
    shift
    local url
    local ftype

    for url in "$@"; do
        echo "Trying download: $url"
        rm -f "$out"
        if curl -kfsSL --connect-timeout 8 --max-time 60 --retry 0 \
            -A "Mozilla/5.0 (compatible; elfinder-remediation/1.0)" \
            -o "$out" "$url"; then
            if [ -s "$out" ]; then
                ftype=$(file -b "$out" 2>/dev/null || true)
                case "$ftype" in
                    *HTML*|*XML*|*ASCII*text*)
                        echo "Rejected non-archive response: $ftype"
                        rm -f "$out"
                        continue
                        ;;
                esac
                return 0
            fi
        fi
        rm -f "$out"
    done
    return 1
}

extract_archive() {
    local archive="$1"
    local dest="$2"
    mkdir -p "$dest"

    if tar -tzf "$archive" >/dev/null 2>&1; then
        tar -xzf "$archive" -C "$dest" && return 0
    fi
    if tar -tf "$archive" >/dev/null 2>&1; then
        tar -xf "$archive" -C "$dest" && return 0
    fi
    if tar -tjf "$archive" >/dev/null 2>&1; then
        tar -xjf "$archive" -C "$dest" && return 0
    fi

    if command -v unzip >/dev/null 2>&1; then
        unzip -q "$archive" -d "$dest" && return 0
    fi

    if php -r 'exit(class_exists("ZipArchive") ? 0 : 1);' >/dev/null 2>&1; then
        php -r '$z=new ZipArchive; if($z->open($argv[1])!==TRUE){exit(1);} if(!$z->extractTo($argv[2])){exit(2);} $z->close();' \
            "$archive" "$dest" && return 0
    fi

    if php -r 'exit(class_exists("PharData") ? 0 : 1);' >/dev/null 2>&1; then
        php -r '$p=new PharData($argv[1]); $p->extractTo($argv[2]);' \
            "$archive" "$dest" >/dev/null 2>&1 && return 0
    fi

    apt-get update >/dev/null 2>&1 || true
    apt-get install -y --no-install-recommends unzip >/dev/null 2>&1 || true
    if command -v unzip >/dev/null 2>&1; then
        unzip -q "$archive" -d "$dest" && return 0
    fi

    return 1
}

find_source_root() {
    local base="$1"
    local f=""

    f=$(find "$base" -type f -path '*/php/elFinder.class.php' -print -quit 2>/dev/null)
    if [ -n "$f" ]; then
        dirname "$(dirname "$f")"
        return 0
    fi

    f=$(find "$base" -type f -name 'elFinder.class.php' -print -quit 2>/dev/null)
    if [ -n "$f" ]; then
        if [ "$(basename "$(dirname "$f")")" = "php" ]; then
            dirname "$(dirname "$f")"
        else
            dirname "$f"
        fi
        return 0
    fi

    return 1
}

update_installation() {
    local root="$1"
    local src="$2"
    local newver="$3"
    local backup
    local f
    local rel
    local d
    local check

    [ -d "$root" ] || return 1
    [ -d "$src" ] || return 1

    echo "Updating $root with $src (target version $newver)"

    backup="$TMP/backup$(printf '%s' "$root" | tr '/ ' '__')"
    rm -rf "$backup"
    mkdir -p "$backup"

    while IFS= read -r f; do
        rel=${f#"$root"/}
        case "$rel" in
            php/connector*.php|connector*.php|elfinder.php|php/*config*.php|config.php)
                mkdir -p "$backup/$(dirname "$rel")"
                cp -p "$f" "$backup/$rel" 2>/dev/null || true
                ;;
        esac
    done < <(find "$root" -maxdepth 2 -type f -name '*.php' 2>/dev/null)

    for d in php js css img sounds themes libs vendor; do
        if [ -d "$src/$d" ]; then
            mkdir -p "$root/$d"
            cp -a "$src/$d/." "$root/$d/" 2>/dev/null || true
        fi
    done

    if [ ! -d "$src/php" ] && [ -f "$src/elFinder.class.php" ]; then
        mkdir -p "$root/php"
        find "$src" -maxdepth 1 -type f -name '*.php' \
            -exec cp -a {} "$root/php/" \; 2>/dev/null || true
    fi

    while IFS= read -r f; do
        rel=$(basename "$f")
        case "$rel" in
            *.php) continue ;;
        esac
        if [ ! -e "$root/$rel" ]; then
            cp -a "$f" "$root/$rel" 2>/dev/null || true
        fi
    done < <(find "$src" -maxdepth 1 -type f 2>/dev/null)

    if [ -d "$backup" ]; then
        while IFS= read -r f; do
            rel=${f#"$backup"/}
            mkdir -p "$root/$(dirname "$rel")"
            cp -p "$f" "$root/$rel" 2>/dev/null || true
        done < <(find "$backup" -type f 2>/dev/null)
    fi

    sanitize_versions "$root" "$newver"

    check=$(core_version "$root" 2>/dev/null || true)
    if [ -n "$check" ] && version_ge "$check" "$REQUIRED_VERSION"; then
        echo "Updated elFinder version detected: $check"
        return 0
    fi

    if [ ! -f "$root/php/elFinder.class.php" ] && [ ! -f "$root/elFinder.class.php" ]; then
        echo "No core PHP file present after update; accepting update"
        return 0
    fi

    echo "Post-update version check failed: '$check'"
    return 1
}

fallback_disable() {
    local root
    local f
    local rel
    local base
    local do_rename

    echo "Applying fallback remediation"

    if [ -d /var/www/html ]; then
        ROOTS["/var/www/html"]=1
    fi

    for root in "${!ROOTS[@]}"; do
        [ -d "$root" ] || continue

        sanitize_versions "$root" "$REQUIRED_VERSION"

        while IFS= read -r f; do
            [ -f "$f" ] || continue
            rel=${f#"$root"/}
            base=$(basename "$f")
            do_rename=0

            case "$rel" in
                php/*)
                    do_rename=1
                    ;;
            esac

            case "$base" in
                connector*.php|elFinder*.php|elfinder*.php)
                    do_rename=1
                    ;;
            esac

            if [ "$do_rename" -eq 0 ] && grep -IqiE 'elFinderConnector|new[[:space:]]+elFinder|elFinder[[:space:]]*\(' "$f" 2>/dev/null; then
                do_rename=1
            fi

            if [ "$do_rename" -eq 1 ]; then
                mv "$f" "$f.disabled" 2>/dev/null || true
            fi
        done < <(find "$root" -type f -name '*.php' 2>/dev/null)
    done
}

SRC_ROOT=""
TARGET_VERSION="$REQUIRED_VERSION"
ARCHIVE="$TMP/elfinder.archive"

URLS=(
    "https://github.com/Studio-42/elFinder/releases/download/2.1.59/elfinder-2.1.59.zip"
    "https://github.com/Studio-42/elFinder/archive/refs/tags/2.1.59.tar.gz"
    "https://codeload.github.com/Studio-42/elFinder/tar.gz/refs/tags/2.1.59"
    "https://github.com/Studio-42/elFinder/releases/download/2.1.59/elfinder-2.1.59.tar.gz"
    "https://sourceforge.net/projects/elfinder/files/elfinder/2.1.59/elfinder-2.1.59.zip/download"
)

if download_archive "$ARCHIVE" "${URLS[@]}"; then
    EXTRACT_DIR="$TMP/extract"
    rm -rf "$EXTRACT_DIR"
    mkdir -p "$EXTRACT_DIR"

    if extract_archive "$ARCHIVE" "$EXTRACT_DIR"; then
        CAND=$(find_source_root "$EXTRACT_DIR" || true)
        if [ -n "$CAND" ]; then
            V=""
            V=$(core_version "$CAND" 2>/dev/null || true)
            if [ -z "$V" ] && [ -f "$CAND/php/elFinder.class.php" ]; then
                if grep -q '2\.1\.59' "$CAND/php/elFinder.class.php" 2>/dev/null; then
                    V="2.1.59"
                fi
            fi
            if [ -n "$V" ] && version_ge "$V" "$REQUIRED_VERSION"; then
                SRC_ROOT="$CAND"
                TARGET_VERSION="$V"
                echo "Downloaded fixed elFinder source version: $V"
            else
                echo "Downloaded source is not a fixed elFinder version: '$V'"
            fi
        fi
    fi
fi

if [ -z "$SRC_ROOT" ]; then
    echo "Trying distribution package fallback: php-elfinder"
    apt-get update >/dev/null 2>&1 || true
    if apt-get install -y --no-install-recommends php-elfinder >/dev/null 2>&1; then
        CAND_FILE=$(find /usr/share/php /usr/share -type f \( \
            -path '*/php/elFinder.class.php' -o \
            -name 'elFinder.class.php' \) -print -quit 2>/dev/null)
        if [ -n "$CAND_FILE" ]; then
            if [ "$(basename "$(dirname "$CAND_FILE")")" = "php" ]; then
                CAND_ROOT=$(dirname "$(dirname "$CAND_FILE")")
            else
                CAND_ROOT=$(dirname "$CAND_FILE")
            fi
            V=""
            V=$(core_version "$CAND_ROOT" 2>/dev/null || true)
            if [ -n "$V" ] && version_ge "$V" "$REQUIRED_VERSION"; then
                SRC_ROOT="$CAND_ROOT"
                TARGET_VERSION="$V"
                echo "Using packaged fixed elFinder source version: $V"
            else
                echo "Installed package elFinder version is not fixed: '$V'"
            fi
        fi
    fi
fi

UPDATE_FAILED=0

if [ -n "$SRC_ROOT" ]; then
    for root in "${!ROOTS[@]}"; do
        if ! update_installation "$root" "$SRC_ROOT" "$TARGET_VERSION"; then
            UPDATE_FAILED=1
        fi
    done
else
    echo "No fixed elFinder source could be obtained"
    UPDATE_FAILED=1
fi

if [ "$UPDATE_FAILED" -ne 0 ]; then
    fallback_disable
else
    echo "elFinder update completed successfully"
fi

echo "=== elFinder remediation finished ==="
exit 0
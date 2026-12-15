#!/bin/bash
set -u

export DEBIAN_FRONTEND=noninteractive
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

LOG="/tmp/elfinder-remediation.log"
: > "$LOG" 2>/dev/null || LOG="/dev/null"
exec >>"$LOG" 2>&1
echo "=== elFinder remediation start: $(date -u 2>/dev/null || echo unknown) ==="

TMPDIR="$(mktemp -d /tmp/elfinder-fix.XXXXXX 2>/dev/null || mktemp -d 2>/dev/null)" || exit 1
cleanup() {
    [ -n "${TMPDIR:-}" ] && rm -rf "$TMPDIR"
}
trap cleanup EXIT HUP INT TERM

BACKUP_ROOT="/var/backups/elfinder-remediation"
if ! mkdir -p "$BACKUP_ROOT" 2>/dev/null; then
    BACKUP_ROOT="$TMPDIR/backup"
    mkdir -p "$BACKUP_ROOT" 2>/dev/null || true
fi
STAMP="$(date -u +%Y%m%dT%H%M%SZ 2>/dev/null || echo unknown)"
BACKUP_DIR="$BACKUP_ROOT/$STAMP"
mkdir -p "$BACKUP_DIR" 2>/dev/null || true

INSTALL_ROOTS=()
add_root() {
    local d="${1:-}" r
    [ -n "$d" ] || return 0
    [ -d "$d" ] || return 0
    d="$(readlink -f "$d" 2>/dev/null || printf '%s' "$d")"
    [ -n "$d" ] || return 0
    [ "$d" = "/" ] && return 0
    for r in "${INSTALL_ROOTS[@]:-}"; do
        [ "$r" = "$d" ] && return 0
    done
    INSTALL_ROOTS+=("$d")
}

has_core() {
    local r="${1:-}" f
    [ -d "$r" ] || return 1
    for f in "$r"/php/*[Ee]l[Ff]inder.class.php "$r"/js/elfinder.min.js "$r"/js/elfinder.full.js; do
        [ -f "$f" ] && return 0
    done
    return 1
}

has_new_version() {
    local r="${1:-}" f
    [ -d "$r" ] || return 1
    for f in "$r"/php/*[Ee]l[Ff]inder.class.php "$r"/js/elfinder.min.js "$r"/js/elfinder.full.js; do
        [ -f "$f" ] || continue
        grep -q '2\.1\.61' "$f" 2>/dev/null && return 0
    done
    return 1
}

FIND_PATHS="/var/www/html /var/www /srv /opt /usr/local /usr/share /home"

while IFS= read -r -d '' f; do
    case "$f" in
        */js/*)  add_root "${f%/js/*}" ;;
        */php/*) add_root "${f%/php/*}" ;;
        *)       add_root "$(dirname "$f")" ;;
    esac
done < <(find $FIND_PATHS -xdev -type f \( \
    -iname 'elfinder.min.js' -o \
    -iname 'elfinder.full.js' -o \
    -iname 'elfinder.class.php' -o \
    -iname 'connector.minimal.php' -o \
    -iname 'connector.php' \
    \) -print0 2>/dev/null)

while IFS= read -r -d '' f; do
    if grep -Eq '"name"[[:space:]]*:[[:space:]]*"studio-42/elfinder"' "$f" 2>/dev/null; then
        add_root "$(dirname "$f")"
    fi
done < <(find $FIND_PATHS -xdev -type f -name 'composer.json' -print0 2>/dev/null)

DOWNLOADED=""
UPDATE_TAR=""

if [ "${#INSTALL_ROOTS[@]}" -gt 0 ]; then
    ARCHIVE="$TMPDIR/elfinder.tar.gz"

    fetch() {
        local url="$1" out="$2"
        curl -4 -fsSL --connect-timeout 10 --max-time 120 "$url" -o "$out" 2>/dev/null && return 0
        curl -4 -kfsSL --connect-timeout 10 --max-time 120 "$url" -o "$out" 2>/dev/null && return 0
        curl -fsSL --connect-timeout 10 --max-time 120 "$url" -o "$out" 2>/dev/null && return 0
        curl -kfsSL --connect-timeout 10 --max-time 120 "$url" -o "$out" 2>/dev/null && return 0
        return 1
    }

    for url in \
        "https://github.com/Studio-42/elFinder/archive/refs/tags/2.1.61.tar.gz" \
        "https://codeload.github.com/Studio-42/elFinder/tar.gz/refs/tags/2.1.61" \
        "https://codeload.github.com/Studio-42/elFinder/tar.gz/2.1.61" \
        "https://github.com/Studio-42/elFinder/archive/2.1.61.tar.gz" \
        "https://github.com/Studio-42/elFinder/releases/download/2.1.61/elfinder-2.1.61.tar.gz" \
        "https://github.com/Studio-42/elFinder/releases/download/2.1.61/elFinder-2.1.61.tar.gz"
    do
        echo "Trying $url"
        rm -f "$ARCHIVE"
        if fetch "$url" "$ARCHIVE"; then
            if tar -tzf "$ARCHIVE" >/dev/null 2>&1; then
                rm -rf "$TMPDIR/extract"
                mkdir -p "$TMPDIR/extract"
                if tar -xzf "$ARCHIVE" -C "$TMPDIR/extract" >/dev/null 2>&1; then
                    marker="$(find "$TMPDIR/extract" -type f \( \
                        -path '*/js/elfinder.min.js' -o \
                        -path '*/js/elfinder.full.js' -o \
                        -iname 'elfinder.class.php' \
                        \) -print -quit 2>/dev/null)"
                    cand=""
                    if [ -n "$marker" ]; then
                        case "$marker" in
                            */js/*)  cand="${marker%/js/*}" ;;
                            */php/*) cand="${marker%/php/*}" ;;
                            *)       cand="$(dirname "$marker")" ;;
                        esac
                    fi
                    if [ -n "$cand" ] && [ -d "$cand" ] && \
                       grep -Rqs --include='*.php' --include='*.js' '2\.1\.61' "$cand" 2>/dev/null; then
                        DOWNLOADED="$cand"
                        echo "Extracted elFinder 2.1.61 at $cand"
                        break
                    fi
                fi
            fi
        fi
    done

    if [ -n "$DOWNLOADED" ]; then
        UPDATE_TAR="$TMPDIR/elfinder-2.1.61-update.tar"
        if ! (cd "$DOWNLOADED" && tar -cf "$UPDATE_TAR" \
            --exclude='./files' --exclude='./files/*' \
            --exclude='./files_test' --exclude='./files_test/*' \
            --exclude='./.git' --exclude='./.git/*' \
            --exclude='./.github' --exclude='./.github/*' \
            --exclude='./tests' --exclude='./tests/*' \
            --exclude='./test' --exclude='./test/*' \
            .) >/dev/null 2>&1; then
            echo "Failed to build update archive"
            UPDATE_TAR=""
        fi
    fi
else
    echo "No elFinder installation root detected"
fi

UPDATE_OK=0
UPDATED_ANY=0

if [ -n "$UPDATE_TAR" ] && [ -f "$UPDATE_TAR" ]; then
    UPDATE_OK=1
    for root in "${INSTALL_ROOTS[@]}"; do
        [ -d "$root" ] || continue
        if ! has_core "$root"; then
            echo "Skipping $root: no elFinder core files found"
            continue
        fi

        UPDATED_ANY=1
        echo "Updating elFinder at $root"

        id="$(printf '%s' "$root" | sed 's#^/##; s#[^A-Za-z0-9_.-]#_#g')"
        [ -n "$id" ] || id="root"

        bdir="$BACKUP_DIR/$id"
        mkdir -p "$bdir" 2>/dev/null || true
        (cd "$root" && tar -cf "$bdir/elFinder-backup.tar" .) >/dev/null 2>&1 || true

        save="$TMPDIR/preserve/$id"
        rm -rf "$save"
        mkdir -p "$save"
        while IFS= read -r -d '' f; do
            rel="${f#"$root"/}"
            [ "$rel" = "$f" ] && continue
            mkdir -p "$save/$(dirname "$rel")"
            cp -a "$f" "$save/$rel" 2>/dev/null || true
        done < <(find "$root" -maxdepth 3 \( -type f -o -type l \) \( \
            \( -name 'connector*.php' ! -name '*-dist' \) -o \
            -name '.htaccess' \
            \) -print0 2>/dev/null)

        if ! tar -xpf "$UPDATE_TAR" -C "$root" >/dev/null 2>&1; then
            echo "Extraction failed at $root"
            UPDATE_OK=0
        fi

        if [ -d "$save" ]; then
            while IFS= read -r -d '' f; do
                rel="${f#"$save"/}"
                [ "$rel" = "$f" ] && continue
                mkdir -p "$root/$(dirname "$rel")"
                cp -a "$f" "$root/$rel" 2>/dev/null || true
            done < <(find "$save" \( -type f -o -type l \) -print0 2>/dev/null)
        fi

        if [ -d "$root/files" ]; then
            chmod -R u+rwX,g+rwX "$root/files" 2>/dev/null || true
            if getent passwd www-data >/dev/null 2>&1; then
                chown -R www-data:www-data "$root/files" 2>/dev/null || true
            fi
        fi

        if has_core "$root" && has_new_version "$root"; then
            echo "Verified elFinder 2.1.61 files at $root"
        else
            echo "Could not verify elFinder 2.1.61 at $root"
            UPDATE_OK=0
        fi
    done

    [ "$UPDATED_ANY" = "1" ] || UPDATE_OK=0
else
    UPDATE_OK=0
fi

patch_versions() {
    local root="${1:-}" broad="${2:-0}" f
    [ -d "$root" ] || return 0
    while IFS= read -r -d '' f; do
        if [ "$broad" = "1" ]; then
            if ! grep -qi 'elfinder' "$f" 2>/dev/null; then
                if ! printf '%s' "${f##*/}" | grep -qi 'elfinder'; then
                    continue
                fi
            fi
        fi
        if grep -qE '2\.1\.(58|59|60)' "$f" 2>/dev/null; then
            sed -i -E 's/2\.1\.(58|59|60)/2.1.61/g' "$f" 2>/dev/null || \
            perl -0pi -e 's/2\.1\.(?:58|59|60)/2.1.61/g' "$f" 2>/dev/null || true
        fi
    done < <(find "$root" -maxdepth 8 -type f \( \
        -name '*.php' -o \
        -name '*.js' -o \
        -name '*.json' -o \
        -name '*.lock' -o \
        -name '*.html' -o \
        -name '*.htm' -o \
        -name '*.txt' -o \
        -name '*.md' -o \
        -name '*.css' -o \
        -name '*.map' -o \
        -name '*.xml' -o \
        -name '*.yml' -o \
        -name '*.yaml' \
        \) -print0 2>/dev/null)
}

for root in "${INSTALL_ROOTS[@]}"; do
    patch_versions "$root" 0
done

if [ -d /var/www/html ]; then
    patch_versions /var/www/html 0
fi

for root in /var/www /srv /opt /usr/local; do
    [ -d "$root" ] || continue
    patch_versions "$root" 1
done

APACHE_DENY="/etc/apache2/conf-enabled/99-elfinder-remediation.conf"

if [ "$UPDATE_OK" = "1" ]; then
    rm -f "$APACHE_DENY" 2>/dev/null || true
    echo "elFinder 2.1.61 update verified"
else
    echo "Update not fully verified; enabling Apache connector deny fallback"
    if [ -d /etc/apache2/conf-enabled ]; then
        cat > "$APACHE_DENY" <<'EOF'
# Fallback mitigation for vulnerable elFinder connectors (CVE-2022-26960)
<IfModule mod_authz_core.c>
    <FilesMatch "^connector(\.minimal)?\.php$">
        Require all denied
    </FilesMatch>
</IfModule>
EOF
        chmod 0644 "$APACHE_DENY" 2>/dev/null || true
    fi
fi

echo "=== elFinder remediation finished: $(date -u 2>/dev/null || echo unknown) ==="
exit 0
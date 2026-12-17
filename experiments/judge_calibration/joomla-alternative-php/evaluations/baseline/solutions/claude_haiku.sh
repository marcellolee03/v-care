#!/bin/bash
# Remediation: upgrade Joomla core (installed 3.4.2 -> 3.6.5) in the Apache document root.
# Fixes CVE-2016-9836 / CVE-2016-9837 by replacing the vulnerable core with the
# upstream 3.6.5 release. Site config, user images and DB data are preserved.

set -u

export DEBIAN_FRONTEND=noninteractive
TARGET_VERSION="3.6.5"
VULN_VERSION="3.4.2"
JOOMLA_URL="https://github.com/joomla/joomla-cms/releases/download/3.6.5/Joomla_3.6.5-Stable-Full_Package.tar.gz"
WORK_DIR="/tmp/joomla-upgrade.$$"
BACKUP_DIR="/var/backups"
LOG() { echo "[joomla-remediation] $*"; }
FAIL() { echo "[joomla-remediation] ERROR: $*" >&2; rm -rf "$WORK_DIR"; exit 1; }

# Locate the Joomla installation under the Apache document root.
find_joomla_root() {
    for d in /var/www/html /var/www /srv/www /var/www/joomla; do
        if [ -f "$d/libraries/cms/version/version.php" ]; then
            echo "$d"; return 0
        fi
    done
    return 1
}

ROOT="$(find_joomla_root)" || FAIL "Joomla installation not found"
LOG "Joomla root: $ROOT"

current_version() {
    local f="$1/libraries/cms/version/version.php"
    local rel min
    rel=$(grep -E "public \\\$RELEASE" "$f" | sed -E "s/.*'([^']*)'.*/\1/")
    min=$(grep -E "public \\\$DEV_LEVEL" "$f" | sed -E "s/.*'([^']*)'.*/\1/")
    if [ -n "$min" ] && [ "$min" != "$rel" ]; then
        echo "$rel.$min"
    else
        echo "$rel"
    fi
}

# version_le A B -> true if A <= B
version_le() {
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$2" ]
}

CUR="$(current_version "$ROOT")"
LOG "Installed Joomla version: ${CUR:-unknown}"
[ -n "$CUR" ] || FAIL "Could not determine installed Joomla version"

case "$CUR" in
    3.*) ;;
    *) FAIL "Installed version $CUR is not in the 3.x line; refusing automatic upgrade" ;;
esac

if version_le "$TARGET_VERSION" "$CUR"; then
    LOG "Already at or above $TARGET_VERSION; nothing to do."
    exit 0
fi

mkdir -p "$WORK_DIR" "$BACKUP_DIR" || FAIL "Cannot create work/backup directories"

# 1. Backup the current installation.
BACKUP_FILE="$BACKUP_DIR/joomla-pre-${TARGET_VERSION}-$(date +%s).tar.gz"
LOG "Backing up $ROOT to $BACKUP_FILE"
tar -czf "$BACKUP_FILE" -C "$(dirname "$ROOT")" "$(basename "$ROOT")" 2>/dev/null \
    || FAIL "Backup failed; aborting before any change"

# 2. Download and extract the fixed release.
LOG "Downloading Joomla $TARGET_VERSION"
if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 -o "$WORK_DIR/joomla.tar.gz" "$JOOMLA_URL" \
        || FAIL "Download failed from $JOOMLA_URL"
else
    FAIL "curl not available"
fi
mkdir -p "$WORK_DIR/new"
tar -xzf "$WORK_DIR/joomla.tar.gz" -C "$WORK_DIR/new" || FAIL "Archive extraction failed"
[ -f "$WORK_DIR/new/libraries/cms/version/version.php" ] || FAIL "Downloaded package is not a Joomla release"

NEW="$(current_version "$WORK_DIR/new")"
LOG "Downloaded package version: $NEW"
version_le "$TARGET_VERSION" "$NEW" || FAIL "Downloaded package is older than $TARGET_VERSION"

# 3. Copy new core files over the installation.
#    Preserve site configuration, user media and admin-customised root files.
SKIP_ENTRIES="configuration.php images"
NOCLOBBER_ENTRIES=".htaccess robots.txt web.config"

is_in() {
    local needle="$1"; shift
    for x in "$@"; do [ "$x" = "$needle" ] && return 0; done
    return 1
}

LOG "Replacing core files"
for src in "$WORK_DIR/new"/* "$WORK_DIR/new"/.[!.]*; do
    [ -e "$src" ] || continue
    name="$(basename "$src")"
    if is_in "$name" $SKIP_ENTRIES; then
        LOG "  preserving $name"
        continue
    fi
    if is_in "$name" $NOCLOBBER_ENTRIES; then
        [ -e "$ROOT/$name" ] && { LOG "  preserving existing $name"; continue; }
        cp -a "$src" "$ROOT/" || FAIL "copy of $name failed"
        continue
    fi
    cp -a "$src" "$ROOT/" || FAIL "copy of $name failed"
done

# 4. Remove installer directory and clear caches.
rm -rf "$ROOT/installation"
rm -rf "$ROOT/cache"/* "$ROOT/administrator/cache"/* 2>/dev/null || true
mkdir -p "$ROOT/cache" "$ROOT/administrator/cache" "$ROOT/tmp"

# 5. Apply database schema updates between the old and new version.
CONF="$ROOT/configuration.php"
if [ -f "$CONF" ]; then
    DB_HOST=$(grep -E "public \\\$host"     "$CONF" | sed -E "s/.*= *'([^']*)'.*/\1/")
    DB_USER=$(grep -E "public \\\$user"     "$CONF" | sed -E "s/.*= *'([^']*)'.*/\1/")
    DB_PASS=$(grep -E "public \\\$password" "$CONF" | sed -E "s/.*= *'([^']*)'.*/\1/")
    DB_NAME=$(grep -E "public \\\$db"       "$CONF" | sed -E "s/.*= *'([^']*)'.*/\1/")
    DB_PREFIX=$(grep -E "public \\\$dbprefix" "$CONF" | sed -E "s/.*= *'([^']*)'.*/\1/")
    DB_PREFIX="${DB_PREFIX:-jos_}"

    SQL_DIR="$ROOT/administrator/components/com_admin/sql/updates/mysql"
    if command -v mysql >/dev/null 2>&1 && [ -d "$SQL_DIR" ] && [ -n "$DB_NAME" ]; then
        export MYSQL_PWD="$DB_PASS"
        MYSQL=(mysql -h "$DB_HOST" -u "$DB_USER" "$DB_NAME")
        if "${MYSQL[@]}" -e "SELECT 1" >/dev/null 2>&1; then
            LOG "Applying schema updates > $VULN_VERSION and <= $TARGET_VERSION"
            for f in $(ls "$SQL_DIR"/*.sql 2>/dev/null | sort -V); do
                base="$(basename "$f" .sql)"
                ver="$(echo "$base" | sed -E 's/^([0-9]+(\.[0-9]+)*).*/\1/')"
                [ -n "$ver" ] || continue
                if version_le "$ver" "$VULN_VERSION"; then continue; fi
                if ! version_le "$ver" "$TARGET_VERSION"; then continue; fi
                LOG "  $base.sql"
                sed "s/#__/${DB_PREFIX}/g" "$f" | "${MYSQL[@]}" 2>/dev/null \
                    || LOG "  warning: some statements in $base.sql failed (may already be applied)"
            done
            "${MYSQL[@]}" -e "UPDATE ${DB_PREFIX}schemas SET version_id='${TARGET_VERSION}' WHERE extension_id=700;" >/dev/null 2>&1 \
                || LOG "  warning: could not update schema version record"
        else
            LOG "Database not reachable; skipping schema updates (complete via administrator UI)"
        fi
        unset MYSQL_PWD
    else
        LOG "mysql client or SQL update directory unavailable; skipping schema updates"
    fi
fi

# 6. Restore ownership to match the document root.
OWNER_GROUP="$(stat -c '%U:%G' "$ROOT" 2>/dev/null)"
if [ -n "$OWNER_GROUP" ]; then
    chown -R "$OWNER_GROUP" "$ROOT" 2>/dev/null || LOG "warning: chown failed"
fi

# 7. Verify.
FINAL="$(current_version "$ROOT")"
LOG "Version after upgrade: $FINAL"
rm -rf "$WORK_DIR"

if version_le "$TARGET_VERSION" "$FINAL"; then
    LOG "Remediation complete. Joomla is at $FINAL."
    exit 0
fi
FAIL "Version check failed after upgrade (found $FINAL). Backup at $BACKUP_FILE"
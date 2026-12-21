#!/bin/bash
# Remediation for Apache Struts S2-062 (CVE-2021-31805) in a Tomcat/Struts container.
# Strategy: patch_update. Upgrade struts2-core and xwork-core to 2.5.30 within the 2.x line,
# replacing jars found in the container with verified upstream artifacts from Maven Central.

set -u

FIXED_VERSION="2.5.30"
MAVEN_BASE="https://repo1.maven.org/maven2"
STRUTS_URL="${MAVEN_BASE}/org/apache/struts/struts2-core/${FIXED_VERSION}/struts2-core-${FIXED_VERSION}.jar"
XWORK_URL="${MAVEN_BASE}/org/apache/struts/xwork/xwork-core/${FIXED_VERSION}/xwork-core-${FIXED_VERSION}.jar"
SEARCH_DIRS="/opt /srv /usr/local /usr/share /var /home /root /tmp /etc"
BACKUP_DIR="/var/backups/struts-s2-062"
TMP_DIR="$(mktemp -d /tmp/struts-fix.XXXXXX)"

log() { echo "[struts-s2-062] $*"; }

cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

# Returns 0 if version $1 is strictly lower than version $2.
version_lt() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]
}

# Download a URL and verify it against the published SHA-1 from Maven Central.
fetch_verified() {
    local url="$1" dest="$2" expected actual
    if ! curl -fsSL --max-time 300 -o "$dest" "$url"; then
        log "ERROR: download failed: $url"
        return 1
    fi
    expected="$(curl -fsSL --max-time 60 "${url}.sha1" 2>/dev/null | awk '{print $1}')"
    actual="$(sha1sum "$dest" | awk '{print $1}')"
    if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
        log "ERROR: checksum mismatch for $url (expected='$expected' actual='$actual')"
        return 1
    fi
    return 0
}

# Replace one vulnerable jar with the fixed artifact.
# $1 = path of existing jar, $2 = artifact prefix (struts2-core|xwork-core),
# $3 = URL of fixed jar
replace_jar() {
    local old="$1" prefix="$2" url="$3"
    local dir base rel backup_path new_name new_path fetched

    dir="$(dirname "$old")"
    base="$(basename "$old")"
    rel="${old#/}"
    backup_path="${BACKUP_DIR}/${rel}"
    new_name="${prefix}-${FIXED_VERSION}.jar"
    new_path="${dir}/${new_name}"
    fetched="${TMP_DIR}/${new_name}"

    if ! fetch_verified "$url" "$fetched"; then
        return 1
    fi

    mkdir -p "$(dirname "$backup_path")"
    cp -p "$old" "$backup_path" || { log "ERROR: backup failed for $old"; return 1; }

    # Keep original ownership and mode on the replacement.
    cp "$fetched" "${new_path}.new" || { log "ERROR: copy failed for $new_path"; return 1; }
    chown --reference="$old" "${new_path}.new" 2>/dev/null
    chmod --reference="$old" "${new_path}.new" 2>/dev/null

    mv -f "${new_path}.new" "$new_path" || { log "ERROR: install failed for $new_path"; return 1; }

    # Remove the old versioned jar so the classpath does not load two versions.
    if [ "$base" != "$new_name" ]; then
        rm -f "$old"
    fi

    log "Replaced $old with $new_path (backup: $backup_path)"
    return 0
}

FOUND=0
FIXED=0
FAILED=0
SKIPPED=0

# Process struts2-core and xwork-core jars found in the container.
while IFS= read -r jar; do
    [ -n "$jar" ] || continue
    FOUND=$((FOUND + 1))
    base="$(basename "$jar")"

    case "$base" in
        struts2-core-*.jar)
            ver="${base#struts2-core-}"; ver="${ver%.jar}"
            if version_lt "$ver" "$FIXED_VERSION"; then
                if replace_jar "$jar" "struts2-core" "$STRUTS_URL"; then
                    FIXED=$((FIXED + 1))
                else
                    FAILED=$((FAILED + 1))
                fi
            else
                log "Already at or above $FIXED_VERSION, skipping: $jar"
                SKIPPED=$((SKIPPED + 1))
            fi
            ;;
        xwork-core-*.jar)
            ver="${base#xwork-core-}"; ver="${ver%.jar}"
            if version_lt "$ver" "$FIXED_VERSION"; then
                if replace_jar "$jar" "xwork-core" "$XWORK_URL"; then
                    FIXED=$((FIXED + 1))
                else
                    FAILED=$((FAILED + 1))
                fi
            else
                log "Already at or above $FIXED_VERSION, skipping: $jar"
                SKIPPED=$((SKIPPED + 1))
            fi
            ;;
    esac
done < <(find $SEARCH_DIRS -type f \( -name 'struts2-core-*.jar' -o -name 'xwork-core-*.jar' \) 2>/dev/null | sort -u)

log "Found=$FOUND fixed=$FIXED skipped=$SKIPPED failed=$FAILED"

if [ "$FOUND" -eq 0 ]; then
    log "ERROR: no struts2-core or xwork-core jars found in the container"
    exit 1
fi

if [ "$FAILED" -gt 0 ]; then
    log "ERROR: one or more jars could not be upgraded"
    exit 1
fi

if [ "$FIXED" -eq 0 ]; then
    log "No vulnerable Struts jars required changes"
fi

exit 0
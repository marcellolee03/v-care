#!/bin/bash
# Remediation for Apache Struts S2-045 (CVE-2017-5638) on Tomcat at /usr/local/tomcat.
# Strategy: patch_update. Replace vulnerable struts2-core jars with the fixed patch
# release of the same line (2.3.x -> 2.3.32, 2.5.x -> 2.5.10.1). Vulnerable WAR
# archives that cannot be patched in place are moved out of the deployment path so
# Tomcat does not redeploy them after restart. Originals are backed up under /root.

set -u
export DEBIAN_FRONTEND=noninteractive

BACKUP_DIR="/root/s2-045-backup-$(date +%Y%m%d%H%M%S)"
MAVEN_BASE="https://repo1.maven.org/maven2/org/apache/struts/struts2-core"
FOUND=0
FAILED=0

log() { echo "[s2-045] $*"; }

# Map a vulnerable Struts version to its fixed release. Return 1 if not affected.
# Affected: 2.3.5 - 2.3.31 and 2.5 - 2.5.10.
target_for() {
    case "$1" in
        2.3.[0-9]|2.3.[12][0-9]|2.3.3[01]) echo "2.3.32" ;;
        2.5|2.5.[0-9]|2.5.10)              echo "2.5.10.1" ;;
        *) return 1 ;;
    esac
}

is_zip() {
    [ -s "$1" ] && [ "$(head -c 2 "$1" 2>/dev/null)" = "PK" ]
}

# fetch_jar <version> <dest>: download struts2-core from Maven Central and verify it.
fetch_jar() {
    local ver="$1" dest="$2" url tmp
    url="$MAVEN_BASE/$ver/struts2-core-$ver.jar"
    tmp="$dest.part"
    rm -f "$tmp"
    if wget -q -T 60 -O "$tmp" "$url" 2>/dev/null || curl -fsSL --max-time 120 -o "$tmp" "$url" 2>/dev/null; then
        if is_zip "$tmp" && grep -aq 'org/apache/struts2/' "$tmp"; then
            mv -f "$tmp" "$dest"
            return 0
        fi
    fi
    rm -f "$tmp"
    return 1
}

mkdir -p "$BACKUP_DIR"

# ---------------------------------------------------------------------------
# 1) Exploded or loose struts2-core jars anywhere on the filesystem
# ---------------------------------------------------------------------------
while IFS= read -r jar; do
    base=$(basename "$jar")
    ver=${base#struts2-core-}
    ver=${ver%.jar}

    if ! target=$(target_for "$ver"); then
        log "not affected: $jar (version $ver)"
        continue
    fi

    FOUND=$((FOUND + 1))
    log "vulnerable: $jar (version $ver) -> $target"

    cp -p "$jar" "$BACKUP_DIR/$(echo "$jar" | tr '/' '_')"

    newjar="$(dirname "$jar")/struts2-core-$target.jar"
    if fetch_jar "$target" "$newjar.new"; then
        mv -f "$newjar.new" "$newjar"
        if [ "$jar" != "$newjar" ]; then
            rm -f "$jar"
        fi
        log "fixed: $newjar"
    else
        rm -f "$newjar.new"
        log "FAILED to fetch struts2-core $target for $jar"
        FAILED=$((FAILED + 1))
    fi
done < <(find / -xdev \( -path /proc -o -path /sys -o -path /dev \) -prune -o \
              -type f -name 'struts2-core-*.jar' -print 2>/dev/null)

# ---------------------------------------------------------------------------
# 2) WAR archives bundling a vulnerable struts2-core. Zip central-directory
#    names are stored uncompressed, so grep can read them without unzip.
#    A WAR cannot be patched in place with the available tools, so it is
#    removed from the deployment path (with its exploded directory) and backed up.
# ---------------------------------------------------------------------------
while IFS= read -r war; do
    names=$(grep -a -o 'WEB-INF/lib/struts2-core-[0-9][0-9.]*\.jar' "$war" 2>/dev/null | sort -u)
    [ -z "$names" ] && continue

    vuln=0
    for n in $names; do
        v=${n##*/struts2-core-}
        v=${v%.jar}
        if target_for "$v" >/dev/null; then
            vuln=1
        fi
    done
    [ "$vuln" -eq 0 ] && continue

    FOUND=$((FOUND + 1))
    log "vulnerable archive: $war"
    cp -p "$war" "$BACKUP_DIR/$(echo "$war" | tr '/' '_')"
    exploded="${war%.war}"
    if mv -f "$war" "$BACKUP_DIR/" 2>/dev/null; then
        log "removed from deployment: $war"
    else
        log "FAILED to move $war"
        FAILED=$((FAILED + 1))
    fi
    if [ -d "$exploded" ]; then
        mv -f "$exploded" "$BACKUP_DIR/" 2>/dev/null && log "removed exploded dir: $exploded" \
            || { log "FAILED to move $exploded"; FAILED=$((FAILED + 1)); }
    fi
done < <(find / -xdev \( -path /proc -o -path /sys -o -path /dev \) -prune -o \
              -type f -name '*.war' -print 2>/dev/null)

# ---------------------------------------------------------------------------
# Result
# ---------------------------------------------------------------------------
if [ "$FOUND" -eq 0 ]; then
    log "no vulnerable Struts2 core found on the filesystem; manual review required"
    exit 1
fi

if [ "$FAILED" -gt 0 ]; then
    log "completed with $FAILED failure(s); backups in $BACKUP_DIR"
    exit 1
fi

log "remediation complete; backups in $BACKUP_DIR"
exit 0
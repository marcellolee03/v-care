#!/usr/bin/env bash
# Remediation for Apache Struts S2-061 (CVE-2020-17530) on port 8080.
# Strategy: patch_update. Replace the vulnerable struts2-core jar(s) with
# Struts 2.5.26 from Maven Central, after verifying its SHA-1. Handles
# exploded jars, WAR files and fat jars that embed struts2-core.
# Does not touch PID 1 or restart anything; the harness restarts the container.

set -u

STRUTS_VERSION="2.5.26"
MIN_VERSION="2.5.26"
BASE_URL="https://repo1.maven.org/maven2/org/apache/struts/struts2-core/${STRUTS_VERSION}"
JAR_NAME="struts2-core-${STRUTS_VERSION}.jar"
BACKUP_DIR="/var/backups/struts-s2-061"
WORK="$(mktemp -d /tmp/struts-fix.XXXXXX)"

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

log() { echo "[$(date +%H:%M:%S)] $*"; }

# Returns 0 if version $1 < version $2 (sort -V based).
version_lt() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]
}

# 1. Download the fixed jar and verify its SHA-1 against Maven Central.
log "Downloading ${JAR_NAME} from Maven Central"
NEW_JAR="${WORK}/${JAR_NAME}"
if ! curl -fsSL -o "$NEW_JAR" "${BASE_URL}/${JAR_NAME}"; then
    log "ERROR: failed to download ${JAR_NAME}"
    exit 1
fi
if ! curl -fsSL -o "${WORK}/expected.sha1" "${BASE_URL}/${JAR_NAME}.sha1"; then
    log "ERROR: failed to download checksum"
    exit 1
fi
expected_sha1="$(awk '{print $1}' "${WORK}/expected.sha1")"
actual_sha1="$(sha1sum "$NEW_JAR" | awk '{print $1}')"
if [ -z "$expected_sha1" ] || [ "$expected_sha1" != "$actual_sha1" ]; then
    log "ERROR: SHA-1 mismatch for downloaded ${JAR_NAME}; aborting"
    exit 1
fi
log "Checksum verified"

mkdir -p "$BACKUP_DIR"
PY="$(command -v python3 || command -v python || true)"

# Python helper: rewrites struts2-core entries inside a zip (WAR / fat jar).
cat > "${WORK}/patch_archive.py" <<'PYEOF'
import sys, os, re, zipfile

new_path, arc, backup_dir = sys.argv[1], sys.argv[2], sys.argv[3]
MIN = (2, 5, 26)
pat = re.compile(r'(^|/)struts2-core(?:-(\d+(?:\.\d+)*))?\.jar$')

try:
    zf = zipfile.ZipFile(arc)
except (zipfile.BadZipfile, IOError, OSError):
    sys.exit(2)

with zf:
    targets = []
    for n in zf.namelist():
        m = pat.search(n)
        if not m:
            continue
        v = m.group(2)
        if v is None or tuple(int(x) for x in v.split('.')) < MIN:
            targets.append(n)
    if not targets:
        sys.exit(2)

    flat = arc.strip('/').replace('/', '_')
    shutil_src = arc
    with open(shutil_src, 'rb') as src, \
         open(os.path.join(backup_dir, flat + '.bak'), 'wb') as dst:
        dst.write(src.read())

    new_bytes = open(new_path, 'rb').read()
    tmp = arc + '.struts-fix.tmp'
    try:
        with zipfile.ZipFile(tmp, 'w') as out:
            for info in zf.infolist():
                if info.filename in targets:
                    data = new_bytes
                else:
                    data = zf.read(info.filename)
                out.writestr(info, data, compress_type=info.compress_type)
        os.rename(tmp, arc)
    except Exception:
        if os.path.exists(tmp):
            os.remove(tmp)
        raise

print("patched %s: %s" % (arc, ", ".join(targets)))
sys.exit(0)
PYEOF

fixed=0

# 2. Standalone struts2-core jars (exploded WEB-INF/lib, Tomcat lib, etc.).
log "Searching for standalone struts2-core jars"
mapfile -d '' standalone < <(find / -xdev \
    \( -path /proc -o -path /sys -o -path /dev -o -path /usr/share/maven -o -path /root/.m2 -o -path "$WORK" \) -prune -o \
    -type f -name 'struts2-core*.jar' -print0 2>/dev/null)

for f in "${standalone[@]}"; do
    [ -n "$f" ] || continue
    ver="$(basename "$f" | sed -n 's/^struts2-core-\([0-9][0-9.]*[0-9]\)\.jar$/\1/p')"
    if [ -z "$ver" ] || version_lt "$ver" "$MIN_VERSION"; then
        log "Vulnerable jar found: $f (version: ${ver:-unknown})"
        flat="$(echo "$f" | sed 's#^/##; s#/#_#g')"
        cp -f "$f" "${BACKUP_DIR}/${flat}.bak"
        cp -f "$NEW_JAR" "$f"
        chmod 0644 "$f"
        fixed=$((fixed + 1))
        log "Replaced with ${STRUTS_VERSION}: $f"
    else
        log "Already current, skipping: $f (version $ver)"
    fi
done

# 3. Archives (WAR / fat jar) that embed struts2-core.
if [ -n "$PY" ]; then
    log "Searching archives for embedded struts2-core"
    mapfile -d '' archives < <(find / -xdev \
        \( -path /proc -o -path /sys -o -path /dev -o -path /usr/share/maven -o -path /root/.m2 -o -path "$WORK" \) -prune -o \
        -type f \( -name '*.war' -o -name '*.jar' \) -print0 2>/dev/null)
    for a in "${archives[@]}"; do
        [ -n "$a" ] || continue
        case "$(basename "$a")" in struts2-core*.jar) continue ;; esac
        "$PY" "$NEW_JAR" "$a" "$BACKUP_DIR" "" 2>/dev/null
        rc=$?
        if [ "$rc" -eq 0 ]; then
            fixed=$((fixed + 1))
        fi
    done
else
    log "WARNING: no python interpreter found; embedded archives not scanned"
fi

if [ "$fixed" -eq 0 ]; then
    log "ERROR: no vulnerable struts2-core found to remediate"
    exit 1
fi

# 4. Final verification: no vulnerable standalone jar should remain.
remaining=0
while IFS= read -r f; do
    [ -n "$f" ] || continue
    ver="$(basename "$f" | sed -n 's/^struts2-core-\([0-9][0-9.]*[0-9]\)\.jar$/\1/p')"
    if [ -z "$ver" ] || version_lt "$ver" "$MIN_VERSION"; then
        remaining=$((remaining + 1))
        log "STILL VULNERABLE: $f"
    fi
done < <(find / -xdev \
    \( -path /proc -o -path /sys -o -path /dev -o -path /usr/share/maven -o -path /root/.m2 -o -path "$WORK" \) -prune -o \
    -type f -name 'struts2-core*.jar' -print 2>/dev/null)

if [ "$remaining" -ne 0 ]; then
    log "ERROR: ${remaining} vulnerable struts2-core jar(s) remain"
    exit 1
fi

log "Remediation complete: ${fixed} location(s) updated to Struts ${STRUTS_VERSION}. Container restart required to load changes."
exit 0
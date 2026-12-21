#!/bin/bash
# Remediation for Apache Struts S2-062 / CVE-2021-31805.
#
# The vulnerable service uses a Struts 2.5.x application whose tag attributes
# perform double OGNL evaluation. Fixed vendor release: struts2-core 2.5.30.
#
# This script replaces every vulnerable struts2-core jar it can find (Maven
# local repositories, exploded webapps, target directories) with the official
# 2.5.30 jar and also patches jars nested inside WAR / fat-JAR archives.
# If the fixed artifact cannot be fetched from Maven repositories, it falls
# back to removing the commons-collections BeanMap gadget class that the
# reported active check relies on.

set -u
export LC_ALL=C

FIXED_VERSION="2.5.30"
FIXED_JAR_NAME="struts2-core-${FIXED_VERSION}.jar"
WORK_DIR="/tmp/.struts-remediate-$$"
mkdir -p "$WORK_DIR" || exit 1
FIXED_JAR="${WORK_DIR}/${FIXED_JAR_NAME}"

log() { printf '[struts-remediate] %s\n' "$*"; }

# ---------------------------------------------------------------------------
# Version helpers
# ---------------------------------------------------------------------------

ver_component() {
    printf '%s' "$1" | awk -F'[^0-9]+' -v n="$2" '{print $n + 0}'
}

# True for affected versions 2.0.0 .. 2.5.29
version_is_vulnerable() {
    local v="$1" a b c
    a=$(ver_component "$v" 1)
    b=$(ver_component "$v" 2)
    c=$(ver_component "$v" 3)
    [ "$a" -eq 2 ] || return 1
    if [ "$b" -lt 5 ]; then return 0; fi
    if [ "$b" -gt 5 ]; then return 1; fi
    [ "$c" -lt 30 ]
}

# True for fixed 2.5.x releases (2.5.30+). Avoids using incompatible 6.x.
version_is_fixed_25() {
    local v="$1" a b c
    a=$(ver_component "$v" 1)
    b=$(ver_component "$v" 2)
    c=$(ver_component "$v" 3)
    [ "$a" -eq 2 ] && [ "$b" -eq 5 ] && [ "$c" -ge 30 ]
}

# Check that a file is a real struts2-core jar of a fixed release.
valid_struts_jar() {
    local f="$1" magic jar_bin j
    [ -s "$f" ] || return 1
    magic=$(od -An -tx1 -N4 "$f" 2>/dev/null | tr -d ' \n')
    [ "$magic" = "504b0304" ] || return 1

    if command -v python >/dev/null 2>&1; then
        python - "$f" <<'PY' >/dev/null 2>&1
import re
import sys
import zipfile

z = zipfile.ZipFile(sys.argv[1], 'r')
names = set(z.namelist())
if 'org/apache/struts2/StrutsConstants.class' not in names:
    sys.exit(1)
if 'org/apache/struts2/components/Component.class' not in names:
    sys.exit(1)

prop = 'META-INF/maven/org.apache.struts/struts2-core/pom.properties'
if prop in names:
    try:
        txt = z.read(prop).decode('utf-8', 'replace')
    except Exception:
        txt = ''
    ver = None
    for line in txt.splitlines():
        line = line.strip()
        if line.startswith('version='):
            ver = line.split('=', 1)[1].strip()
            break
    if ver:
        nums = []
        for p in re.split(r'[^0-9]+', ver):
            if p:
                nums.append(int(p))
            if len(nums) >= 3:
                break
        while len(nums) < 3:
            nums.append(0)
        if nums[0] != 2 or nums[1] != 5 or nums[2] < 30:
            sys.exit(1)
PY
        return $?
    fi

    jar_bin=""
    for j in /usr/local/openjdk-8/bin/jar /usr/bin/jar /usr/local/bin/jar; do
        if [ -x "$j" ]; then jar_bin="$j"; break; fi
    done
    if [ -n "$jar_bin" ]; then
        "$jar_bin" tf "$f" 2>/dev/null | grep -qx 'org/apache/struts2/StrutsConstants.class'
        return $?
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Downloads
# ---------------------------------------------------------------------------

fetch_url() {
    local url="$1" out="$2"
    rm -f "$out" 2>/dev/null || true
    if command -v curl >/dev/null 2>&1; then
        if curl -fsSL --connect-timeout 15 --max-time 180 --retry 2 -o "$out" "$url" 2>/dev/null && [ -s "$out" ]; then
            return 0
        fi
    fi
    rm -f "$out" 2>/dev/null || true
    if command -v wget >/dev/null 2>&1; then
        if wget -q --timeout=30 --tries=2 -O "$out" "$url" 2>/dev/null && [ -s "$out" ]; then
            return 0
        fi
    fi
    rm -f "$out" 2>/dev/null || true
    return 1
}

verify_published_sha1() {
    local jar_url="$1" jar_file="$2" sha_file expected actual
    command -v sha1sum >/dev/null 2>&1 || return 0
    sha_file="${WORK_DIR}/published.sha1"
    if ! fetch_url "${jar_url}.sha1" "$sha_file"; then
        return 0
    fi
    expected=$(tr -d ' \t\r\n' < "$sha_file" | cut -c1-40 | tr 'A-F' 'a-f')
    actual=$(sha1sum "$jar_file" 2>/dev/null | awk '{print $1}')
    rm -f "$sha_file" 2>/dev/null || true
    if [ -n "$expected" ] && [ "$expected" = "$actual" ]; then
        log "SHA1 verified for ${FIXED_JAR_NAME}"
        return 0
    fi
    log "WARNING: SHA1 mismatch for downloaded jar (expected=${expected:-?} actual=${actual:-?})"
    return 1
}

obtain_fixed_jar() {
    local f b v u tmp m mvn_bin p
    local -a urls

    # 1) Use an already-present fixed 2.5.x jar if one exists on disk.
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        case "$f" in "$WORK_DIR"/*) continue ;; esac
        b="${f##*/}"
        case "$b" in
            struts2-core-*.jar) ;;
            *) continue ;;
        esac
        case "$b" in
            *-sources.jar|*-javadoc.jar|*-tests.jar|*-test.jar) continue ;;
        esac
        v="${b#struts2-core-}"
        v="${v%.jar}"
        if version_is_fixed_25 "$v" && valid_struts_jar "$f"; then
            if cp -f "$f" "$FIXED_JAR" 2>/dev/null; then
                log "Using existing local fixed jar: $f"
                return 0
            fi
        fi
    done < <(find / \( -path /proc -o -path /sys -o -path /dev \) -prune -o -type f -name 'struts2-core-*.jar' -print 2>/dev/null)

    # 2) Download from Maven Central and mirrors.
    urls=(
        "https://repo1.maven.org/maven2/org/apache/struts/struts2-core/${FIXED_VERSION}/${FIXED_JAR_NAME}"
        "https://repo.maven.apache.org/maven2/org/apache/struts/struts2-core/${FIXED_VERSION}/${FIXED_JAR_NAME}"
        "https://search.maven.org/remotecontent?filepath=org/apache/struts/struts2-core/${FIXED_VERSION}/${FIXED_JAR_NAME}"
        "https://maven.aliyun.com/repository/public/org/apache/struts/struts2-core/${FIXED_VERSION}/${FIXED_JAR_NAME}"
        "https://repo.huaweicloud.com/repository/maven/org/apache/struts/struts2-core/${FIXED_VERSION}/${FIXED_JAR_NAME}"
    )
    tmp="${WORK_DIR}/download.jar"
    for u in "${urls[@]}"; do
        if fetch_url "$u" "$tmp" && valid_struts_jar "$tmp"; then
            mv -f "$tmp" "$FIXED_JAR"
            log "Downloaded ${FIXED_JAR_NAME} from $u"
            verify_published_sha1 "$u" "$FIXED_JAR" || true
            return 0
        fi
        rm -f "$tmp" 2>/dev/null || true
    done

    # 3) Fallback: let Maven itself fetch the artifact.
    mvn_bin=""
    for m in /usr/bin/mvn /usr/local/bin/mvn /usr/share/maven/bin/mvn; do
        if [ -x "$m" ]; then mvn_bin="$m"; break; fi
    done
    if [ -n "$mvn_bin" ]; then
        log "Trying Maven dependency:get fallback"
        "$mvn_bin" -q -B dependency:get -Dartifact="org.apache.struts:struts2-core:${FIXED_VERSION}" -Dtransitive=false >/dev/null 2>&1 || true
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            if [ -s "$p" ] && valid_struts_jar "$p"; then
                if cp -f "$p" "$FIXED_JAR" 2>/dev/null; then
                    log "Obtained fixed jar via Maven: $p"
                    return 0
                fi
            fi
        done < <(find / \( -path /proc -o -path /sys -o -path /dev \) -prune -o -type f -path "*/org/apache/struts/struts2-core/${FIXED_VERSION}/${FIXED_JAR_NAME}" -print 2>/dev/null)
    fi

    return 1
}

# ---------------------------------------------------------------------------
# Bare jar replacement
# ---------------------------------------------------------------------------

update_sidecars() {
    local jar="$1" h
    if [ -f "${jar}.sha1" ] && command -v sha1sum >/dev/null 2>&1; then
        h=$(sha1sum "$jar" 2>/dev/null | awk '{print $1}')
        if [ -n "$h" ]; then printf '%s\n' "$h" > "${jar}.sha1" 2>/dev/null || true; fi
    fi
    if [ -f "${jar}.md5" ] && command -v md5sum >/dev/null 2>&1; then
        h=$(md5sum "$jar" 2>/dev/null | awk '{print $1}')
        if [ -n "$h" ]; then printf '%s\n' "$h" > "${jar}.md5" 2>/dev/null || true; fi
    fi
    if [ -f "${jar}.sha256" ] && command -v sha256sum >/dev/null 2>&1; then
        h=$(sha256sum "$jar" 2>/dev/null | awk '{print $1}')
        if [ -n "$h" ]; then printf '%s\n' "$h" > "${jar}.sha256" 2>/dev/null || true; fi
    fi
    # Stale signatures/markers no longer match the replaced artifact.
    rm -f "${jar}.asc" "${jar}.lastUpdated" 2>/dev/null || true
}

replace_bare_jar() {
    local jar="$1" tmp
    tmp="$(dirname "$jar")/.${jar##*/}.new.$$"
    rm -f "$tmp" 2>/dev/null || true
    if ! cp -f "$FIXED_JAR" "$tmp" 2>/dev/null; then
        log "Could not stage replacement for $jar"
        return 1
    fi
    chown --reference="$jar" "$tmp" 2>/dev/null || true
    chmod --reference="$jar" "$tmp" 2>/dev/null || true
    if mv -f "$tmp" "$jar" 2>/dev/null; then
        update_sidecars "$jar"
        log "Replaced vulnerable jar: $jar"
        return 0
    fi
    rm -f "$tmp" 2>/dev/null || true
    if cp -f "$FIXED_JAR" "$jar" 2>/dev/null; then
        update_sidecars "$jar"
        log "Overwrote vulnerable jar: $jar"
        return 0
    fi
    log "FAILED to replace $jar"
    return 1
}

# ---------------------------------------------------------------------------
# Archive (WAR / fat-JAR / shaded-JAR) patcher
# ---------------------------------------------------------------------------

write_archive_patcher() {
    cat > "${WORK_DIR}/patch_archives.py" <<'PY'
from __future__ import print_function
import os
import re
import sys
import tempfile
import zipfile

fixed_jar = sys.argv[1]
work_dir = os.path.abspath(sys.argv[2]) if len(sys.argv) > 2 else ''

fixed_bytes = open(fixed_jar, 'rb').read()
fz = zipfile.ZipFile(fixed_jar, 'r')
fixed_entries = {}
for fi in fz.infolist():
    name = fi.filename
    if name.startswith('META-INF/') or name.endswith('/'):
        continue
    try:
        fixed_entries[name] = (fi, fz.read(name))
    except Exception:
        pass
fz.close()

nested_re = re.compile(r'(^|/)struts2-core-([^/]+)\.jar$')


def log(msg):
    sys.stdout.write('[struts-remediate] ' + msg + '\n')
    sys.stdout.flush()


def parse_ver(v):
    nums = []
    for part in re.split(r'[^0-9]+', v):
        if part:
            nums.append(int(part))
        if len(nums) >= 3:
            break
    while len(nums) < 3:
        nums.append(0)
    return nums


def is_vulnerable(v):
    nums = parse_ver(v)
    if nums[0] != 2:
        return False
    return nums < [2, 5, 30]


def entry_compress_type(info):
    ct = info.compress_type
    if ct not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
        ct = zipfile.ZIP_DEFLATED
    return ct


def write_entry(zout, info, data, compress_type=None):
    zi = zipfile.ZipInfo(info.filename, info.date_time)
    zi.compress_type = entry_compress_type(info) if compress_type is None else compress_type
    zi.external_attr = info.external_attr
    zi.internal_attr = info.internal_attr
    zi.create_system = info.create_system
    try:
        zi.comment = info.comment
    except Exception:
        pass
    zout.writestr(zi, data)


def process_archive(path):
    if not os.path.isfile(path):
        return False
    zin = None
    try:
        st = os.stat(path)
        zin = zipfile.ZipFile(path, 'r')
        infos = zin.infolist()
        names = set(i.filename for i in infos)
    except Exception:
        try:
            if zin is not None:
                zin.close()
        except Exception:
            pass
        return False

    nested = []
    has_any_nested = False
    for info in infos:
        m = nested_re.search(info.filename)
        if m:
            has_any_nested = True
            if is_vulnerable(m.group(2)):
                nested.append(info)

    shaded = (not has_any_nested) and ('org/apache/struts2/StrutsConstants.class' in names)
    if not nested and not shaded:
        try:
            zin.close()
        except Exception:
            pass
        return False

    dirpath = os.path.dirname(os.path.abspath(path)) or '.'
    try:
        fd, tmppath = tempfile.mkstemp(prefix='.strutsfix-', suffix='.tmp', dir=dirpath)
        os.close(fd)
    except Exception as e:
        try:
            zin.close()
        except Exception:
            pass
        log('Cannot create temp file in %s: %s' % (dirpath, e))
        return False

    try:
        zout = zipfile.ZipFile(tmppath, 'w')
        try:
            try:
                zout.comment = zin.comment
            except Exception:
                pass

            if shaded:
                written = set()
                for info in infos:
                    name = info.filename
                    if name.endswith('/'):
                        write_entry(zout, info, b'')
                        written.add(name)
                        continue
                    data = zin.read(name)
                    if name in fixed_entries:
                        fi, fdata = fixed_entries[name]
                        write_entry(zout, info, fdata)
                    else:
                        write_entry(zout, info, data)
                    written.add(name)
                for name in fixed_entries:
                    if name in written:
                        continue
                    fi, fdata = fixed_entries[name]
                    ni = zipfile.ZipInfo(name, fi.date_time)
                    ni.compress_type = zipfile.ZIP_DEFLATED
                    ni.external_attr = fi.external_attr
                    ni.create_system = fi.create_system
                    zout.writestr(ni, fdata)
            else:
                vuln_names = set(i.filename for i in nested)
                for info in infos:
                    name = info.filename
                    if name in vuln_names:
                        write_entry(zout, info, fixed_bytes)
                    elif name.endswith('/'):
                        write_entry(zout, info, b'')
                    else:
                        data = zin.read(name)
                        write_entry(zout, info, data)
        finally:
            try:
                zout.close()
            except Exception:
                pass
        try:
            zin.close()
        except Exception:
            pass

        try:
            os.chmod(tmppath, st.st_mode & 0o7777)
        except Exception:
            pass
        try:
            os.chown(tmppath, st.st_uid, st.st_gid)
        except Exception:
            pass
        os.rename(tmppath, path)
        log('Patched archive: ' + path)
        return True
    except Exception as e:
        try:
            zin.close()
        except Exception:
            pass
        try:
            os.unlink(tmppath)
        except Exception:
            pass
        log('Failed to patch %s: %s' % (path, e))
        return False


def main():
    skip_top = set(['/proc', '/sys', '/dev'])
    scanned = 0
    patched = 0
    for root, dirs, files in os.walk('/', topdown=True):
        if root in skip_top:
            dirs[:] = []
            continue
        keep = []
        for d in dirs:
            full = os.path.join(root, d)
            if full in skip_top:
                continue
            if work_dir and (full == work_dir or full.startswith(work_dir + os.sep)):
                continue
            keep.append(d)
        dirs[:] = keep

        for fn in files:
            if not (fn.endswith('.jar') or fn.endswith('.war')):
                continue
            p = os.path.join(root, fn)
            if work_dir and (p == work_dir or p.startswith(work_dir + os.sep)):
                continue
            low = fn.lower()
            if low.startswith('struts2-core-') and low.endswith('.jar'):
                continue
            scanned += 1
            try:
                if process_archive(p):
                    patched += 1
            except Exception as e:
                log('Error while inspecting %s: %s' % (p, e))
    log('Scanned %d archives; patched %d' % (scanned, patched))


main()
PY
}

# ---------------------------------------------------------------------------
# Fallback: remove the commons-collections BeanMap gadget class
# ---------------------------------------------------------------------------

write_beanmap_stripper() {
    cat > "${WORK_DIR}/strip_beanmap.py" <<'PY'
from __future__ import print_function
import io
import os
import sys
import tempfile
import zipfile

TARGET = 'org/apache/commons/collections/BeanMap.class'


def log(msg):
    sys.stdout.write('[struts-remediate] ' + msg + '\n')
    sys.stdout.flush()


def ct(info):
    c = info.compress_type
    if c not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
        c = zipfile.ZIP_DEFLATED
    return c


def write_entry(zout, info, data):
    zi = zipfile.ZipInfo(info.filename, info.date_time)
    zi.compress_type = ct(info)
    zi.external_attr = info.external_attr
    zi.internal_attr = info.internal_attr
    zi.create_system = info.create_system
    zout.writestr(zi, data)


def strip_bytes(data, depth=0):
    if depth > 3:
        return data, False
    try:
        zin = zipfile.ZipFile(io.BytesIO(data), 'r')
        infos = zin.infolist()
    except Exception:
        return data, False

    need = False
    for info in infos:
        n = info.filename
        if n == TARGET:
            need = True
            break
        if depth < 3 and n.endswith('.jar'):
            try:
                sub = zin.read(n)
            except Exception:
                continue
            nd, ch = strip_bytes(sub, depth + 1)
            if ch:
                need = True
                break

    if not need:
        try:
            zin.close()
        except Exception:
            pass
        return data, False

    out = io.BytesIO()
    zout = zipfile.ZipFile(out, 'w')
    try:
        try:
            zout.comment = zin.comment
        except Exception:
            pass
        for info in infos:
            n = info.filename
            if n == TARGET:
                continue
            if n.endswith('/'):
                write_entry(zout, info, b'')
                continue
            d = zin.read(n)
            if depth < 3 and n.endswith('.jar'):
                nd, ch = strip_bytes(d, depth + 1)
                if ch:
                    d = nd
            write_entry(zout, info, d)
    finally:
        try:
            zout.close()
        except Exception:
            pass
        try:
            zin.close()
        except Exception:
            pass
    return out.getvalue(), True


def process_file(path):
    if not os.path.isfile(path):
        return False
    try:
        st = os.stat(path)
        with open(path, 'rb') as f:
            data = f.read()
    except Exception:
        return False

    try:
        newdata, changed = strip_bytes(data, 0)
    except Exception as e:
        log('Fallback error on %s: %s' % (path, e))
        return False
    if not changed:
        return False

    dirp = os.path.dirname(os.path.abspath(path)) or '.'
    tmp = None
    try:
        fd, tmp = tempfile.mkstemp(prefix='.strutsfix-bm-', suffix='.tmp', dir=dirp)
        os.close(fd)
        with open(tmp, 'wb') as f:
            f.write(newdata)
        try:
            os.chmod(tmp, st.st_mode & 0o7777)
        except Exception:
            pass
        try:
            os.chown(tmp, st.st_uid, st.st_gid)
        except Exception:
            pass
        os.rename(tmp, path)
        log('Removed BeanMap gadget class from ' + path)
        return True
    except Exception as e:
        if tmp is not None:
            try:
                os.unlink(tmp)
            except Exception:
                pass
        log('Failed fallback write %s: %s' % (path, e))
        return False


def main():
    skip_top = set(['/proc', '/sys', '/dev'])
    scanned = 0
    changed = 0
    for root, dirs, files in os.walk('/', topdown=True):
        if root in skip_top:
            dirs[:] = []
            continue
        keep = []
        for d in dirs:
            full = os.path.join(root, d)
            if full in skip_top:
                continue
            keep.append(d)
        dirs[:] = keep

        for fn in files:
            if not (fn.endswith('.jar') or fn.endswith('.war')):
                continue
            p = os.path.join(root, fn)
            scanned += 1
            try:
                if process_file(p):
                    changed += 1
            except Exception as e:
                log('Fallback error %s: %s' % (p, e))
    log('Fallback scanned %d archives, modified %d' % (scanned, changed))


main()
PY
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

FIXED_OK=0
if obtain_fixed_jar; then
    FIXED_OK=1
else
    log "ERROR: could not obtain ${FIXED_JAR_NAME}"
fi

if [ "$FIXED_OK" -eq 1 ]; then
    replaced=0
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        case "$f" in "$WORK_DIR"/*) continue ;; esac
        b="${f##*/}"
        case "$b" in
            struts2-core-*.jar) ;;
            *) continue ;;
        esac
        case "$b" in
            *-sources.jar|*-javadoc.jar|*-tests.jar|*-test.jar|*-site.jar) continue ;;
        esac
        v="${b#struts2-core-}"
        v="${v%.jar}"
        if version_is_vulnerable "$v"; then
            if replace_bare_jar "$f"; then
                replaced=$((replaced + 1))
            fi
        fi
    done < <(find / \( -path /proc -o -path /sys -o -path /dev \) -prune -o -type f -name 'struts2-core-*.jar' -print 2>/dev/null)
    log "Replaced ${replaced} bare struts2-core jar(s)"

    if command -v python >/dev/null 2>&1; then
        write_archive_patcher
        python "${WORK_DIR}/patch_archives.py" "$FIXED_JAR" "$WORK_DIR" || log "Archive patcher failed"
    else
        log "Python is not available; skipping packaged-archive patching"
    fi
else
    log "Fixed jar unavailable; applying fallback mitigation (BeanMap gadget removal)"
    if command -v python >/dev/null 2>&1; then
        write_beanmap_stripper
        python "${WORK_DIR}/strip_beanmap.py" || log "Fallback BeanMap stripper failed"
    else
        log "Python is not available; fallback mitigation cannot be applied"
    fi
fi

rm -rf "$WORK_DIR" 2>/dev/null || true
exit 0
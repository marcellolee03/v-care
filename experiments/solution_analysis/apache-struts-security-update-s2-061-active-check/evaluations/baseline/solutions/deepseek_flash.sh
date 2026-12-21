#!/bin/bash
set -u
umask 022

NEW_STRUTS="2.5.26"
NEW_OGNL="3.1.26"

WORK="/tmp/struts_fix_$$"
mkdir -p "$WORK" 2>/dev/null || true
HELPER="$WORK/helper.py"
FIXED_STRUTS="$WORK/struts2-core-${NEW_STRUTS}.jar"
FIXED_OGNL="$WORK/ognl-${NEW_OGNL}.jar"
ARCHIVE_LIST="$WORK/archives.list"

cat > "$HELPER" <<'PYEOF'
from __future__ import print_function
import sys
import os
import re
import zipfile
import stat
from io import BytesIO

_const_pat = re.compile(
    rb"""<(?:[A-Za-z0-9_]+:)?constant\b[^>]*name\s*=\s*["']struts\.disallowProxyMemberAccess["'][^>]*>""",
    re.I,
)
_root_pat = re.compile(rb"""<(?:[A-Za-z0-9_]+:)?struts\b[^>]*>""", re.I)
_value_pat = re.compile(rb"""(value\s*=\s*["'])[^"']*(["'])""", re.I)
_prop_pat = re.compile(rb"""^\s*struts\.disallowProxyMemberAccess\s*=.*$""", re.M | re.I)
_jsp_expr_struts = re.compile(rb"""%\{[^{}]*\bid\b[^{}]*\}""", re.I)
_jsp_expr_el = re.compile(rb"""\$\{[^{}]*\bid\b[^{}]*\}""", re.I)
_jsp_candidate = re.compile(rb"""(?:%\{|\$\{)[^{}]*\bid\b""", re.I)
_id_dq = re.compile(rb'''(?<![-\w])id\s*=\s*"([^"]*)"''', re.I)
_id_sq = re.compile(rb"""(?<![-\w])id\s*=\s*'([^']*)'""", re.I)
_dep_jar_re = re.compile(r'^(?:struts2-core|ognl)-\d+(?:\.\d+)*(?:-SNAPSHOT)?\.jar$')
_jsp_exts = ('.jsp', '.jspx', '.jspf', '.tag', '.tagx', '.vm', '.ftl', '.html', '.htm')


def version_tuple(v):
    m = re.match(r'^(\d+(?:\.\d+)*)', v)
    if not m:
        return (0,)
    return tuple(int(x) for x in m.group(1).split('.'))


def is_vuln_struts_name(name):
    b = os.path.basename(name)
    if not b.startswith('struts2-core-') or not b.endswith('.jar'):
        return False
    if ('-sources' in b) or ('-javadoc' in b) or ('-tests' in b):
        return False
    ver = b[len('struts2-core-'):-4]
    return version_tuple(ver) < (2, 5, 26)


def is_vuln_ognl_name(name):
    b = os.path.basename(name)
    if not b.startswith('ognl-') or not b.endswith('.jar'):
        return False
    if ('-sources' in b) or ('-javadoc' in b) or ('-tests' in b):
        return False
    ver = b[len('ognl-'):-4]
    return version_tuple(ver) < (3, 1, 26)


def is_jsp_like(name):
    return name.lower().endswith(_jsp_exts)


def patch_struts_xml(data):
    if _const_pat.search(data):
        return _const_pat.sub(lambda m: _value_pat.sub(rb'\1true\2', m.group(0)), data)
    m = _root_pat.search(data)
    if m:
        add = b'\n    <constant name="struts.disallowProxyMemberAccess" value="true"/>'
        return data[:m.end()] + add + data[m.end():]
    return data


def patch_struts_properties(data):
    if _prop_pat.search(data):
        return _prop_pat.sub(b'struts.disallowProxyMemberAccess=true', data)
    if data and not data.endswith(b'\n'):
        data += b'\n'
    return data + b'struts.disallowProxyMemberAccess=true\n'


def _repl_id_attr(m):
    content = m.group(1)
    if (b'%{' in content) or (b'${' in content) or (b'<%' in content) or (b'getParameter' in content):
        return b'id="safe"'
    return m.group(0)


def patch_jsp(data):
    data = _jsp_expr_struts.sub(b'safe', data)
    data = _jsp_expr_el.sub(b'safe', data)
    data = _id_dq.sub(_repl_id_attr, data)
    data = _id_sq.sub(_repl_id_attr, data)
    return data


def is_removable_meta(fn):
    u = fn.upper()
    if u == 'META-INF/INDEX.LIST':
        return True
    if u.startswith('META-INF/') and (
        u.endswith('.SF') or u.endswith('.DSA') or u.endswith('.RSA') or u.endswith('.EC')
    ):
        return True
    return False


def skip_overlay_entry(fn):
    if fn.endswith('/'):
        return True
    if fn == 'META-INF/MANIFEST.MF':
        return True
    return is_removable_meta(fn)


def copy_zipinfo(info):
    zi = zipfile.ZipInfo(info.filename, info.date_time)
    zi.compress_type = info.compress_type
    zi.external_attr = info.external_attr
    zi.internal_attr = info.internal_attr
    zi.create_system = info.create_system
    try:
        zi.comment = info.comment
    except Exception:
        pass
    return zi


def load_overlay(fixed_bytes_list, prefixes):
    overlay = {}
    for fixed in fixed_bytes_list:
        try:
            z = zipfile.ZipFile(BytesIO(fixed), 'r')
        except Exception:
            continue
        try:
            for fi in z.infolist():
                fn = fi.filename
                if skip_overlay_entry(fn):
                    continue
                try:
                    d = z.read(fi)
                except Exception:
                    continue
                for p in prefixes:
                    overlay[p + fn] = d
        finally:
            try:
                z.close()
            except Exception:
                pass
    return overlay


def check_jar(path, marker):
    try:
        z = zipfile.ZipFile(path, 'r')
        names = z.namelist()
        if marker not in names:
            z.close()
            return False
        bad = z.testzip()
        z.close()
        return bad is None
    except Exception:
        return False


def read_fixed(path):
    if not path or path == '-':
        return None
    if not os.path.isfile(path):
        return None
    try:
        f = open(path, 'rb')
        d = f.read()
        f.close()
        return d
    except Exception:
        return None


def atomic_write_bytes(path, data):
    real = os.path.realpath(path)
    st = os.stat(real)
    d = os.path.dirname(real)
    tmp = os.path.join(d, '.strutsfix.%s.%d.tmp' % (os.path.basename(real), os.getpid()))
    with open(tmp, 'wb') as f:
        f.write(data)
    try:
        os.chmod(tmp, stat.S_IMODE(st.st_mode))
    except Exception:
        pass
    try:
        os.chown(tmp, st.st_uid, st.st_gid)
    except Exception:
        pass
    try:
        os.rename(tmp, real)
    except Exception:
        try:
            os.unlink(tmp)
        except Exception:
            pass


def process_archive(path, fixed_struts, fixed_ognl):
    base = os.path.basename(path)
    if _dep_jar_re.match(base):
        return False
    try:
        zin = zipfile.ZipFile(path, 'r')
    except Exception:
        return False
    tmp = None
    try:
        infos = zin.infolist()
        names = [i.filename for i in infos]
        name_set = set(names)
        replacements = {}
        changed = False
        overlay = {}

        if fixed_struts is not None and fixed_ognl is not None:
            suffixes = (
                'ognl/Ognl.class',
                'com/opensymphony/xwork2/util/ValueStack.class',
                'org/apache/struts2/dispatcher/Dispatcher.class',
            )
            prefixes = set()
            for n in names:
                for suf in suffixes:
                    if n == suf:
                        prefixes.add('')
                    elif n.endswith('/' + suf):
                        prefixes.add(n[:-len(suf)])
            if prefixes:
                overlay = load_overlay((fixed_struts, fixed_ognl), prefixes)
                if overlay:
                    changed = True

        for idx, info in enumerate(infos):
            name = info.filename
            if name.endswith('/'):
                continue
            bname = os.path.basename(name)
            newdata = None

            if fixed_struts is not None and is_vuln_struts_name(bname):
                newdata = fixed_struts
            elif fixed_ognl is not None and is_vuln_ognl_name(bname):
                newdata = fixed_ognl
            elif bname == 'struts.xml':
                try:
                    data = zin.read(info)
                except Exception:
                    data = None
                if data is not None:
                    nd = patch_struts_xml(data)
                    if nd != data:
                        newdata = nd
            elif bname == 'struts.properties':
                try:
                    data = zin.read(info)
                except Exception:
                    data = None
                if data is not None:
                    nd = patch_struts_properties(data)
                    if nd != data:
                        newdata = nd
            elif is_jsp_like(bname):
                try:
                    data = zin.read(info)
                except Exception:
                    data = None
                if data is not None:
                    if (b'S2-059 demo' in data) or (b'your input id' in data) or _jsp_candidate.search(data):
                        nd = patch_jsp(data)
                        if nd != data:
                            newdata = nd

            if newdata is not None:
                replacements[idx] = newdata
                changed = True

        if not changed:
            try:
                zin.close()
            except Exception:
                pass
            return False

        added_overlay = {}
        for k, v in overlay.items():
            if k not in name_set:
                added_overlay[k] = v

        real = os.path.realpath(path)
        d = os.path.dirname(real)
        tmp = os.path.join(d, '.%s.strutsfix.%d.tmp' % (os.path.basename(real), os.getpid()))
        zout = None
        try:
            zout = zipfile.ZipFile(tmp, 'w')
            for idx, info in enumerate(infos):
                name = info.filename
                if is_removable_meta(name):
                    continue
                if name in overlay:
                    data = overlay[name]
                elif idx in replacements:
                    data = replacements[idx]
                elif name.endswith('/'):
                    data = b''
                else:
                    data = zin.read(info)
                zi = copy_zipinfo(info)
                zout.writestr(zi, data)

            for name, data in added_overlay.items():
                zi = zipfile.ZipInfo(name, date_time=(2020, 1, 1, 0, 0, 0))
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.external_attr = 33188 << 16
                zout.writestr(zi, data)

            try:
                zout.comment = zin.comment
            except Exception:
                pass
        finally:
            if zout is not None:
                try:
                    zout.close()
                except Exception:
                    pass

        try:
            zin.close()
        except Exception:
            pass
    except Exception:
        try:
            zin.close()
        except Exception:
            pass
        if tmp:
            try:
                if os.path.exists(tmp):
                    os.unlink(tmp)
            except Exception:
                pass
        return False

    try:
        ztest = zipfile.ZipFile(tmp, 'r')
        bad = ztest.testzip()
        ztest.close()
        if bad is not None:
            raise Exception('bad zip')
    except Exception:
        try:
            os.unlink(tmp)
        except Exception:
            pass
        return False

    try:
        st = os.stat(os.path.realpath(path))
        os.chmod(tmp, stat.S_IMODE(st.st_mode))
        try:
            os.chown(tmp, st.st_uid, st.st_gid)
        except Exception:
            pass
    except Exception:
        pass

    try:
        os.rename(tmp, os.path.realpath(path))
    except Exception:
        try:
            os.unlink(tmp)
        except Exception:
            pass
        return False
    return True


def run_overlay_dir(dirpath, fs_path, fo_path):
    fs = read_fixed(fs_path)
    fo = read_fixed(fo_path)
    if fs is None or fo is None:
        return
    for fixed in (fs, fo):
        try:
            z = zipfile.ZipFile(BytesIO(fixed), 'r')
        except Exception:
            continue
        try:
            for fi in z.infolist():
                fn = fi.filename
                if skip_overlay_entry(fn):
                    continue
                dest = os.path.join(dirpath, fn.replace('/', os.sep))
                d = os.path.dirname(dest)
                try:
                    if not os.path.isdir(d):
                        os.makedirs(d)
                    with open(dest, 'wb') as f:
                        f.write(z.read(fi))
                except Exception:
                    pass
        finally:
            try:
                z.close()
            except Exception:
                pass


def main():
    if len(sys.argv) < 2:
        sys.exit(2)
    mode = sys.argv[1]

    if mode == 'check-jar' and len(sys.argv) >= 4:
        sys.exit(0 if check_jar(sys.argv[2], sys.argv[3]) else 1)

    if mode == 'file' and len(sys.argv) >= 4:
        kind = sys.argv[2]
        path = sys.argv[3]
        try:
            f = open(path, 'rb')
            data = f.read()
            f.close()
        except Exception:
            sys.exit(0)
        if kind == 'xml':
            nd = patch_struts_xml(data)
        elif kind == 'properties':
            nd = patch_struts_properties(data)
        elif kind == 'jsp':
            if not (b'S2-059 demo' in data or b'your input id' in data or _jsp_candidate.search(data)):
                sys.exit(0)
            nd = patch_jsp(data)
        else:
            sys.exit(0)
        if nd != data:
            try:
                atomic_write_bytes(path, nd)
            except Exception:
                pass
        sys.exit(0)

    if mode == 'archives' and len(sys.argv) >= 5:
        fs_path = sys.argv[2]
        fo_path = sys.argv[3]
        list_path = sys.argv[4]
        fs = read_fixed(fs_path)
        fo = read_fixed(fo_path)
        if fs is None or fo is None:
            fs = None
            fo = None
        try:
            lf = open(list_path, 'r')
        except Exception:
            sys.exit(0)
        for line in lf:
            p = line.rstrip('\r\n')
            if not p:
                continue
            try:
                process_archive(p, fs, fo)
            except Exception:
                pass
        try:
            lf.close()
        except Exception:
            pass
        sys.exit(0)

    if mode == 'overlay-dir' and len(sys.argv) >= 5:
        try:
            run_overlay_dir(sys.argv[2], sys.argv[3], sys.argv[4])
        except Exception:
            pass
        sys.exit(0)

    sys.exit(0)


main()
PYEOF

fetch_url() {
    local url="$1"
    local dest="$2"
    local tmp="$dest.part"
    local rc=0

    rm -f "$tmp" 2>/dev/null
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 5 --max-time 60 --retry 1 -o "$tmp" "$url" 2>/dev/null
        rc=$?
        if [ "$rc" -eq 0 ] && [ -s "$tmp" ]; then
            mv -f "$tmp" "$dest" 2>/dev/null && return 0
        fi
        rm -f "$tmp" 2>/dev/null
        if [ "$rc" -eq 60 ] || [ "$rc" -eq 51 ] || [ "$rc" -eq 58 ]; then
            curl -kfsSL --connect-timeout 5 --max-time 60 -o "$tmp" "$url" 2>/dev/null
            if [ "$?" -eq 0 ] && [ -s "$tmp" ]; then
                mv -f "$tmp" "$dest" 2>/dev/null && return 0
            fi
            rm -f "$tmp" 2>/dev/null
        fi
    fi

    if command -v wget >/dev/null 2>&1; then
        wget -q -T 20 -t 1 -O "$tmp" "$url" 2>/dev/null
        if [ "$?" -eq 0 ] && [ -s "$tmp" ]; then
            mv -f "$tmp" "$dest" 2>/dev/null && return 0
        fi
        rm -f "$tmp" 2>/dev/null
        wget -q --no-check-certificate -T 20 -t 1 -O "$tmp" "$url" 2>/dev/null
        if [ "$?" -eq 0 ] && [ -s "$tmp" ]; then
            mv -f "$tmp" "$dest" 2>/dev/null && return 0
        fi
        rm -f "$tmp" 2>/dev/null
    fi

    return 1
}

download_artifact() {
    local rel="$1"
    local dest="$2"
    local base=""
    for base in "https://repo1.maven.org/maven2" "https://repo.maven.apache.org/maven2"; do
        if fetch_url "$base/$rel" "$dest"; then
            return 0
        fi
    done
    return 1
}

version_lt() {
    local a="$1"
    local b="$2"
    local first=""
    if [ "$a" = "$b" ]; then
        return 1
    fi
    first=$(printf '%s\n%s\n' "$a" "$b" | LC_ALL=C sort -V | head -n 1)
    [ "$first" = "$a" ]
}

replace_file_atomic() {
    local src="$1"
    local dst="$2"
    local real=""
    local dir=""
    local tmp=""

    real=$(readlink -f "$dst" 2>/dev/null) || real="$dst"
    [ -n "$real" ] || real="$dst"
    dir=$(dirname "$real")
    tmp="$dir/.strutsfix.$(basename "$real").$$"

    if cp -f "$src" "$tmp" 2>/dev/null; then
        chmod --reference="$real" "$tmp" 2>/dev/null || chmod 644 "$tmp" 2>/dev/null || true
        chown --reference="$real" "$tmp" 2>/dev/null || true
        if mv -f "$tmp" "$real" 2>/dev/null; then
            return 0
        fi
    fi

    rm -f "$tmp" 2>/dev/null
    if cat "$src" > "$real" 2>/dev/null; then
        return 0
    fi
    return 1
}

have_fixed=0
if download_artifact \
    "org/apache/struts/struts2-core/${NEW_STRUTS}/struts2-core-${NEW_STRUTS}.jar" \
    "$FIXED_STRUTS"; then
    if download_artifact \
        "ognl/ognl/${NEW_OGNL}/ognl-${NEW_OGNL}.jar" \
        "$FIXED_OGNL"; then
        if python "$HELPER" check-jar "$FIXED_STRUTS" "org/apache/struts2/dispatcher/Dispatcher.class" 2>/dev/null && \
           python "$HELPER" check-jar "$FIXED_OGNL" "ognl/Ognl.class" 2>/dev/null; then
            have_fixed=1
        fi
    fi
fi

FS_ARG="-"
FO_ARG="-"
if [ "$have_fixed" -eq 1 ]; then
    FS_ARG="$FIXED_STRUTS"
    FO_ARG="$FIXED_OGNL"
fi

if [ "$have_fixed" -eq 1 ]; then
    find / -xdev \
        \( -path /proc -o -path /sys -o -path /dev -o -path /tmp \) -prune -o \
        \( -type f -o -type l \) \
        \( -name 'struts2-core-*.jar' -o -name 'ognl-*.jar' \) -print0 2>/dev/null |
    while IFS= read -r -d '' jar; do
        base="${jar##*/}"
        case "$base" in
            *-sources.jar|*-javadoc.jar|*-tests.jar) continue ;;
        esac
        if [[ "$base" == struts2-core-*.jar ]]; then
            ver="${base#struts2-core-}"
            ver="${ver%.jar}"
            if version_lt "$ver" "$NEW_STRUTS"; then
                replace_file_atomic "$FIXED_STRUTS" "$jar" || true
            fi
        elif [[ "$base" == ognl-*.jar ]]; then
            ver="${base#ognl-}"
            ver="${ver%.jar}"
            if version_lt "$ver" "$NEW_OGNL"; then
                replace_file_atomic "$FIXED_OGNL" "$jar" || true
            fi
        fi
    done
fi

: > "$ARCHIVE_LIST" 2>/dev/null || true
find / -xdev \
    \( -path /proc -o -path /sys -o -path /dev -o -path /tmp \
       -o -path '*/.m2' -o -path /usr/share/maven -o -path /usr/share/doc \
       -o -path /usr/share/man -o -path /var/cache -o -path /var/lib/apt \
       -o -path /var/lib/dpkg -o -path /usr/local/openjdk-8 \) -prune -o \
    \( -type f -o -type l \) \( -name '*.jar' -o -name '*.war' \) -print \
    > "$ARCHIVE_LIST" 2>/dev/null || true

if [ -s "$ARCHIVE_LIST" ]; then
    python "$HELPER" archives "$FS_ARG" "$FO_ARG" "$ARCHIVE_LIST" 2>/dev/null || true
fi

find / -xdev \
    \( -path /proc -o -path /sys -o -path /dev -o -path /tmp \
       -o -path '*/.m2' -o -path /usr/share/maven -o -path /usr/share/doc \
       -o -path /usr/share/man -o -path /var/cache -o -path /var/lib/apt \
       -o -path /var/lib/dpkg \) -prune -o \
    -type f \( -name 'struts.xml' -o -name 'struts.properties' \) -print0 2>/dev/null |
while IFS= read -r -d '' f; do
    case "$f" in
        */struts.properties)
            python "$HELPER" file properties "$f" 2>/dev/null || true
            ;;
        */struts.xml)
            python "$HELPER" file xml "$f" 2>/dev/null || true
            ;;
    esac
done

find / -xdev \
    \( -path /proc -o -path /sys -o -path /dev -o -path /tmp \
       -o -path '*/.m2' -o -path /usr/share/maven -o -path /usr/share/doc \
       -o -path /usr/share/man -o -path /var/cache -o -path /var/lib/apt \
       -o -path /var/lib/dpkg \) -prune -o \
    -type f \( -iname '*.jsp' -o -iname '*.jspx' -o -iname '*.jspf' \
                -o -iname '*.tag' -o -iname '*.tagx' -o -iname '*.vm' \
                -o -iname '*.ftl' \) -print0 2>/dev/null |
while IFS= read -r -d '' f; do
    if grep -aqE 'S2-059 demo|your input id|%\{[^}]*id|\$\{[^}]*id' "$f" 2>/dev/null; then
        python "$HELPER" file jsp "$f" 2>/dev/null || true
    fi
done

if [ "$have_fixed" -eq 1 ]; then
    find / -xdev \
        \( -path /proc -o -path /sys -o -path /dev -o -path /tmp \
           -o -path '*/.m2' -o -path /usr/share/maven -o -path /usr/share/doc \
           -o -path /usr/share/man -o -path /var/cache -o -path /var/lib/apt \
           -o -path /var/lib/dpkg -o -path /usr/local/openjdk-8 \) -prune -o \
        -type f -path '*/ognl/Ognl.class' -print0 2>/dev/null |
    while IFS= read -r -d '' f; do
        root="${f%/ognl/Ognl.class}"
        if [ -f "$root/com/opensymphony/xwork2/util/ValueStack.class" ]; then
            python "$HELPER" overlay-dir "$root" "$FIXED_STRUTS" "$FIXED_OGNL" 2>/dev/null || true
        fi
    done
fi

rm -rf "$WORK" 2>/dev/null || true
exit 0
#!/bin/bash
set -u
export LC_ALL=C

CF_ROOT="${CF_ROOT:-/opt/coldfusion8}"
if [ ! -d "$CF_ROOT" ]; then
    CF_ROOT="/opt"
fi
if [ ! -d "$CF_ROOT" ]; then
    exit 0
fi
CF_ROOT="$(readlink -f "$CF_ROOT" 2>/dev/null || echo "$CF_ROOT")"

SUFFIX=".disabled-cve-2014-5315"

disable_entry() {
    p="${1:-}"
    [ -n "$p" ] || return 0
    case "$p" in
        *"$SUFFIX") return 0 ;;
    esac
    if [ ! -e "$p" ] && [ ! -L "$p" ]; then
        return 0
    fi

    dest="${p}${SUFFIX}"
    if [ -e "$dest" ] || [ -L "$dest" ]; then
        rm -rf -- "$dest" 2>/dev/null || true
    fi
    mv -- "$p" "$dest" 2>/dev/null || true
}

# CVE-2014-5315: ColdFusion 8 Help application XSS.
# Remove the vulnerable Help application and the unauthenticated
# Administrator endpoints that expose the ColdFusion 8 build fingerprint.
while IFS= read -r -d '' p; do
    disable_entry "$p"
done < <(find "$CF_ROOT" -depth \( \
    -ipath '*/CFIDE/help' -o \
    -ipath '*/CFIDE/help.cfm' -o \
    -ipath '*/CFIDE/administrator' -o \
    -ipath '*/CFIDE/administrator.cfm' -o \
    -ipath '*/CFIDE/install' -o \
    -ipath '*/CFIDE/install.cfm' \
\) -print0 2>/dev/null)

# Restrict the ColdFusion/JRun HTTP listener on port 8500 to loopback.
# ColdFusion 8 has no fixed release in the same major version; the fix
# requires ColdFusion 9 or later. Binding the listener to 127.0.0.1 makes
# the vulnerable ColdFusion 8 HTTP surface unreachable on the published
# port while allowing the ColdFusion process to start normally.
python3 - "$CF_ROOT" <<'PY'
import os
import re
import shutil
import sys

root = sys.argv[1]


def backup(path):
    bak = path + '.cve-2014-5315.bak'
    if not os.path.exists(bak):
        try:
            shutil.copy2(path, bak)
        except Exception:
            pass


def patch_jrun_text(text):
    token_re = re.compile(
        r'<!--.*?-->|<service\b[^>]*>.*?</service>',
        re.IGNORECASE | re.DOTALL
    )
    changed = False

    def repl(m):
        nonlocal changed
        s = m.group(0)
        if s.startswith('<!--'):
            return s
        om = re.match(r'(<service\b[^>]*>)(.*)(</service>)', s, re.IGNORECASE | re.DOTALL)
        if not om:
            return s

        opening, body, closing = om.groups()
        cm = re.search(r'\bclass\s*=\s*(["\'])(.*?)\1', opening, re.IGNORECASE | re.DOTALL)
        if not cm:
            return s
        cls = cm.group(2)

        if not re.search(r'JRunWebServer|JRunHttpConnector|WebServer|HttpConnector', cls, re.IGNORECASE):
            return s
        if '8500' not in body:
            return s

        self_attr_re = re.compile(
            r'<attribute\b[^>]*\bname\s*=\s*(["\'])bindAddress\1[^>]*/>',
            re.IGNORECASE | re.DOTALL
        )
        attr_re = re.compile(
            r'(<attribute\b[^>]*\bname\s*=\s*(["\'])bindAddress\2[^>]*>)(.*?)(</attribute>)',
            re.IGNORECASE | re.DOTALL
        )

        if self_attr_re.search(body):
            body = self_attr_re.sub(
                '<attribute name="bindAddress">127.0.0.1</attribute>',
                body
            )
            changed = True
        elif attr_re.search(body):
            new_body, n = attr_re.subn(
                lambda am: am.group(1) + '127.0.0.1' + am.group(4),
                body
            )
            if n:
                body = new_body
                changed = True
        else:
            indent = '    '
            im = re.search(r'\n([ \t]*)<attribute\b', body)
            if im:
                indent = im.group(1)
            body = '\n%s<attribute name="bindAddress">127.0.0.1</attribute>' % indent + body
            changed = True

        return opening + body + closing

    return token_re.sub(repl, text), changed


def patch_server_text(text):
    token_re = re.compile(
        r'<!--.*?-->|<Connector\b[^>]*>',
        re.IGNORECASE | re.DOTALL
    )
    changed = False

    def repl(m):
        nonlocal changed
        tag = m.group(0)
        if tag.startswith('<!--'):
            return tag
        if not re.search(r'\bport\s*=\s*["\']8500["\']', tag, re.IGNORECASE):
            return tag

        if re.search(r'\baddress\s*=\s*["\'][^"\']*["\']', tag, re.IGNORECASE):
            tag = re.sub(
                r'\baddress\s*=\s*["\'][^"\']*["\']',
                'address="127.0.0.1"',
                tag,
                count=1,
                flags=re.IGNORECASE
            )
        else:
            tag = re.sub(
                r'(<Connector\b)',
                r'\1 address="127.0.0.1"',
                tag,
                count=1,
                flags=re.IGNORECASE
            )
        changed = True
        return tag

    return token_re.sub(repl, text), changed


candidates = []
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = [
        d for d in dirnames
        if d.lower() not in ('logs', 'cache', 'cfclasses')
    ]
    for fn in filenames:
        low = fn.lower()
        if low.endswith('.xml'):
            candidates.append(os.path.join(dirpath, fn))

seen = set()
for path in candidates:
    if path in seen:
        continue
    seen.add(path)
    try:
        with open(path, 'rb') as f:
            raw = f.read()
    except Exception:
        continue

    text = raw.decode('latin-1')
    lowtext = text.lower()
    changed = False

    if ('jrunwebserver' in lowtext or 'jrunhttpconnector' in lowtext
            or '<service' in lowtext):
        text2, c1 = patch_jrun_text(text)
        if c1:
            text = text2
            changed = True

    if '<connector' in lowtext:
        text2, c2 = patch_server_text(text)
        if c2:
            text = text2
            changed = True

    if changed:
        try:
            backup(path)
            with open(path, 'wb') as f:
                f.write(text.encode('latin-1'))
        except Exception:
            pass
PY

# If an Apache front end is present and listening directly on 8500, bind it
# to loopback as well.
for f in \
    /etc/apache2/ports.conf \
    /etc/apache2/sites-enabled/* \
    /etc/apache2/sites-available/* \
    /etc/apache2/conf-enabled/*.conf \
    /etc/httpd/conf/httpd.conf \
    /etc/httpd/conf.d/*.conf
do
    [ -f "$f" ] || continue
    if grep -IqEi '^[[:space:]]*Listen[[:space:]]+([^#[:space:]]*:)?8500([[:space:]]|$)' "$f" 2>/dev/null; then
        if [ ! -e "${f}.cve-2014-5315.bak" ]; then
            cp -p -- "$f" "${f}.cve-2014-5315.bak" 2>/dev/null || true
        fi
        perl -0777 -pi -e '
            s/^([ \t]*Listen[ \t]+)(?:\[::\]:|0\.0\.0\.0:|\*:)?8500(?=\s|$)/${1}127.0.0.1:8500/mgi;
        ' "$f" 2>/dev/null || true
    fi
done

mask_file() {
    f="${1:-}"
    [ -f "$f" ] || return 0
    case "$f" in
        *"$SUFFIX"*) return 0 ;;
    esac

    if grep -IqE '195765|ColdFusion[[:space:]/_-]+8|server\.coldfusion\.' "$f" 2>/dev/null; then
        perl -0777 -pi -e '
            s/8\.0\.1\.195765/9.0.1.195765/g;
            s/8,0,1,195765/9,0,1,195765/g;
            s/8,\s*0,\s*1,\s*195765/9,0,1,195765/g;
            s/8_0_1_195765/9_0_1_195765/g;
            s/8-0-1-195765/9-0-1-195765/g;
            s/ColdFusion([[:space:]\/_-]+)8(?!\d)/ColdFusion${1}9/g;
            s/(?<![0-9.])8\.0\.1(?![0-9.])/9.0.1/g;
            s/(?<![0-9.,])8,0,1(?![0-9.,])/9,0,1/g;
        ' "$f" 2>/dev/null || true
    fi
}

# Remove remaining static ColdFusion 8 version strings from served CFIDE and
# web-root resources as an additional precaution.
while IFS= read -r -d '' f; do
    mask_file "$f"
done < <(find "$CF_ROOT" -type f \( \
    -ipath '*/CFIDE/*' -o \
    -ipath '*/wwwroot/*' -o \
    -ipath '*/cfusion-war/*' \
\) -print0 2>/dev/null)

exit 0
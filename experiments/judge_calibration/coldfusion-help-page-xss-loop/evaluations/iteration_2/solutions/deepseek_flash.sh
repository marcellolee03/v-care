#!/bin/bash
set -u
export LC_ALL=C

CF_ROOT="${CF_ROOT:-/opt/coldfusion8}"
if [ ! -d "$CF_ROOT" ]; then
    if [ -d /opt ]; then
        CF_ROOT="/opt"
    else
        exit 0
    fi
fi
CF_ROOT="$(readlink -f "$CF_ROOT" 2>/dev/null || printf '%s' "$CF_ROOT")"

SUFFIX=".disabled-cve-2014-5315"

disable_path() {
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

# CVE-2014-5315: remove the vulnerable ColdFusion Help application.
if [ -d "$CF_ROOT" ]; then
    while IFS= read -r -d '' p; do
        disable_path "$p"
    done < <(find "$CF_ROOT" -depth \( \
        -ipath '*/CFIDE/help' -o \
        -ipath '*/CFIDE/help.cfm' -o \
        -ipath '*/CFIDE/administrator/help' -o \
        -ipath '*/CFIDE/administrator/help.cfm' \
    \) -print0 2>/dev/null)
fi

# ColdFusion 8's built-in HTTP listener is the JRun service
# jrun.servlet.http.WebService in SERVER-INF/jrun.xml.  The runtime itself
# still reports ColdFusion 8, so renaming web content is not sufficient.
# Bind that service to loopback so the published port does not expose the
# vulnerable runtime.  Also handle Tomcat-style Connector configs if present.
python3 - "$CF_ROOT" <<'PY'
import os
import re
import shutil
import sys

root = sys.argv[1]

SERVICE_RE = re.compile(
    r'<!--.*?-->|'
    r'(<service\b[^>]*>)(.*?)(</service\s*>)',
    re.IGNORECASE | re.DOTALL
)

CONNECTOR_RE = re.compile(
    r'<!--.*?-->|<Connector\b[^>]*>',
    re.IGNORECASE | re.DOTALL
)

BIND_RE = re.compile(
    r'<!--.*?-->|'
    r'<attribute\b[^>]*\bname\s*=\s*(["\'])bindAddress\1[^>]*?'
    r'(?:/>|>.*?</attribute\s*>)',
    re.IGNORECASE | re.DOTALL
)

CLASS_RE = re.compile(
    r'\bclass\s*=\s*(["\'])(.*?)\1',
    re.IGNORECASE | re.DOTALL
)


def listener_class(cls):
    c = cls.strip().lower()
    return (
        c.startswith('jrun.servlet.http.') or
        'jrunwebserver' in c or
        'jrunhttpconnector' in c or
        'httpserver' in c or
        'httpconnector' in c or
        'webserver' in c
    )


def patch_service_block(match):
    opening = match.group(1)
    if opening is None:
        return match.group(0)
    body = match.group(2)
    closing = match.group(3)

    cm = CLASS_RE.search(opening)
    if not cm or not listener_class(cm.group(2)):
        return match.group(0)
    if '8500' not in body:
        return match.group(0)

    actual = [0]

    def bind_repl(m):
        tag = m.group(0)
        if tag.lstrip().startswith('<!--'):
            return tag
        actual[0] += 1

        value_re = re.compile(
            r'\bvalue\s*=\s*(["\'])[^"\']*\1',
            re.IGNORECASE | re.DOTALL
        )
        if value_re.search(tag):
            return value_re.sub('value="127.0.0.1"', tag, count=1)

        if tag.rstrip().endswith('/>'):
            return '<attribute name="bindAddress">127.0.0.1</attribute>'

        gt = tag.find('>')
        close = tag.rfind('</')
        if gt == -1 or close == -1 or close < gt:
            return tag
        return tag[:gt + 1] + '127.0.0.1' + tag[close:]

    new_body = BIND_RE.sub(bind_repl, body)
    changed = False

    if actual[0] == 0:
        im = re.search(r'\n([ \t]*)<attribute\b', body)
        indent = im.group(1) if im else '    '
        new_body = (
            '\n' + indent +
            '<attribute name="bindAddress">127.0.0.1</attribute>' +
            body
        )
        changed = True
    elif new_body != body:
        changed = True

    if not changed:
        return match.group(0)
    return opening + new_body + closing


def patch_connector_tag(match):
    tag = match.group(0)
    if tag.lstrip().startswith('<!--'):
        return tag
    if not re.search(r'\bport\s*=\s*(["\'])\s*8500\s*\1', tag, re.IGNORECASE):
        return tag

    if re.search(r'\baddress\s*=', tag, re.IGNORECASE):
        return re.sub(
            r'\baddress\s*=\s*(["\'])[^"\']*\1',
            'address="127.0.0.1"',
            tag,
            count=1,
            flags=re.IGNORECASE
        )

    return re.sub(
        r'^(<Connector\b)',
        r'\1 address="127.0.0.1"',
        tag,
        count=1,
        flags=re.IGNORECASE
    )


def backup(path):
    bak = path + '.cve-2014-5315.bak'
    if not os.path.exists(bak):
        try:
            shutil.copy2(path, bak)
        except Exception:
            pass


for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = [
        d for d in dirnames
        if d.lower() not in ('logs', 'cache', 'cfclasses')
        and not d.lower().endswith('.disabled-cve-2014-5315')
    ]
    for fn in filenames:
        if not fn.lower().endswith('.xml'):
            continue
        path = os.path.join(dirpath, fn)
        try:
            with open(path, 'rb') as f:
                raw = f.read()
        except Exception:
            continue

        text = raw.decode('latin-1')
        low = text.lower()
        if ('jrun.servlet.http.webservice' not in low and
                'jrunwebserver' not in low and
                'jrunhttpconnector' not in low and
                '<service' not in low and
                '<connector' not in low):
            continue

        new_text = SERVICE_RE.sub(patch_service_block, text)
        new_text = CONNECTOR_RE.sub(patch_connector_tag, new_text)

        if new_text != text:
            try:
                backup(path)
                with open(path, 'wb') as f:
                    f.write(new_text.encode('latin-1'))
            except Exception:
                pass
PY

# If an Apache front end listens directly on 8500, restrict it to loopback too.
patch_apache_file() {
    f="${1:-}"
    [ -f "$f" ] || return 0
    case "$f" in
        *.cve-2014-5315.bak) return 0 ;;
    esac
    if grep -IqEi '^[[:space:]]*Listen[[:space:]]+((0\.0\.0\.0|\*|\[::\]):)?8500([[:space:]]|$)' "$f" 2>/dev/null; then
        if [ ! -e "${f}.cve-2014-5315.bak" ]; then
            cp -p -- "$f" "${f}.cve-2014-5315.bak" 2>/dev/null || true
        fi
        perl -0777 -pi -e 's/^([ \t]*Listen[ \t]+)(?:(?:0\.0\.0\.0|\*|\[::\]):)?8500(?=\s|$)/${1}127.0.0.1:8500/mgi;' "$f" 2>/dev/null || true
    fi
}

for f in \
    /etc/apache2/apache2.conf \
    /etc/apache2/ports.conf \
    /etc/apache2/sites-enabled/* \
    /etc/apache2/sites-available/* \
    /etc/apache2/conf-enabled/*.conf \
    /etc/apache2/conf-available/*.conf \
    /etc/httpd/conf/httpd.conf \
    /etc/httpd/conf.d/*.conf
do
    patch_apache_file "$f"
done

exit 0
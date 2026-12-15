#!/bin/bash
# Remediate CVE-2017-1000028 (GlassFish admin-console /theme directory traversal)
# by binding the vulnerable GlassFish administration listener to loopback.
# This removes reachability from the published container port while allowing
# the GlassFish process itself to continue starting normally.  If the domain
# configuration cannot be changed, the admin web application's /theme/*
# handler is disabled/denied as a fallback.

set -u

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

DOMAIN_XMLS="$(
  {
    for candidate in \
      "${GLASSFISH_HOME:-}/glassfish/domains/domain1/config/domain.xml" \
      "/usr/local/glassfish4/glassfish/domains/domain1/config/domain.xml" \
      "/usr/local/glassfish/glassfish/domains/domain1/config/domain.xml" \
      "/opt/glassfish4/glassfish/domains/domain1/config/domain.xml" \
      "/opt/glassfish/glassfish/domains/domain1/config/domain.xml" \
      "/usr/local/glassfish7/glassfish/domains/domain1/config/domain.xml" \
      "/usr/local/glassfish8/glassfish/domains/domain1/config/domain.xml"
    do
      [ -f "$candidate" ] && printf '%s\n' "$candidate"
    done

    find /usr/local /opt /srv /home /root /var \
      -type f -path '*/glassfish/domains/*/config/domain.xml' \
      -print 2>/dev/null
  } | sort -u
)"

update_domain_listener() {
  python3 - "$1" <<'PY'
import re
import sys
import xml.etree.ElementTree as ET

path = sys.argv[1]

try:
    with open(path, "r", encoding="utf-8") as fh:
        data = fh.read()
except Exception as exc:
    sys.stderr.write("cannot read %s: %s\n" % (path, exc))
    sys.exit(1)

def well_formed(text):
    try:
        ET.fromstring(text)
        return True
    except Exception:
        return False

original_ok = well_formed(data)
listener_re = re.compile(r"<network-listener\b[^>]*?(?:/>|>)", re.S)
changed_count = 0

def fix_listener(match):
    global changed_count
    tag = match.group(0)

    if not (
        re.search(r'\bname\s*=\s*["\']admin-listener["\']', tag)
        or re.search(r'\bport\s*=\s*["\']4848["\']', tag)
    ):
        return tag

    changed_count += 1

    if re.search(r'\baddress\s*=\s*["\'][^"\']*["\']', tag):
        return re.sub(
            r'\baddress\s*=\s*["\'][^"\']*["\']',
            'address="127.0.0.1"',
            tag,
            count=1,
        )

    trimmed = tag.rstrip()
    if trimmed.endswith("/>"):
        return trimmed[:-2].rstrip() + ' address="127.0.0.1"/>'
    if trimmed.endswith(">"):
        return trimmed[:-1].rstrip() + ' address="127.0.0.1">'
    return tag

new_data = listener_re.sub(fix_listener, data)

if changed_count == 0:
    sys.stderr.write("no admin/4848 network-listener found in %s\n" % path)
    sys.exit(2)

if original_ok and not well_formed(new_data):
    sys.stderr.write("patched %s is not well-formed XML\n" % path)
    sys.exit(3)

try:
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(new_data)
except Exception as exc:
    sys.stderr.write("cannot write %s: %s\n" % (path, exc))
    sys.exit(4)

print("bound %d admin network listener(s) to 127.0.0.1 in %s" % (changed_count, path))
sys.exit(0)
PY
}

FIXED=0

for domain_xml in $DOMAIN_XMLS; do
  [ -f "$domain_xml" ] || continue

  backup="/tmp/glassfish-domain-$$.bak"
  cp -p "$domain_xml" "$backup" 2>/dev/null || backup=""

  if update_domain_listener "$domain_xml"; then
    FIXED=1
  else
    if [ -n "$backup" ] && [ -f "$backup" ]; then
      cp -p "$backup" "$domain_xml" 2>/dev/null || true
    fi
  fi
done

if [ "$FIXED" -eq 1 ]; then
  exit 0
fi

# Fallback: disable the admin console /theme/* servlet mapping and deny access
# to /theme/* in the expanded admin GUI web application.
for webxml in $(find /usr/local /opt /srv /home /root \
  -type f -path '*/__admingui*/WEB-INF/web.xml' -print 2>/dev/null); do
  if python3 - "$webxml" <<'PY'
import re
import sys

path = sys.argv[1]

try:
    with open(path, "r", encoding="utf-8") as fh:
        data = fh.read()
except Exception:
    sys.exit(1)

if "Block-ThemeServlet-Traversal" in data:
    sys.exit(0)

if "/theme/*" not in data or "</web-app>" not in data:
    sys.exit(1)

constraint = """
  <security-constraint>
    <display-name>Block-ThemeServlet-Traversal</display-name>
    <web-resource-collection>
      <web-resource-name>Block-ThemeServlet-Traversal</web-resource-name>
      <url-pattern>/theme/*</url-pattern>
    </web-resource-collection>
    <auth-constraint/>
  </security-constraint>
"""

data = data.replace("</web-app>", constraint + "</web-app>", 1)

mapping_re = re.compile(
    r"<servlet-mapping\b[^>]*>"
    r"(?:(?!</servlet-mapping>).)*?"
    r"<url-pattern>\s*/theme/\*\s*</url-pattern>"
    r"(?:(?!</servlet-mapping>).)*?"
    r"</servlet-mapping>",
    re.S,
)
data = mapping_re.sub("", data, count=1)

try:
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(data)
except Exception:
    sys.exit(1)

print("disabled /theme/* handling in %s" % path)
sys.exit(0)
PY
  then
    FIXED=1
  fi
done

if [ "$FIXED" -eq 1 ]; then
  exit 0
fi

exit 1
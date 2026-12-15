#!/usr/bin/env bash
set -uo pipefail
export DEBIAN_FRONTEND=noninteractive

log()  { echo "[remediate] $*"; }
fail() { echo "[remediate] ERROR: $*" >&2; exit 1; }

VALVE_CLASS="org.apache.catalina.valves.rewrite.RewriteValve"
VALVE_XML="<Valve className=\"${VALVE_CLASS}\" />"

# 1. Locate the Tomcat server.xml used by Jira
SERVER_XML=""
for base in /opt/atlassian /opt /usr/local /usr/share /var/atlassian; do
    [ -d "$base" ] || continue
    while IFS= read -r f; do
        if grep -q '<Host' "$f" 2>/dev/null && grep -q '<Engine' "$f" 2>/dev/null; then
            SERVER_XML="$f"
            break
        fi
    done < <(find "$base" -maxdepth 6 -type f -name server.xml -path '*/conf/*' 2>/dev/null)
    [ -n "$SERVER_XML" ] && break
done
[ -n "$SERVER_XML" ] || fail "Tomcat server.xml for Jira not found"
log "Using $SERVER_XML"

CONF_DIR=$(dirname "$SERVER_XML")
INSTALL_ROOT=$(dirname "$CONF_DIR")

# 2. Confirm the Tomcat install ships RewriteValve (otherwise Tomcat would fail to start)
if ! grep -rqa --include='*.jar' "org/apache/catalina/valves/rewrite/RewriteValve" "$INSTALL_ROOT" 2>/dev/null; then
    fail "RewriteValve class not found under $INSTALL_ROOT; refusing to change server.xml"
fi

# 3. Determine engine and host names (defaults match stock Jira)
ENGINE_NAME=$(perl -0777 -ne 'print $1 if /<Engine\b[^>]*?\bname="([^"]+)"/' "$SERVER_XML" 2>/dev/null | head -n1)
HOST_NAME=$(perl -0777 -ne 'print $1 if /<Host\b[^>]*?\bname="([^"]+)"/' "$SERVER_XML" 2>/dev/null | head -n1)
ENGINE_NAME=${ENGINE_NAME:-Catalina}
HOST_NAME=${HOST_NAME:-localhost}

# 4. Back up the original server.xml once
BACKUP="${SERVER_XML}.orig"
[ -f "$BACKUP" ] || cp -p "$SERVER_XML" "$BACKUP" || fail "backup failed"

# 5. Insert the RewriteValve into the first non-commented <Host> element
if grep -q "$VALVE_CLASS" "$SERVER_XML"; then
    log "RewriteValve already present in server.xml"
else
    TMP=$(mktemp) || fail "mktemp failed"
    VALVE="$VALVE_XML" perl -0777 -e '
        my $valve = $ENV{VALVE};
        local $/;
        my $s = <STDIN>;
        my $done = 0;
        $s =~ s{(<!--.*?-->)|(<Host\b[^>]*>)}{
            if (defined $2 && !$done) { $done = 1; "$2\n        $valve" }
            else { defined $1 ? $1 : $2 }
        }gse;
        print $s;
        exit($done ? 0 : 3);
    ' < "$SERVER_XML" > "$TMP"
    rc=$?
    if [ $rc -ne 0 ]; then
        rm -f "$TMP"
        fail "no uncommented <Host> element found in server.xml"
    fi

    OPEN=$(grep -o '<Host\b' "$TMP" | wc -l)
    CLOSE=$(grep -o '</Host>' "$TMP" | wc -l)
    if [ "$OPEN" -ne "$CLOSE" ]; then
        rm -f "$TMP"
        fail "server.xml structure check failed after edit; original left untouched"
    fi

    cat "$TMP" > "$SERVER_XML" || fail "failed to write server.xml"
    rm -f "$TMP"
    log "Inserted RewriteValve into <Host name=\"$HOST_NAME\">"
fi

# 6. Write host-level rewrite rules: reject ';' path parameters that point at WEB-INF/META-INF
RW_DIR="$CONF_DIR/$ENGINE_NAME/$HOST_NAME"
mkdir -p "$RW_DIR" || fail "cannot create $RW_DIR"
cat > "$RW_DIR/rewrite.config" <<'EOF'
# Block path-parameter access to protected WEB-INF/META-INF directories
# (e.g. /s/x/_/;/WEB-INF/web.xml), including URL-encoded variants.
RewriteCond %{REQUEST_URI} (?i)(;|%(25)?3b).*/(web-inf|meta-inf)
RewriteRule ^.*$ - [F]
EOF
[ -s "$RW_DIR/rewrite.config" ] || fail "failed to write rewrite.config"
log "Wrote $RW_DIR/rewrite.config"

# 7. Final sanity check
grep -q "$VALVE_CLASS" "$SERVER_XML" || fail "valve missing after edit"
log "Remediation applied. Changes take effect on container restart; Tomcat keeps running with its original command."
exit 0
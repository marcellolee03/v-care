#!/bin/bash
# Remediation: CVE-2021-22144 (Elasticsearch 1.1.1 Grok parser DoS)
# Strategy: disable (tier 4). Elasticsearch 1.1.1 cannot be fixed in place without a
# major upgrade and index migration, so the vulnerable HTTP/transport listeners are
# restricted to the container loopback interface. The finding is no longer reachable
# through the published port after restart, and the service keeps running as PID 1.

set -u
set -o pipefail

ES_HOME="${ES_HOME:-/usr/share/elasticsearch}"
LOG_TAG="remediate-cve-2021-22144"

log() { echo "[$LOG_TAG] $*"; }
fail() { echo "[$LOG_TAG] ERROR: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || log "warning: not running as root; continuing with current permissions"

# Locate the configuration file.
CONF_DIR="$ES_HOME/config"
CONF_FILE="$CONF_DIR/elasticsearch.yml"

if [ ! -f "$CONF_FILE" ]; then
    FOUND="$(find "$ES_HOME" /etc/elasticsearch -maxdepth 3 -name 'elasticsearch.yml' 2>/dev/null | head -n 1)"
    if [ -n "$FOUND" ]; then
        CONF_FILE="$FOUND"
    else
        log "no elasticsearch.yml found; creating $CONF_FILE"
        mkdir -p "$CONF_DIR" || fail "cannot create $CONF_DIR"
        : > "$CONF_FILE" || fail "cannot create $CONF_FILE"
    fi
fi

[ -w "$CONF_FILE" ] || fail "config file not writable: $CONF_FILE"
log "using config file: $CONF_FILE"

# Back up the original configuration once.
BACKUP="${CONF_FILE}.orig-cve-2021-22144"
if [ ! -f "$BACKUP" ]; then
    cp -p "$CONF_FILE" "$BACKUP" || fail "backup failed"
    log "backup written to $BACKUP"
fi

# Remove any existing network binding settings so the new value is authoritative.
TMP="$(mktemp "${CONF_FILE}.XXXXXX")" || fail "cannot create temp file"
grep -Ev '^[[:space:]]*network\.(host|bind_host|publish_host)[[:space:]]*:' "$CONF_FILE" > "$TMP" || true

# Bind HTTP and transport listeners to loopback only.
{
    echo ""
    echo "# CVE-2021-22144 mitigation: restrict listeners to loopback"
    echo "network.host: 127.0.0.1"
} >> "$TMP"

# Preserve original ownership and permissions, then replace atomically.
chmod --reference="$CONF_FILE" "$TMP" 2>/dev/null || true
chown --reference="$CONF_FILE" "$TMP" 2>/dev/null || true
mv -f "$TMP" "$CONF_FILE" || fail "failed to replace $CONF_FILE"

# Validate the result.
if grep -Eq '^[[:space:]]*network\.host[[:space:]]*:[[:space:]]*127\.0\.0\.1[[:space:]]*$' "$CONF_FILE"; then
    log "network.host set to 127.0.0.1"
else
    fail "validation failed: network.host not set"
fi

# Confirm no conflicting network settings remain.
if grep -Eq '^[[:space:]]*network\.(bind_host|publish_host)[[:space:]]*:' "$CONF_FILE"; then
    fail "validation failed: conflicting network binding settings remain"
fi

# Changes are on the filesystem and take effect on 'docker restart'.
# Do not kill or stop PID 1 here.
log "remediation applied; container restart required to take effect"
exit 0
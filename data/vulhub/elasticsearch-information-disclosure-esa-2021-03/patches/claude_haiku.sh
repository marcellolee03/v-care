#!/bin/bash
# Remediation: Elasticsearch 1.1.1 information disclosure (CVE-2020-7021 / ESA-2021-03)
# Strategy: disable the vulnerable HTTP listener on port 9200 via the service's own config.
# Note: the vendor fix requires upgrading to 6.8.14+ or 7.10.0+, which is a major upgrade from 1.x
# with data-format and runtime (non-root) implications. This script applies a config-level mitigation
# that removes the network-reachable surface. It does not make the installed version current.
# The node keeps its transport listener (9300) for cluster traffic.

set -u

ES_HOME="/usr/share/elasticsearch"
CONF_FILE=""

for candidate in \
    "${ES_HOME}/config/elasticsearch.yml" \
    "/etc/elasticsearch/elasticsearch.yml" \
    "${ES_HOME}/elasticsearch.yml"; do
    if [ -f "$candidate" ]; then
        CONF_FILE="$candidate"
        break
    fi
done

if [ -z "$CONF_FILE" ]; then
    CONF_FILE="${ES_HOME}/config/elasticsearch.yml"
    mkdir -p "$(dirname "$CONF_FILE")" || { echo "ERROR: cannot create config directory" >&2; exit 1; }
    touch "$CONF_FILE" || { echo "ERROR: cannot create ${CONF_FILE}" >&2; exit 1; }
    echo "INFO: no existing elasticsearch.yml found, created ${CONF_FILE}"
fi

BACKUP="${CONF_FILE}.bak.$(date +%Y%m%d%H%M%S)"
cp -p "$CONF_FILE" "$BACKUP" || { echo "ERROR: cannot back up ${CONF_FILE}" >&2; exit 1; }
echo "INFO: backup written to ${BACKUP}"

# Remove any existing http.enabled setting (commented or not) so the final value is unambiguous.
TMP_FILE="$(mktemp)" || { echo "ERROR: mktemp failed" >&2; exit 1; }
grep -Ev '^[[:space:]]*#?[[:space:]]*http\.enabled[[:space:]]*:' "$CONF_FILE" > "$TMP_FILE" || true
{
    cat "$TMP_FILE"
    echo ""
    echo "# Remediation for CVE-2020-7021: disable the HTTP API listener"
    echo "http.enabled: false"
} > "${CONF_FILE}.new" || { echo "ERROR: failed writing new config" >&2; rm -f "$TMP_FILE"; exit 1; }

mv "${CONF_FILE}.new" "$CONF_FILE" || { echo "ERROR: failed replacing config" >&2; rm -f "$TMP_FILE"; exit 1; }
rm -f "$TMP_FILE"
chmod 644 "$CONF_FILE" 2>/dev/null || true

# Verify the setting is present and effective.
if grep -Eq '^[[:space:]]*http\.enabled[[:space:]]*:[[:space:]]*false[[:space:]]*$' "$CONF_FILE"; then
    echo "OK: http.enabled: false is set in ${CONF_FILE}"
else
    echo "ERROR: verification failed for ${CONF_FILE}" >&2
    cp -p "$BACKUP" "$CONF_FILE" 2>/dev/null
    exit 1
fi

# Do not touch PID 1 or attempt service management; the container restart applies this change.
echo "INFO: remediation applied. Restart the container to load the new configuration."
exit 0
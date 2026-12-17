#!/bin/bash
# Remediation: Elasticsearch 1.1.1 exposed on tcp/9200 (CVE-2021-22135, CVE-2021-22137).
# Fix tier: disable. The fixed releases (6.8.15 / 7.12.0) are a major upgrade, and
# 1.x on-disk indices are not readable by 6.x or later, so an in-place upgrade could
# stop the container from starting. Binding the HTTP and transport listeners to the
# loopback interface removes the network-reachable surface, keeps the main process
# running, and keeps the node usable from inside the container.

set -eu

ES_HOME="/usr/share/elasticsearch"
CONF_DIR="${ES_HOME}/config"
CONF_FILE="${CONF_DIR}/elasticsearch.yml"
MARKER_BEGIN="# BEGIN remediation: loopback-only listeners"
MARKER_END="# END remediation: loopback-only listeners"

log() {
    printf '[remediate-es] %s\n' "$*"
}

if [ ! -d "${ES_HOME}" ]; then
    log "ERROR: ${ES_HOME} not found; cannot apply remediation."
    exit 1
fi

mkdir -p "${CONF_DIR}"

if [ -f "${CONF_FILE}" ]; then
    BACKUP="${CONF_FILE}.bak.$(date +%Y%m%d%H%M%S)"
    cp -p "${CONF_FILE}" "${BACKUP}"
    log "Backed up existing config to ${BACKUP}"
else
    : > "${CONF_FILE}"
    log "Created ${CONF_FILE}"
fi

TMP_FILE="$(mktemp "${CONF_DIR}/elasticsearch.yml.XXXXXX")"

# Remove any previous remediation block and any existing network.host / http.host /
# transport.host settings so the new values are authoritative.
awk -v b="${MARKER_BEGIN}" -v e="${MARKER_END}" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    skip { next }
    /^[[:space:]]*(network\.host|http\.host|transport\.host)[[:space:]]*:/ { next }
    { print }
' "${CONF_FILE}" > "${TMP_FILE}"

{
    cat "${TMP_FILE}"
    printf '\n%s\n' "${MARKER_BEGIN}"
    printf 'network.host: 127.0.0.1\n'
    printf 'http.host: 127.0.0.1\n'
    printf 'transport.host: 127.0.0.1\n'
    printf '%s\n' "${MARKER_END}"
} > "${CONF_FILE}.new"

rm -f "${TMP_FILE}"
mv "${CONF_FILE}.new" "${CONF_FILE}"
chmod 0644 "${CONF_FILE}"

# Keep ownership consistent with the runtime user if one exists.
if getent passwd elasticsearch >/dev/null 2>&1; then
    chown elasticsearch:elasticsearch "${CONF_FILE}" || true
fi

# Sanity check: the remediation block must be present exactly once.
COUNT="$(grep -c -F "${MARKER_BEGIN}" "${CONF_FILE}" || true)"
if [ "${COUNT}" != "1" ]; then
    log "ERROR: remediation block not written correctly (count=${COUNT})."
    exit 1
fi

log "Elasticsearch HTTP and transport listeners restricted to 127.0.0.1."
log "Takes effect on container restart. Verify after restart that port 9200 is not reachable via the published port."
exit 0
#!/bin/bash
# Remediation: Elasticsearch 1.1.1 (EOL) is reachable on the network.
# Strategy: restrict the HTTP listener to loopback so it is no longer exposed on the
# published port. Local services in the container keep working. The EOL software
# remains installed, and this change is documented for follow-up upgrade planning.

set -u

ES_HOME="/usr/share/elasticsearch"
CONF_DIR="${ES_HOME}/config"
CONF_FILE="${CONF_DIR}/elasticsearch.yml"
BIND_ADDR="127.0.0.1"
TS="$(date +%Y%m%d%H%M%S)"

log() { echo "[remediation] $*"; }
fail() { echo "[remediation] ERROR: $*" >&2; exit 1; }

# Locate the active configuration file if it is not in the default location.
if [ ! -f "${CONF_FILE}" ]; then
    FOUND="$(find "${ES_HOME}" /etc/elasticsearch -maxdepth 3 -name 'elasticsearch.yml' -type f 2>/dev/null | head -n 1)"
    if [ -n "${FOUND}" ]; then
        CONF_FILE="${FOUND}"
        CONF_DIR="$(dirname "${CONF_FILE}")"
    fi
fi

mkdir -p "${CONF_DIR}" || fail "cannot create ${CONF_DIR}"

if [ -f "${CONF_FILE}" ]; then
    cp -p "${CONF_FILE}" "${CONF_FILE}.bak.${TS}" || fail "cannot back up ${CONF_FILE}"
    log "backed up configuration to ${CONF_FILE}.bak.${TS}"
else
    touch "${CONF_FILE}" || fail "cannot create ${CONF_FILE}"
    log "no configuration file existed; created ${CONF_FILE}"
fi

# Remove any existing http.host / http.bind_host / http.publish_host entries so the
# new value is authoritative, then append the loopback binding.
TMP_FILE="$(mktemp)" || fail "cannot create temp file"
grep -Ev '^[[:space:]]*http\.(host|bind_host|publish_host)[[:space:]]*:' "${CONF_FILE}" > "${TMP_FILE}" || true

{
    echo ""
    echo "# Added by security remediation: restrict HTTP API to loopback."
    echo "http.host: ${BIND_ADDR}"
} >> "${TMP_FILE}"

# Replace the file atomically while keeping original permissions.
chmod --reference="${CONF_FILE}" "${TMP_FILE}" 2>/dev/null || chmod 644 "${TMP_FILE}"
mv -f "${TMP_FILE}" "${CONF_FILE}" || fail "cannot write ${CONF_FILE}"

# Verify the change is present and the file is readable.
if ! grep -q "^http\.host: ${BIND_ADDR}$" "${CONF_FILE}"; then
    fail "verification failed: http.host not set in ${CONF_FILE}"
fi

log "set http.host to ${BIND_ADDR} in ${CONF_FILE}"
log "the new binding takes effect after the container is restarted"
log "done"
exit 0
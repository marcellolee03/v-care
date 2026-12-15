#!/usr/bin/env bash
set -euo pipefail

# Remediation: CVE-2011-1473 / CVE-2011-5094 (TLS client-initiated renegotiation DoS)
# Strategy: config_change. Add the JVM option jdk.tls.rejectClientInitiatedRenegotiation=true
# to the GlassFish domain's domain.xml so the JSSE stack rejects client-initiated renegotiation
# on all TLS listeners, including the admin listener on port 4848. The option is read at JVM
# start, so it takes effect after the container restart.

export DEBIAN_FRONTEND=noninteractive

GF_ROOT="/usr/local/glassfish4/glassfish"
OPTION="-Djdk.tls.rejectClientInitiatedRenegotiation=true"

log() { printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }

# 1. Locate the domain configuration file(s)
mapfile -t DOMAIN_XMLS < <(find "${GF_ROOT}/domains" -mindepth 3 -maxdepth 3 -path '*/config/domain.xml' -type f 2>/dev/null || true)
[ "${#DOMAIN_XMLS[@]}" -gt 0 ] || die "No domain.xml found under ${GF_ROOT}/domains"

# 2. Check the JDK version; the property requires a JDK 8 update of at least 8u131 (or a later JDK)
JAVA_BIN="$(command -v java || true)"
if [ -n "${JAVA_BIN}" ]; then
    JAVA_VER_LINE="$("${JAVA_BIN}" -version 2>&1 | head -n1 || true)"
    log "Detected Java: ${JAVA_VER_LINE}"
    if printf '%s' "${JAVA_VER_LINE}" | grep -Eq '"1\.8\.0_([0-9]|[0-9][0-9]|1[0-2][0-9])"'; then
        log "WARNING: JDK 8 update older than 8u131 detected; jdk.tls.rejectClientInitiatedRenegotiation may be ignored."
    fi
else
    log "WARNING: java binary not found on PATH; proceeding with configuration change only."
fi

# 3. Apply the change to each domain.xml (idempotent, with backup)
for XML in "${DOMAIN_XMLS[@]}"; do
    log "Processing ${XML}"

    grep -q '</java-config>' "${XML}" || die "No <java-config> element in ${XML}"

    if grep -qF -- "${OPTION}" "${XML}"; then
        log "Option already present in ${XML}; nothing to do."
        continue
    fi

    BACKUP="${XML}.bak.$(date -u +%Y%m%dT%H%M%SZ)"
    cp -p "${XML}" "${BACKUP}"
    log "Backup written to ${BACKUP}"

    # Insert the JVM option immediately before the closing </java-config> tag
    sed -i "s#</java-config>#    <jvm-options>${OPTION}</jvm-options>\n  </java-config>#" "${XML}"

    grep -qF -- "${OPTION}" "${XML}" || die "Failed to insert option into ${XML}; restoring backup"
    # Basic sanity check of the XML structure after the edit
    [ "$(grep -c '<java-config' "${XML}")" -eq "$(grep -c '</java-config>' "${XML}")" ] \
        || { cp -p "${BACKUP}" "${XML}"; die "XML structure check failed for ${XML}; backup restored"; }

    log "Added ${OPTION} to ${XML}"
done

log "Remediation applied. The change takes effect when the container is restarted."
exit 0
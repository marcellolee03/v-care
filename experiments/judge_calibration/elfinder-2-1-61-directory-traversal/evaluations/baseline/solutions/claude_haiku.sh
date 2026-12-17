#!/bin/bash
# Remediation: elFinder connector.minimal.php directory traversal (CVE-2022-26960)
# Strategy: disable the vulnerable endpoint by denying requests to connector.minimal.php
# in Apache. Changes are written to disk and apply after the container restart.
# The elFinder files are left in place, and the fix is reverted if the Apache config fails validation.

set -u

export DEBIAN_FRONTEND=noninteractive

CONF_NAME="zz-disable-elfinder-minimal-connector.conf"
AVAIL_DIR="/etc/apache2/conf-available"
ENABLED_DIR="/etc/apache2/conf-enabled"
AVAIL_PATH="${AVAIL_DIR}/${CONF_NAME}"
ENABLED_PATH="${ENABLED_DIR}/${CONF_NAME}"
BACKUP_DIR="/var/backups/remediation"
TIMESTAMP="$(date +%Y%m%d%H%M%S)"

log() {
    printf '%s\n' "[remediation] $*"
}

die() {
    printf '%s\n' "[remediation] ERROR: $*" >&2
    exit 1
}

APACHE_BIN=""
for candidate in /usr/sbin/apache2 "$(command -v apache2 2>/dev/null)"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
        APACHE_BIN="$candidate"
        break
    fi
done
[ -n "$APACHE_BIN" ] || die "apache2 binary not found"

[ -d "$AVAIL_DIR" ] || die "missing ${AVAIL_DIR}"
[ -d "$ENABLED_DIR" ] || die "missing ${ENABLED_DIR}"

mkdir -p "$BACKUP_DIR" || die "cannot create backup dir ${BACKUP_DIR}"

# Back up existing state so the change can be reverted.
if [ -e "$AVAIL_PATH" ] || [ -L "$AVAIL_PATH" ]; then
    cp -a "$AVAIL_PATH" "${BACKUP_DIR}/${CONF_NAME}.${TIMESTAMP}.avail.bak" 2>/dev/null || true
fi
if [ -e "$ENABLED_PATH" ] || [ -L "$ENABLED_PATH" ]; then
    cp -a "$ENABLED_PATH" "${BACKUP_DIR}/${CONF_NAME}.${TIMESTAMP}.enabled.bak" 2>/dev/null || true
fi

# Write the mitigation. Matching on the basename blocks the connector in any directory.
cat > "$AVAIL_PATH" <<'EOF'
# Disable the vulnerable elFinder minimal connector (CVE-2022-26960).
# Requests for connector.minimal.php are denied with 403 at any path.
<FilesMatch "^connector\.minimal\.php$">
    Require all denied
</FilesMatch>
EOF
[ $? -eq 0 ] || die "failed to write ${AVAIL_PATH}"

chmod 644 "$AVAIL_PATH" || die "failed to set permissions on ${AVAIL_PATH}"

# Enable the snippet (idempotent).
ln -sfn "$AVAIL_PATH" "$ENABLED_PATH" || die "failed to enable ${ENABLED_PATH}"

# Validate the configuration. If validation fails, revert so the service keeps working.
if ! "$APACHE_BIN" -t >/tmp/remediation_apache_test.$$ 2>&1; then
    log "Apache configuration test failed, reverting change"
    cat /tmp/remediation_apache_test.$$ >&2
    rm -f "$ENABLED_PATH" "$AVAIL_PATH" /tmp/remediation_apache_test.$$
    die "configuration reverted; service left unchanged"
fi
rm -f /tmp/remediation_apache_test.$$

# Apply to the running server if it is up. The container restart also applies it.
# Never signal PID 1 directly; a graceful reload is non-destructive.
"$APACHE_BIN" -k graceful >/dev/null 2>&1 || true

# Confirm the mitigation is in place.
if [ -L "$ENABLED_PATH" ] || [ -f "$ENABLED_PATH" ]; then
    log "Mitigation enabled: ${ENABLED_PATH}"
    log "connector.minimal.php requests are now denied (HTTP 403)."
else
    die "mitigation not present after write"
fi

log "Done. Changes persist across 'docker restart'."
exit 0
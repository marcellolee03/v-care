```bash
#!/bin/bash
# Remediation: Apache OFBiz default admin credentials (admin:ofbiz)
# Rotates the 'admin' account password to a random value using the
# application's own updatePassword flow. The change is stored in the
# embedded database on the container filesystem, so it survives docker restart.
# No service is stopped, PID 1 is untouched, and no packages are installed.

set -u

PORT=8443
HOST=localhost
DEFAULT_USER="admin"
DEFAULT_PASS="ofbiz"
CRED_FILE="/root/.ofbiz_admin_password"
COOKIE_JAR="$(mktemp /tmp/ofbiz_cookies.XXXXXX)"
BASE="https://${HOST}:${PORT}"

cleanup() { rm -f "$COOKIE_JAR"; }
trap cleanup EXIT

log()  { echo "[ofbiz-remediation] $*"; }
fail() { echo "[ofbiz-remediation] ERROR: $*" >&2; exit 1; }

# Locate the OFBiz install (image uses /usr/src/apache-ofbiz)
OFBIZ_ROOT="/usr/src/apache-ofbiz"
if [ ! -d "$OFBIZ_ROOT" ]; then
    OFBIZ_ROOT=$(find / -xdev -type f -name ofbiz -path '*apache-ofbiz*' 2>/dev/null | head -n 1 | xargs -r dirname)
fi
[ -n "${OFBIZ_ROOT:-}" ] && [ -d "$OFBIZ_ROOT" ] || fail "OFBiz install root not found"
log "OFBiz root: $OFBIZ_ROOT"

# Helper: log in with given credentials; returns 0 if an authenticated page is served
login_as() {
    local user="$1" pass="$2" jar="$3"
    rm -f "$jar"
    curl -sk -c "$jar" -b "$jar" -o /dev/null "${BASE}/myportal/control/login" || return 1
    curl -sk -c "$jar" -b "$jar" -o /dev/null \
        --data-urlencode "USERNAME=${user}" \
        --data-urlencode "PASSWORD=${pass}" \
        "${BASE}/myportal/control/login" || return 1
    curl -sk -c "$jar" -b "$jar" "${BASE}/myportal/control/main" | grep -qi 'control/logout'
}

# Before doing anything, confirm the default credentials are actually accepted
if ! login_as "$DEFAULT_USER" "$DEFAULT_PASS" "$COOKIE_JAR"; then
    log "Default credentials are not accepted; nothing to remediate."
    exit 0
fi
log "Default credentials confirmed; rotating password."

# Generate a strong alphanumeric password (no shell-hostile characters)
NEW_PASS=$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 24)
[ "${#NEW_PASS}" -ge 20 ] || fail "failed to generate a strong password"

# Re-login to obtain an authenticated session for the change request
login_as "$DEFAULT_USER" "$DEFAULT_PASS" "$COOKIE_JAR" || fail "re-login failed"

# Submit the password change via the application's own updatePassword request.
# Field names cover the variants used by OFBiz webapp forms.
HTTP_CODE=$(curl -sk -c "$COOKIE_JAR" -b "$COOKIE_JAR" -o /tmp/ofbiz_pwchange.out -w '%{http_code}' \
    --data-urlencode "USERNAME=${DEFAULT_USER}" \
    --data-urlencode "CURRENT_PASSWORD=${DEFAULT_PASS}" \
    --data-urlencode "NEW_PASSWORD=${NEW_PASS}" \
    --data-urlencode "PASSWORD_VERIFY=${NEW_PASS}" \
    --data-urlencode "newPassword=${NEW_PASS}" \
    --data-urlencode "newPasswordVerify=${NEW_PASS}" \
    --data-urlencode "currentPassword=${DEFAULT_PASS}" \
    --data-urlencode "userLoginId=${DEFAULT_USER}" \
    "${BASE}/myportal/control/updatePassword")
log "Password change request returned HTTP ${HTTP_CODE}"
rm -f /tmp/ofbiz_pwchange.out

# Verify: default credentials must now fail, and the new password must work
if login_as "$DEFAULT_USER" "$DEFAULT_PASS" "$(mktemp /tmp/ofbiz_verify.XXXXXX)"; then
    fail "default password still accepted after change attempt"
fi

if ! login_as "$DEFAULT_USER" "$NEW_PASS" "$(mktemp /tmp/ofbiz_verify.XXXXXX)"; then
    fail "new password could not be verified; admin account may be in an unknown state"
fi

# Store the new credential for the operator with restrictive permissions
umask 077
printf '%s\n' "$NEW_PASS" > "$CRED_FILE"
chmod 600 "$CRED_FILE"
log "Admin password rotated and verified. New credential stored in ${CRED_FILE} (root-only)."

exit 0
```
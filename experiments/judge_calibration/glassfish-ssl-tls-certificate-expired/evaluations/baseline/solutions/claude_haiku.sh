#!/bin/bash
# Remediation: SSL/TLS certificate expired on GlassFish admin listener (port 4848).
# Strategy: patch the keystore in place by regenerating expired private-key entries
# with a new validity period. Same alias, DN and default passwords are kept, so the
# domain configuration (domain.xml) needs no changes.

set -euo pipefail

CONFIG_DIR="/usr/local/glassfish4/glassfish/domains/domain1/config"
KEYSTORE="${CONFIG_DIR}/keystore.jks"
STOREPASS="${GF_KEYSTORE_PASS:-changeit}"
KEYPASS="${GF_KEY_PASS:-changeit}"
STORETYPE="JKS"
VALIDITY_DAYS=3650
DNAME="CN=localhost,OU=GlassFish,O=Oracle Corporation,L=Santa Clara,ST=California,C=US"
SAN="dns:localhost,ip:127.0.0.1"

log() { echo "[remediate] $*"; }
die() { echo "[remediate] ERROR: $*" >&2; exit 1; }

# Locate keytool: prefer the bundled JDK, fall back to PATH.
KEYTOOL=""
for candidate in /usr/local/openjdk-8/bin/keytool "$(command -v keytool 2>/dev/null || true)"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
        KEYTOOL="$candidate"
        break
    fi
done
[ -n "$KEYTOOL" ] || die "keytool not found"

command -v openssl >/dev/null 2>&1 || die "openssl not found"
[ -f "$KEYSTORE" ] || die "keystore not found: $KEYSTORE"

# Verify the store password before changing anything.
"$KEYTOOL" -list -keystore "$KEYSTORE" -storetype "$STORETYPE" -storepass "$STOREPASS" >/dev/null 2>&1 \
    || die "cannot open keystore with the expected password (set GF_KEYSTORE_PASS)"

# Back up keystore with metadata (owner, mode, timestamps).
BACKUP="${KEYSTORE}.bak.$(date +%Y%m%d%H%M%S)"
cp -p "$KEYSTORE" "$BACKUP"
log "backup written to $BACKUP"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

# Collect private-key aliases (only those can be used for TLS listeners).
ALIASES=$("$KEYTOOL" -list -keystore "$KEYSTORE" -storetype "$STORETYPE" -storepass "$STORETYPE" >/dev/null 2>&1; \
          "$KEYTOOL" -list -keystore "$KEYSTORE" -storetype "$STORETYPE" -storepass "$STOREPASS" 2>/dev/null \
          | grep -i "PrivateKeyEntry" | cut -d',' -f1 | tr -d ' ' || true)

[ -n "$ALIASES" ] || die "no private key entries found in keystore"

REPLACED=0
while IFS= read -r alias; do
    [ -n "$alias" ] || continue

    PEM="$WORKDIR/${alias}.pem"
    "$KEYTOOL" -exportcert -rfc -alias "$alias" -keystore "$KEYSTORE" \
        -storetype "$STORETYPE" -storepass "$STOREPASS" > "$PEM" 2>/dev/null \
        || die "failed to export certificate for alias '$alias'"

    if openssl x509 -in "$PEM" -noout -checkend 0 >/dev/null 2>&1; then
        log "alias '$alias' is still valid, leaving unchanged"
        continue
    fi

    log "alias '$alias' is expired, regenerating"
    "$KEYTOOL" -delete -alias "$alias" -keystore "$KEYSTORE" \
        -storetype "$STORETYPE" -storepass "$STOREPASS" >/dev/null

    "$KEYTOOL" -genkeypair \
        -alias "$alias" \
        -keyalg RSA -keysize 2048 \
        -sigalg SHA256withRSA \
        -validity "$VALIDITY_DAYS" \
        -dname "$DNAME" \
        -ext "SAN=${SAN}" \
        -keystore "$KEYSTORE" -storetype "$STORETYPE" \
        -storepass "$STOREPASS" -keypass "$KEYPASS" \
        -noprompt >/dev/null

    REPLACED=$((REPLACED + 1))
    log "alias '$alias' regenerated, valid for ${VALIDITY_DAYS} days"
done <<< "$ALIASES"

if [ "$REPLACED" -eq 0 ]; then
    log "no expired certificates found; nothing changed"
    exit 0
fi

# Verify the new keystore is readable and the replaced certificates are valid.
"$KEYTOOL" -list -keystore "$KEYSTORE" -storetype "$STORETYPE" -storepass "$STOREPASS" >/dev/null 2>&1 \
    || die "keystore unreadable after modification; restore from $BACKUP"

while IFS= read -r alias; do
    [ -n "$alias" ] || continue
    PEM="$WORKDIR/verify_${alias}.pem"
    "$KEYTOOL" -exportcert -rfc -alias "$alias" -keystore "$KEYSTORE" \
        -storetype "$STORETYPE" -storepass "$STOREPASS" > "$PEM" 2>/dev/null \
        || die "verification export failed for '$alias'"
    openssl x509 -in "$PEM" -noout -checkend 0 >/dev/null 2>&1 \
        || die "alias '$alias' still expired after remediation"
done <<< "$ALIASES"

log "remediation complete: $REPLACED certificate(s) renewed; container restart required to apply"
exit 0
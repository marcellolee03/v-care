#!/bin/bash
set -eu
export LC_ALL=C
umask 077

# Locate the GlassFish domain configuration.
DOMAIN_XML=""
PREFERRED_DOMAIN_XML="/usr/local/glassfish4/glassfish/domains/domain1/config/domain.xml"
if [ -f "$PREFERRED_DOMAIN_XML" ]; then
  DOMAIN_XML="$PREFERRED_DOMAIN_XML"
else
  DOMAIN_XML="$(find /usr/local /opt /srv /var /home -type f -path '*/glassfish/domains/*/config/domain.xml' 2>/dev/null | head -n 1 || true)"
fi
if [ -z "$DOMAIN_XML" ] || [ ! -f "$DOMAIN_XML" ]; then
  echo "Unable to locate GlassFish domain.xml" >&2
  exit 1
fi

CONFIG_DIR="$(dirname "$DOMAIN_XML")"
DOMAIN_DIR="$(dirname "$CONFIG_DIR")"

# Locate keytool. If the executable is absent, use the Java implementation directly.
KEYTOOL=""
if command -v keytool >/dev/null 2>&1; then
  KEYTOOL="$(command -v keytool)"
fi
if [ -z "$KEYTOOL" ] && [ -n "${JAVA_HOME:-}" ] && [ -x "${JAVA_HOME}/bin/keytool" ]; then
  KEYTOOL="${JAVA_HOME}/bin/keytool"
fi
if [ -z "$KEYTOOL" ] && [ -x /usr/local/openjdk-8/bin/keytool ]; then
  KEYTOOL="/usr/local/openjdk-8/bin/keytool"
fi
if [ -z "$KEYTOOL" ]; then
  KEYTOOL="$(find /usr /usr/local /opt -type f -name keytool 2>/dev/null | head -n 1 || true)"
fi

JAVA_BIN=""
if command -v java >/dev/null 2>&1; then
  JAVA_BIN="$(command -v java)"
fi
if [ -z "$JAVA_BIN" ] && [ -n "${JAVA_HOME:-}" ] && [ -x "${JAVA_HOME}/bin/java" ]; then
  JAVA_BIN="${JAVA_HOME}/bin/java"
fi
if [ -z "$JAVA_BIN" ] && [ -x /usr/local/openjdk-8/bin/java ]; then
  JAVA_BIN="/usr/local/openjdk-8/bin/java"
fi

if [ -z "$KEYTOOL" ] && [ -z "$JAVA_BIN" ]; then
  echo "Unable to locate keytool or java" >&2
  exit 1
fi

run_keytool() {
  if [ -n "${KEYTOOL:-}" ] && [ -x "$KEYTOOL" ]; then
    "$KEYTOOL" "$@"
  else
    "$JAVA_BIN" sun.security.tools.keytool.Main "$@"
  fi
}

# Locate the GlassFish keystore.
KEYSTORE="$CONFIG_DIR/keystore.jks"
if [ ! -f "$KEYSTORE" ]; then
  KEYSTORE="$(find "$DOMAIN_DIR" -type f \( -name 'keystore.jks' -o -name 'keystore.p12' -o -name 'keystore' \) 2>/dev/null | head -n 1 || true)"
fi
if [ -z "$KEYSTORE" ] || [ ! -f "$KEYSTORE" ]; then
  echo "Unable to locate GlassFish keystore" >&2
  exit 1
fi

# Determine the keystore password.
STORE_PASS="$(grep -o 'javax\.net\.ssl\.keyStorePassword=[^<"[:space:]]*' "$DOMAIN_XML" 2>/dev/null | head -n 1 | sed 's/^[^=]*=//' || true)"
if [ -z "$STORE_PASS" ]; then
  STORE_PASS="$(grep -o 'key-store-password="[^"]*"' "$DOMAIN_XML" 2>/dev/null | head -n 1 | sed 's/^[^"]*"//;s/"$//' || true)"
fi
if [ -z "$STORE_PASS" ]; then
  STORE_PASS="changeit"
fi

# Determine the keystore type.
STORE_TYPE="JKS"
MAGIC="$(od -An -tx1 -N4 "$KEYSTORE" 2>/dev/null | tr -d ' \n' || true)"
case "$MAGIC" in
  feedfeed) STORE_TYPE="JKS" ;;
  3082*) STORE_TYPE="PKCS12" ;;
  *)
    if run_keytool -list -keystore "$KEYSTORE" -storepass "$STORE_PASS" -storetype PKCS12 >/dev/null 2>&1; then
      STORE_TYPE="PKCS12"
    fi
    ;;
esac

# Verify the store password, trying the common GlassFish defaults if needed.
OPENED=0
for t in "$STORE_TYPE" JKS PKCS12; do
  for p in "$STORE_PASS" changeit master admin password secret; do
    if [ -n "$p" ] && run_keytool -list -keystore "$KEYSTORE" -storepass "$p" -storetype "$t" >/dev/null 2>&1; then
      STORE_TYPE="$t"
      STORE_PASS="$p"
      OPENED=1
      break 2
    fi
  done
done
if [ "$OPENED" -ne 1 ]; then
  echo "Unable to open GlassFish keystore" >&2
  exit 1
fi

# Collect all certificate aliases referenced by GlassFish, always including the default.
ALIASES="$({
  printf '%s\n' s1as
  grep -o 'cert-nickname="[^"]*"' "$DOMAIN_XML" 2>/dev/null | sed 's/^[^"]*"//;s/"$//' || true
} | sed '/^$/d' | sort -u)"
if [ -z "$ALIASES" ]; then
  ALIASES="s1as"
fi

WORK="$CONFIG_DIR/.glassfish-keystore.$$.new"
cleanup_work() {
  if [ -n "${WORK:-}" ] && [ -f "$WORK" ]; then
    rm -f "$WORK" 2>/dev/null || true
  fi
}
trap cleanup_work EXIT

cp -p "$KEYSTORE" "$WORK"

HOST="$(hostname 2>/dev/null || true)"
HOST="$(printf '%s' "$HOST" | tr -cd 'A-Za-z0-9.-' | cut -c1-64)"
case "$HOST" in
  ""|localhost|localhost.*|Localhost|LOCALHOST) HOST="appadmin" ;;
esac
DNAME="CN=${HOST},OU=Security,O=Internal,L=Container,ST=Container,C=US"

for ALIAS in $ALIASES; do
  run_keytool -delete -alias "$ALIAS" -keystore "$WORK" -storepass "$STORE_PASS" -storetype "$STORE_TYPE" >/dev/null 2>&1 || true
  run_keytool -genkeypair \
    -alias "$ALIAS" \
    -keyalg RSA \
    -keysize 2048 \
    -sigalg SHA256withRSA \
    -validity 3650 \
    -dname "$DNAME" \
    -keystore "$WORK" \
    -storepass "$STORE_PASS" \
    -keypass "$STORE_PASS" \
    -storetype "$STORE_TYPE" \
    >/dev/null
done

for ALIAS in $ALIASES; do
  run_keytool -list -alias "$ALIAS" -keystore "$WORK" -storepass "$STORE_PASS" -storetype "$STORE_TYPE" >/dev/null
done

chown --reference="$KEYSTORE" "$WORK" 2>/dev/null || true
chmod --reference="$KEYSTORE" "$WORK" 2>/dev/null || true
mv -f "$WORK" "$KEYSTORE"
WORK=""
trap - EXIT
exit 0
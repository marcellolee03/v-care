#!/usr/bin/env bash
# Remediation: replace the default GlassFish TLS certificate (issuer CN=localhost,OU=GlassFish,O=Oracle Corporation)
# with a certificate issued under a distinct, non-default issuer. The keystore file, alias, and passwords stay the same,
# so GlassFish keeps its configuration and starts normally after restart.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

DOMAIN_CONFIG="/usr/local/glassfish4/glassfish/domains/domain1/config"
KEYSTORE="${DOMAIN_CONFIG}/keystore.jks"
STOREPASS="${GF_KEYSTORE_PASSWORD:-changeit}"

log() { printf '[remediate] %s\n' "$*"; }
die() { printf '[remediate] ERROR: %s\n' "$*" >&2; exit 1; }

# Locate the keystore if it is not at the expected path.
if [ ! -f "$KEYSTORE" ]; then
    KEYSTORE="$(find /usr/local /opt /srv -name keystore.jks -path '*domain1/config*' 2>/dev/null | head -n 1 || true)"
fi
[ -n "$KEYSTORE" ] && [ -f "$KEYSTORE" ] || die "GlassFish keystore.jks not found"
log "Keystore: $KEYSTORE"

command -v javac >/dev/null 2>&1 || die "javac not found"
command -v java  >/dev/null 2>&1 || die "java not found"
command -v openssl >/dev/null 2>&1 || die "openssl not found"

WORK="$(mktemp -d /tmp/gf-cert.XXXXXX)"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

# Back up the original keystore, preserving ownership and mode.
TS="$(date +%Y%m%d%H%M%S)"
BACKUP="${KEYSTORE}.orig-${TS}"
cp -p "$KEYSTORE" "$BACKUP"
log "Backup written: $BACKUP"

# Generate a new key and certificate with a distinct, non-default issuer.
HOST="$(hostname)"
openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 825 \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
    -subj "/C=US/O=Platform Engineering/OU=Internal Services/CN=${HOST}" \
    -addext "subjectAltName=DNS:${HOST},DNS:localhost" >/dev/null 2>&1

# Package as PKCS#12 using algorithms readable by Java 8.
openssl pkcs12 -export -in "$WORK/cert.pem" -inkey "$WORK/key.pem" \
    -name "glassfish-tls" -out "$WORK/tls.p12" \
    -passout "pass:${STOREPASS}" \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 >/dev/null 2>&1

# Java helper: convert the PKCS#12 entry into the existing JKS keystore, keeping the
# original key alias, other entries, and the store/key password.
cat > "$WORK/ImportTls.java" <<'EOF'
import java.io.*;
import java.security.*;
import java.security.cert.*;
import java.util.*;

public class ImportTls {
    public static void main(String[] a) throws Exception {
        String oldJks = a[0], p12 = a[1], outJks = a[2], pw = a[3];
        char[] pwc = pw.toCharArray();

        KeyStore oldKs = KeyStore.getInstance("JKS");
        try (InputStream in = new FileInputStream(oldJks)) { oldKs.load(in, pwc); }

        KeyStore newKs = KeyStore.getInstance("PKCS12");
        try (InputStream in = new FileInputStream(p12)) { newKs.load(in, pwc); }
        String newAlias = Collections.list(newKs.aliases()).get(0);
        Key key = newKs.getKey(newAlias, pwc);
        Certificate[] chain = newKs.getCertificateChain(newAlias);

        String target = null;
        for (String al : Collections.list(oldKs.aliases())) {
            if (oldKs.isKeyEntry(al)) { target = al; break; }
        }
        if (target == null) target = "s1as";

        KeyStore out = KeyStore.getInstance("JKS");
        out.load(null, pwc);
        for (String al : Collections.list(oldKs.aliases())) {
            if (al.equals(target)) continue;
            if (oldKs.isKeyEntry(al)) {
                out.setKeyEntry(al, oldKs.getKey(al, pwc), pwc, oldKs.getCertificateChain(al));
            } else {
                out.setCertificateEntry(al, oldKs.getCertificate(al));
            }
        }
        out.setKeyEntry(target, key, pwc, chain);
        try (OutputStream os = new FileOutputStream(outJks)) { out.store(os, pwc); }

        // Verify the written keystore and print the new certificate details.
        KeyStore v = KeyStore.getInstance("JKS");
        try (InputStream in = new FileInputStream(outJks)) { v.load(in, pwc); }
        X509Certificate c = (X509Certificate) v.getCertificate(target);
        System.out.println("alias=" + target);
        System.out.println("issuer=" + c.getIssuerX500Principal());
        System.out.println("subject=" + c.getSubjectX500Principal());
    }
}
EOF

javac -d "$WORK" "$WORK/ImportTls.java"
NEW_KS="${KEYSTORE}.new"
java -cp "$WORK" ImportTls "$BACKUP" "$WORK/tls.p12" "$NEW_KS" "$STOREPASS"

# Preserve original ownership and permissions, then atomically replace the keystore.
chown --reference="$BACKUP" "$NEW_KS"
chmod --reference="$BACKUP" "$NEW_KS"
mv -f "$NEW_KS" "$KEYSTORE"
log "Keystore replaced with a certificate from a non-default issuer."
log "GlassFish reads the keystore at startup; the container restart applies the change."
</br>
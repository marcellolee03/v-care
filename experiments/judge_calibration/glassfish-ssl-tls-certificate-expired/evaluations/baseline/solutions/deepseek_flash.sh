#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
export PATH="/usr/local/openjdk-8/bin:/usr/local/glassfish4/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
umask 077

log() { printf '[cert-remediation] %s\n' "$*"; }
die() { printf '[cert-remediation] ERROR: %s\n' "$*" >&2; exit 1; }

WORK_DIR="/tmp/glassfish-cert-remediation.$$"
rm -rf "$WORK_DIR" 2>/dev/null || true
mkdir -p "$WORK_DIR"
TMP_KS=""
cleanup() {
    if [ -n "${TMP_KS:-}" ]; then
        rm -f "$TMP_KS" 2>/dev/null || true
    fi
    rm -rf "$WORK_DIR" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

# Locate the JDK/keytool used by the installed GlassFish instance.
JAVA_BIN=""
if command -v java >/dev/null 2>&1; then
    JAVA_BIN="$(command -v java)"
else
    for candidate in /usr/local/openjdk-8/bin/java /usr/lib/jvm/*/bin/java; do
        if [ -x "$candidate" ]; then
            JAVA_BIN="$candidate"
            break
        fi
    done
fi

KEYTOOL_CMD=()
if command -v keytool >/dev/null 2>&1; then
    KEYTOOL_CMD=( "$(command -v keytool)" )
else
    for candidate in /usr/local/openjdk-8/bin/keytool /usr/lib/jvm/*/bin/keytool /usr/local/bin/keytool; do
        if [ -x "$candidate" ]; then
            KEYTOOL_CMD=( "$candidate" )
            break
        fi
    done
fi

if [ ${#KEYTOOL_CMD[@]} -eq 0 ] && [ -n "$JAVA_BIN" ]; then
    for tools_jar in /usr/local/openjdk-8/lib/tools.jar /usr/lib/jvm/*/lib/tools.jar; do
        if [ -f "$tools_jar" ]; then
            KEYTOOL_CMD=( "$JAVA_BIN" -cp "$tools_jar" sun.security.tools.keytool.Main )
            break
        fi
    done
fi

[ ${#KEYTOOL_CMD[@]} -gt 0 ] || die "keytool not found"
run_keytool() { "${KEYTOOL_CMD[@]}" "$@"; }

# Locate the GlassFish domain configuration.
DOMAIN_XML=""
for base in /usr/local/glassfish4 /usr/local/glassfish /opt/glassfish4 /opt/glassfish; do
    [ -d "$base" ] || continue
    for candidate in "$base"/glassfish/domains/*/config/domain.xml; do
        if [ -f "$candidate" ]; then
            DOMAIN_XML="$candidate"
            break 2
        fi
    done
done

if [ -z "$DOMAIN_XML" ]; then
    DOMAIN_XML="$(find /usr/local /opt -type f -path '*/glassfish/domains/*/config/domain.xml' -print -quit 2>/dev/null || true)"
fi

[ -n "$DOMAIN_XML" ] || die "GlassFish domain.xml not found"

if command -v readlink >/dev/null 2>&1; then
    resolved="$(readlink -f "$DOMAIN_XML" 2>/dev/null || true)"
    [ -n "$resolved" ] && DOMAIN_XML="$resolved"
fi

DOMAIN_CONFIG_DIR="$(dirname "$DOMAIN_XML")"
DOMAIN_ROOT="$(dirname "$DOMAIN_CONFIG_DIR")"
GF_HOME="${DOMAIN_XML%%/glassfish/domains/*}"
if [ "$GF_HOME" = "$DOMAIN_XML" ]; then
    GF_HOME="$(dirname "$(dirname "$(dirname "$DOMAIN_CONFIG_DIR")")")"
fi

xml_property_value() {
    local name="$1"
    local file="$2"
    perl -0777 -e '
        my ($name, $file) = @ARGV;
        open my $fh, "<", $file or exit 1;
        local $/;
        my $text = <$fh>;
        while ($text =~ /<property\b[^>]*>/g) {
            my $tag = $&;
            next unless $tag =~ /\bname\s*=\s*"\Q$name\E"/;
            if ($tag =~ /\bvalue\s*=\s*"([^"]*)"/) {
                print $1;
                exit 0;
            }
        }
    ' "$name" "$file" 2>/dev/null || true
}

xml_jvm_value() {
    local key="$1"
    local file="$2"
    perl -0777 -e '
        my ($key, $file) = @ARGV;
        open my $fh, "<", $file or exit 1;
        local $/;
        my $text = <$fh>;
        while ($text =~ /<jvm-options\b[^>]*>(.*?)<\/jvm-options>/sg) {
            my $option = $1;
            if ($option =~ /-D\Q$key\E=([^<\s]+)/) {
                print $1;
                exit 0;
            }
        }
    ' "$key" "$file" 2>/dev/null || true
}

xml_first_attr() {
    local attr="$1"
    local file="$2"
    perl -0777 -e '
        my ($attr, $file) = @ARGV;
        open my $fh, "<", $file or exit 1;
        local $/;
        my $text = <$fh>;
        if ($text =~ /\b\Q$attr\E\s*=\s*"([^"]*)"/) {
            print $1;
            exit 0;
        }
    ' "$attr" "$file" 2>/dev/null || true
}

resolve_config_path() {
    local value="$1"
    local domain_name
    domain_name="$(basename "$DOMAIN_ROOT")"
    value="${value//'${com.sun.aas.instanceRoot}'/$DOMAIN_ROOT}"
    value="${value//'${com.sun.aas.installRoot}'/$GF_HOME}"
    value="${value//'${com.sun.aas.domainName}'/$domain_name}"
    case "$value" in
        /*) printf '%s\n' "$value" ;;
        *)  printf '%s\n' "$DOMAIN_ROOT/$value" ;;
    esac
}

candidates=()
add_candidate() {
    local path="$1"
    [ -n "$path" ] || return 0
    path="$(resolve_config_path "$path")"
    [ -f "$path" ] || return 0
    local existing
    for existing in "${candidates[@]}"; do
        [ "$existing" = "$path" ] && return 0
    done
    candidates+=("$path")
}

KS_PROP_VALUE="$(xml_property_value keystore "$DOMAIN_XML" || true)"
KS_PROP_PATH=""
if [ -n "$KS_PROP_VALUE" ]; then
    KS_PROP_PATH="$(resolve_config_path "$KS_PROP_VALUE")"
    add_candidate "$KS_PROP_VALUE"
fi
add_candidate "$DOMAIN_CONFIG_DIR/keystore.jks"
add_candidate "$DOMAIN_CONFIG_DIR/keystore.p12"
add_candidate "$DOMAIN_CONFIG_DIR/keystore"

pw_candidates=()
add_pw() {
    local password="$1"
    [ -n "$password" ] || return 0
    case "$password" in
        *'${'*) return 0 ;;
    esac
    local existing
    for existing in "${pw_candidates[@]}"; do
        [ "$existing" = "$password" ] && return 0
    done
    pw_candidates+=("$password")
}

add_pw "$(xml_property_value keystore-password "$DOMAIN_XML" || true)"
add_pw "$(xml_jvm_value javax.net.ssl.keyStorePassword "$DOMAIN_XML" || true)"
add_pw "$(xml_jvm_value com.sun.enterprise.security.ssl.keystorePassword "$DOMAIN_XML" || true)"
add_pw "changeit"
add_pw "changeme"
add_pw "adminadmin"
add_pw "glassfish"
add_pw "secret"

CONFIG_ALIAS="$(xml_first_attr cert-nickname "$DOMAIN_XML" || true)"
OLD_SHA1="1ff8eff1b17dc744191e213a31029aa75982a63c"

list_private_aliases_for() {
    local ks="$1"
    local password="$2"
    local store_type="$3"
    local args=(-list -v -keystore "$ks" -storepass "$password")
    [ -n "$store_type" ] && args+=(-storetype "$store_type")
    run_keytool "${args[@]}" 2>/dev/null | awk '
        /^Alias name:[[:space:]]*/ {
            alias_name = $0
            sub(/^Alias name:[[:space:]]*/, "", alias_name)
        }
        /^Entry type:[[:space:]]*PrivateKeyEntry/ {
            print alias_name
        }
    '
}

cert_sha1_for_alias() {
    local ks="$1"
    local password="$2"
    local store_type="$3"
    local alias_name="$4"
    local cert_file="$WORK_DIR/check-cert.pem"
    local args=(-exportcert -rfc -alias "$alias_name" -keystore "$ks" -storepass "$password" -file "$cert_file")
    [ -n "$store_type" ] && args+=(-storetype "$store_type")

    rm -f "$cert_file"
    run_keytool "${args[@]}" >/dev/null 2>&1 || return 1

    local fingerprint
    fingerprint="$(openssl x509 -in "$cert_file" -noout -fingerprint -sha1 2>/dev/null \
        | sed -n 's/^.*=//p' \
        | tr -d ':' \
        | tr 'A-F' 'a-f')" || true
    rm -f "$cert_file"

    [ -n "$fingerprint" ] || return 1
    printf '%s\n' "$fingerprint"
}

KS=""
PW=""
STORE_TYPE=""
ALIAS=""
FOUND_MATCH=0

FB_KS=""
FB_PW=""
FB_ST=""
FB_ALIAS=""

for ks in "${candidates[@]}"; do
    [ -f "$ks" ] || continue
    for password in "${pw_candidates[@]}"; do
        for store_type in "" "JKS" "PKCS12"; do
            list_args=(-list -keystore "$ks" -storepass "$password")
            [ -n "$store_type" ] && list_args+=(-storetype "$store_type")
            run_keytool "${list_args[@]}" >/dev/null 2>&1 || continue

            aliases="$(list_private_aliases_for "$ks" "$password" "$store_type" 2>/dev/null || true)"
            [ -n "$aliases" ] || continue

            match_alias=""
            while IFS= read -r alias_name; do
                [ -n "$alias_name" ] || continue
                fingerprint="$(cert_sha1_for_alias "$ks" "$password" "$store_type" "$alias_name" 2>/dev/null || true)"
                if [ "$fingerprint" = "$OLD_SHA1" ]; then
                    match_alias="$alias_name"
                    break
                fi
            done <<< "$aliases"

            if [ -n "$match_alias" ]; then
                KS="$ks"
                PW="$password"
                STORE_TYPE="$store_type"
                ALIAS="$match_alias"
                FOUND_MATCH=1
                break 3
            fi

            if [ -z "$FB_KS" ]; then
                FB_KS="$ks"
                FB_PW="$password"
                FB_ST="$store_type"
                if [ -n "$CONFIG_ALIAS" ]; then
                    FB_ALIAS="$CONFIG_ALIAS"
                elif printf '%s\n' "$aliases" | grep -Fxq 's1as'; then
                    FB_ALIAS='s1as'
                else
                    FB_ALIAS="$(printf '%s\n' "$aliases" | sed '/^[[:space:]]*$/d' | head -n 1)"
                    [ -n "$FB_ALIAS" ] || FB_ALIAS='s1as'
                fi
            fi
        done
    done
done

CREATE_NEW=0
if [ "$FOUND_MATCH" -eq 0 ]; then
    if [ -n "$FB_KS" ]; then
        KS="$FB_KS"
        PW="$FB_PW"
        STORE_TYPE="$FB_ST"
        ALIAS="$FB_ALIAS"
    else
        CREATE_NEW=1
        if [ -n "$KS_PROP_PATH" ]; then
            KS="$KS_PROP_PATH"
        else
            KS="$DOMAIN_CONFIG_DIR/keystore.jks"
        fi
        PW="changeit"
        STORE_TYPE="JKS"
        ALIAS="${CONFIG_ALIAS:-s1as}"
        log "No existing keystore could be opened; a new keystore will be created."
    fi
fi

[ -n "$ALIAS" ] || ALIAS='s1as'

if command -v readlink >/dev/null 2>&1; then
    resolved="$(readlink -f "$KS" 2>/dev/null || true)"
    [ -n "$resolved" ] && KS="$resolved"
fi

mkdir -p "$(dirname "$KS")"

if [ "$CREATE_NEW" -eq 0 ]; then
    TMP_KS="${KS}.new.$$"
    cp -p "$KS" "$TMP_KS" || die "could not copy keystore for update"
else
    TMP_KS="$WORK_DIR/new-keystore.jks"
    rm -f "$TMP_KS"
fi

store_args=()
if [ -n "$STORE_TYPE" ]; then
    store_args=(-storetype "$STORE_TYPE")
fi

if [ "$CREATE_NEW" -eq 0 ]; then
    alias_list_args=(-list -alias "$ALIAS" -keystore "$TMP_KS" -storepass "$PW")
    [ -n "$STORE_TYPE" ] && alias_list_args+=(-storetype "$STORE_TYPE")
    if run_keytool "${alias_list_args[@]}" >/dev/null 2>&1; then
        delete_args=(-delete -alias "$ALIAS" -keystore "$TMP_KS" -storepass "$PW")
        [ -n "$STORE_TYPE" ] && delete_args+=(-storetype "$STORE_TYPE")
        run_keytool "${delete_args[@]}" >/dev/null 2>&1 || die "could not remove old certificate alias '$ALIAS'"
    fi
fi

log "Generating replacement certificate for alias '$ALIAS'."
gen_args=(
    -genkeypair
    -alias "$ALIAS"
    -keyalg RSA
    -keysize 2048
    -sigalg SHA256withRSA
    -validity 3650
    -dname "CN=localhost, OU=GlassFish, O=Oracle Corporation, L=Santa Clara, ST=California, C=US"
    -keystore "$TMP_KS"
    -storepass "$PW"
    -keypass "$PW"
)
[ -n "$STORE_TYPE" ] && gen_args+=(-storetype "$STORE_TYPE")
run_keytool "${gen_args[@]}" >/dev/null 2>&1 || die "could not generate replacement certificate"

verify_args=(-list -alias "$ALIAS" -keystore "$TMP_KS" -storepass "$PW")
[ -n "$STORE_TYPE" ] && verify_args+=(-storetype "$STORE_TYPE")
run_keytool "${verify_args[@]}" >/dev/null 2>&1 || die "replacement certificate alias not found"

cert_pem="$WORK_DIR/new-cert.pem"
export_args=(-exportcert -rfc -alias "$ALIAS" -keystore "$TMP_KS" -storepass "$PW" -file "$cert_pem")
[ -n "$STORE_TYPE" ] && export_args+=(-storetype "$STORE_TYPE")
run_keytool "${export_args[@]}" >/dev/null 2>&1 || die "could not export replacement certificate"

openssl x509 -in "$cert_pem" -noout -checkend 86400 >/dev/null 2>&1 || die "replacement certificate is not valid"

new_sha1="$(openssl x509 -in "$cert_pem" -noout -fingerprint -sha1 2>/dev/null \
    | sed -n 's/^.*=//p' \
    | tr -d ':' \
    | tr 'A-F' 'a-f')" || true
[ "$new_sha1" != "$OLD_SHA1" ] || die "replacement certificate was not changed"

BACKUP_KS=""
if [ -f "$KS" ]; then
    BACKUP_KS="${KS}.remediation-backup.$$"
    cp -p "$KS" "$BACKUP_KS" || die "could not back up existing keystore"
    chown --reference="$KS" "$TMP_KS" 2>/dev/null || true
    chmod --reference="$KS" "$TMP_KS" 2>/dev/null || true
else
    chown --reference="$DOMAIN_XML" "$TMP_KS" 2>/dev/null || true
    chmod 600 "$TMP_KS" 2>/dev/null || true
fi

mv -f "$TMP_KS" "$KS" || die "could not install replacement keystore"
TMP_KS=""

installed_args=(-list -alias "$ALIAS" -keystore "$KS" -storepass "$PW")
[ -n "$STORE_TYPE" ] && installed_args+=(-storetype "$STORE_TYPE")
if ! run_keytool "${installed_args[@]}" >/dev/null 2>&1; then
    if [ -n "$BACKUP_KS" ] && [ -f "$BACKUP_KS" ]; then
        cp -p "$BACKUP_KS" "$KS" 2>/dev/null || true
    fi
    die "installed keystore could not be verified"
fi

# If an unreadable old keystore was replaced, align its password with domain.xml.
if [ "$CREATE_NEW" -eq 1 ]; then
    cp -p "$DOMAIN_XML" "${DOMAIN_XML}.remediation-backup.$$" 2>/dev/null || true
    NEWPW="$PW" perl -0777 -pi -e '
        my $newpw = $ENV{NEWPW};
        s{<property\b[^>]*>}{
            my $tag = $&;
            if ($tag =~ /\bname\s*=\s*"keystore-password"/) {
                $tag =~ s/\bvalue\s*=\s*"[^"]*"/value="$newpw"/;
            }
            $tag
        }ge;
        s{(-Djavax\.net\.ssl\.keyStorePassword=)[^<\s]*}{$1$newpw}g;
        s{(-Dcom\.sun\.enterprise\.security\.ssl\.keystorePassword=)[^<\s]*}{$1$newpw}g;
    ' "$DOMAIN_XML" || die "could not update keystore password in domain.xml"
fi

log "Replacement certificate installed for GlassFish alias '$ALIAS'. Restart the container to activate it."
#!/bin/bash
set -u

# Elasticsearch 1.1.1 remediation: keep the vulnerable HTTP API bound to
# loopback so it is no longer reachable through Docker's published port.
# The Elasticsearch process itself is not stopped or killed.

find_es_home() {
    if [ -n "${ES_HOME:-}" ] && [ -x "${ES_HOME}/bin/elasticsearch" ]; then
        printf '%s\n' "${ES_HOME%/}"
        return
    fi

    if command -v elasticsearch >/dev/null 2>&1; then
        p="$(command -v elasticsearch)"
        p="$(readlink -f "$p" 2>/dev/null || printf '%s' "$p")"
        printf '%s\n' "$(dirname "$(dirname "$p")")"
        return
    fi

    for p in /usr/share/elasticsearch /opt/elasticsearch /usr/local/elasticsearch /elasticsearch; do
        if [ -x "$p/bin/elasticsearch" ]; then
            printf '%s\n' "$p"
            return
        fi
    done

    found="$(find /usr/share /opt /usr/local /srv -maxdepth 6 -type f -path '*/bin/elasticsearch' 2>/dev/null | head -n 1 || true)"
    if [ -n "$found" ]; then
        printf '%s\n' "$(dirname "$(dirname "$found")")"
        return
    fi

    printf '%s\n' /usr/share/elasticsearch
}

ES_HOME="$(find_es_home)"
export ES_HOME

patch_cfg() {
    cfg="$1"
    mkdir -p "$(dirname "$cfg")" 2>/dev/null || return 0

    if [ ! -e "$cfg" ]; then
        : > "$cfg" 2>/dev/null || return 0
    fi

    chattr -i "$cfg" 2>/dev/null || true
    cp -a "$cfg" "${cfg}.remediation.bak" 2>/dev/null || true

    tmp="$(mktemp 2>/dev/null || true)"
    if [ -z "$tmp" ]; then
        tmp="/tmp/es-remediation-cfg.$$"
    fi

    awk '
        /^[[:space:]]*#/ { print; next }
        /^[[:space:]]*$/ { print; next }
        {
            line=$0
            sub(/^[[:space:]]+/, "", line)
            key=line
            sub(/[[:space:]]*:.*/, "", key)
            k=tolower(key)
            if (k == "network.host" ||
                k == "network.bind_host" ||
                k == "network.publish_host" ||
                k == "http.host" ||
                k == "http.bind_host" ||
                k == "http.publish_host" ||
                k == "http.port" ||
                k == "http.enabled") {
                next
            }
            print
        }
    ' "$cfg" > "$tmp" 2>/dev/null || cp -a "$cfg" "$tmp" 2>/dev/null || true

    cat "$tmp" > "$cfg" 2>/dev/null || true
    rm -f "$tmp" 2>/dev/null || true

    cat >> "$cfg" <<'EOF'

#################### REMEDIATION ####################
# The vulnerable Elasticsearch HTTP API is no longer exposed externally.
# It remains reachable only from inside the container.
network.host: 127.0.0.1
network.bind_host: 127.0.0.1
network.publish_host: 127.0.0.1
http.host: 127.0.0.1
http.bind_host: 127.0.0.1
http.publish_host: 127.0.0.1
http.port: 9200
######################################################
EOF
}

patch_cfg "$ES_HOME/config/elasticsearch.yml"
if [ -d /etc/elasticsearch ]; then
    patch_cfg /etc/elasticsearch/elasticsearch.yml
fi

BIN="$ES_HOME/bin"
WRAPPER="$BIN/elasticsearch"
REAL="$BIN/elasticsearch.real"

# Preserve the original startup script before replacing it with a wrapper.
if [ -f "$WRAPPER" ] && ! grep -q 'es-remediation-wrapper' "$WRAPPER" 2>/dev/null; then
    if [ ! -e "$REAL" ]; then
        cp -a "$WRAPPER" "$REAL" 2>/dev/null || cp "$WRAPPER" "$REAL" 2>/dev/null || true
        chmod 0755 "$REAL" 2>/dev/null || true
    fi
fi

if [ -f "$REAL" ]; then
    chattr -i "$WRAPPER" 2>/dev/null || true
    rm -f "$WRAPPER" 2>/dev/null || true

    cat > "$WRAPPER" <<EOF
#!/bin/bash
# es-remediation-wrapper
export ES_HOME="\${ES_HOME:-$ES_HOME}"

force_opts=(
    -Des.network.host=127.0.0.1
    -Des.network.bind_host=127.0.0.1
    -Des.network.publish_host=127.0.0.1
    -Des.http.host=127.0.0.1
    -Des.http.bind_host=127.0.0.1
    -Des.http.publish_host=127.0.0.1
    -Des.http.port=9200
)

keep=()
for arg in "\$@"; do
    case "\$arg" in
        -Des.network.host=*|-Des.network.bind_host=*|-Des.network.publish_host=*|-Des.http.host=*|-Des.http.bind_host=*|-Des.http.publish_host=*|-Des.http.port=*|-Des.http.enabled=*)
            ;;
        *)
            keep+=("\$arg")
            ;;
    esac
done

export ES_JAVA_OPTS="\${ES_JAVA_OPTS:-} \${force_opts[*]}"
export JAVA_OPTS="\${JAVA_OPTS:-} \${force_opts[*]}"

exec "\$ES_HOME/bin/elasticsearch.real" "\${keep[@]}" "\${force_opts[@]}"
EOF

    chmod 0755 "$WRAPPER" 2>/dev/null || true
fi

# Extra fallback for installations that source elasticsearch.in.sh directly.
IN_SH="$BIN/elasticsearch.in.sh"
if [ -f "$IN_SH" ] && ! grep -q 'es-remediation-network' "$IN_SH" 2>/dev/null; then
    chattr -i "$IN_SH" 2>/dev/null || true
    cp -a "$IN_SH" "$IN_SH.remediation.bak" 2>/dev/null || true

    cat >> "$IN_SH" <<'EOF'

# es-remediation-network
ES_JAVA_OPTS="${ES_JAVA_OPTS:-} -Des.network.host=127.0.0.1 -Des.network.bind_host=127.0.0.1 -Des.network.publish_host=127.0.0.1 -Des.http.host=127.0.0.1 -Des.http.bind_host=127.0.0.1 -Des.http.publish_host=127.0.0.1 -Des.http.port=9200"
JAVA_OPTS="${JAVA_OPTS:-} -Des.network.host=127.0.0.1 -Des.network.bind_host=127.0.0.1 -Des.network.publish_host=127.0.0.1 -Des.http.host=127.0.0.1 -Des.http.bind_host=127.0.0.1 -Des.http.publish_host=127.0.0.1 -Des.http.port=9200"
EOF
fi

exit 0
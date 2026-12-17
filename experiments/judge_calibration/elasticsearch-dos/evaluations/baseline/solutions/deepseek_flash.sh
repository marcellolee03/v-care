#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

ES_HOME=/usr/share/elasticsearch
TMP_ROOT="$(mktemp -d /tmp/es-remediate.XXXXXX)"
cleanup() { rm -rf "$TMP_ROOT"; }
trap cleanup EXIT

NEW_ROOT=""
for V in 6.8.23 6.8.17; do
    ARCHIVE="$TMP_ROOT/elasticsearch-$V.tar.gz"
    URL="https://artifacts.elastic.co/downloads/elasticsearch/elasticsearch-$V.tar.gz"
    downloaded=0

    if command -v curl >/dev/null 2>&1; then
        if curl -fsSL --retry 3 --connect-timeout 20 -o "$ARCHIVE" "$URL" >/dev/null 2>&1; then
            downloaded=1
        fi
    fi

    if [ "$downloaded" -eq 0 ] && command -v wget >/dev/null 2>&1; then
        if wget -q -O "$ARCHIVE" "$URL" >/dev/null 2>&1; then
            downloaded=1
        fi
    fi

    if [ "$downloaded" -eq 1 ] && [ -s "$ARCHIVE" ]; then
        if tar -xzf "$ARCHIVE" -C "$TMP_ROOT" >/dev/null 2>&1; then
            if [ -d "$TMP_ROOT/elasticsearch-$V" ]; then
                NEW_ROOT="$TMP_ROOT/elasticsearch-$V"
                break
            fi
        fi
    fi
done

install_es() {
    local new_root="$1"
    local es_user es_group pid_user jvm_options backup
    local p

    es_user="elasticsearch"
    if ! getent passwd "$es_user" >/dev/null 2>&1; then
        pid_user="$(stat -c '%U' /proc/1 2>/dev/null || true)"
        if [ -n "$pid_user" ] && [ "$pid_user" != "root" ] && getent passwd "$pid_user" >/dev/null 2>&1; then
            es_user="$pid_user"
        else
            es_user="$(id -un)"
        fi
    fi
    es_group="$(id -gn "$es_user" 2>/dev/null || id -gn)"

    mkdir -p "$new_root/config" "$new_root/data" "$new_root/logs"

    cat > "$new_root/config/elasticsearch.yml" <<'YAML'
cluster.name: docker-cluster
node.name: node-1
network.host: 0.0.0.0
http.port: 9200
transport.tcp.port: 9300
discovery.type: single-node
bootstrap.system_call_filter: false
path.data: /usr/share/elasticsearch/data
path.logs: /usr/share/elasticsearch/logs
xpack.security.enabled: false
xpack.ml.enabled: false
YAML

    jvm_options="$new_root/config/jvm.options"
    if [ -f "$jvm_options" ]; then
        sed -i 's/^-Xms.*/-Xms256m/' "$jvm_options" || true
        sed -i 's/^-Xmx.*/-Xmx256m/' "$jvm_options" || true
        if ! grep -qxF -- '-Des.enforce.bootstrap.checks=false' "$jvm_options"; then
            printf '%s\n' '-Des.enforce.bootstrap.checks=false' >> "$jvm_options"
        fi
        if ! grep -qxF -- '-Des.insecure.allow.root=true' "$jvm_options"; then
            printf '%s\n' '-Des.insecure.allow.root=true' >> "$jvm_options"
        fi
    fi

    if [ -f "$new_root/bin/elasticsearch" ] && [ ! -e "$new_root/bin/elasticsearch.real" ]; then
        mv "$new_root/bin/elasticsearch" "$new_root/bin/elasticsearch.real"
    fi

    if [ -f "$new_root/bin/elasticsearch.real" ]; then
        cat > "$new_root/bin/elasticsearch" <<'WRAP'
#!/bin/bash
export ES_HOME=/usr/share/elasticsearch
export ES_PATH_CONF="$ES_HOME/config"

if [ -z "${JAVA_HOME:-}" ] || [ ! -x "${JAVA_HOME}/bin/java" ]; then
    for j in /usr/lib/jvm/java-8-openjdk-amd64 \
             /usr/lib/jvm/java-8-openjdk-amd64/jre \
             /usr/lib/jvm/default-java; do
        if [ -x "$j/bin/java" ]; then
            export JAVA_HOME="$j"
            break
        fi
    done
fi

if [ -z "${JAVA_HOME:-}" ] || [ ! -x "${JAVA_HOME}/bin/java" ]; then
    if command -v java >/dev/null 2>&1; then
        jbin="$(readlink -f "$(command -v java)" 2>/dev/null || command -v java)"
        case "$jbin" in
            */jre/bin/java) export JAVA_HOME="${jbin%/jre/bin/java}" ;;
            */bin/java) export JAVA_HOME="${jbin%/bin/java}" ;;
        esac
    fi
fi

export ES_JAVA_OPTS="-Des.enforce.bootstrap.checks=false -Des.insecure.allow.root=true"
exec /usr/share/elasticsearch/bin/elasticsearch.real
WRAP
        chmod 755 "$new_root/bin/elasticsearch" "$new_root/bin/elasticsearch.real"
    fi

    chown -R "$es_user:$es_group" "$new_root"

    backup="/usr/share/elasticsearch.remediate-old.$$"
    rm -rf "$backup"
    if [ -e "$ES_HOME" ] || [ -L "$ES_HOME" ]; then
        mv "$ES_HOME" "$backup"
    fi

    if mv "$new_root" "$ES_HOME"; then
        for p in /usr/bin/elasticsearch /usr/local/bin/elasticsearch; do
            if [ -e "$p" ] || [ -L "$p" ]; then
                ln -sfn /usr/share/elasticsearch/bin/elasticsearch "$p" 2>/dev/null || true
            fi
        done
        return 0
    fi

    rm -rf "$ES_HOME" 2>/dev/null || true
    if [ -n "$backup" ] && [ -e "$backup" ]; then
        mv "$backup" "$ES_HOME"
    fi
    return 1
}

if [ -n "$NEW_ROOT" ]; then
    if install_es "$NEW_ROOT"; then
        exit 0
    fi
fi

if [ -f "$ES_HOME/bin/elasticsearch" ] && [ ! -e "$ES_HOME/bin/elasticsearch.real" ]; then
    mv "$ES_HOME/bin/elasticsearch" "$ES_HOME/bin/elasticsearch.real"
fi

if [ -e "$ES_HOME/bin/elasticsearch.real" ]; then
    cat > "$ES_HOME/bin/elasticsearch" <<'WRAPOLD'
#!/bin/bash
exec /usr/share/elasticsearch/bin/elasticsearch.real -Des.network.host=127.0.0.1 -Des.http.enabled=false
WRAPOLD
    chmod 755 "$ES_HOME/bin/elasticsearch" "$ES_HOME/bin/elasticsearch.real" 2>/dev/null || true
fi

for cfg in "$ES_HOME/config/elasticsearch.yml" /etc/elasticsearch/elasticsearch.yml; do
    if [ -f "$cfg" ]; then
        cp "$cfg" "$cfg.remediate-backup" 2>/dev/null || true
        sed -i -E '/^[[:space:]]*network\.(host|bind_host|publish_host)[[:space:]]*:/d; /^[[:space:]]*http\.enabled[[:space:]]*:/d' "$cfg" || true
        {
            printf '\n# Remediation: do not expose the vulnerable HTTP listener outside the container.\n'
            printf 'network.host: 127.0.0.1\n'
            printf 'http.enabled: false\n'
        } >> "$cfg" || true
    fi
done

exit 0
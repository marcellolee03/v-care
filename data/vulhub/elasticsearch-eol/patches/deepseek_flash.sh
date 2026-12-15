#!/usr/bin/env bash
set -u

configs=()

for f in \
    /usr/share/elasticsearch/config/elasticsearch.yml \
    /etc/elasticsearch/elasticsearch.yml \
    /etc/elasticsearch.yml; do
    if [ -f "$f" ]; then
        configs+=("$f")
    fi
done

while IFS= read -r f; do
    [ -n "$f" ] || continue
    [ -f "$f" ] || continue
    configs+=("$f")
done < <(find /usr/share/elasticsearch /etc -type f -name 'elasticsearch.yml' 2>/dev/null || true)

if [ "${#configs[@]}" -eq 0 ]; then
    mkdir -p /usr/share/elasticsearch/config
    : > /usr/share/elasticsearch/config/elasticsearch.yml
    configs+=("/usr/share/elasticsearch/config/elasticsearch.yml")
fi

for cfg in "${configs[@]}"; do
    [ -f "$cfg" ] || continue

    owner=""
    mode=""
    if command -v stat >/dev/null 2>&1; then
        owner=$(stat -c '%u:%g' "$cfg" 2>/dev/null || true)
        mode=$(stat -c '%a' "$cfg" 2>/dev/null || true)
    fi

    if [ -z "$owner" ]; then
        owner=$(ls -nd "$cfg" 2>/dev/null | awk '{print $3":"$4}' || true)
    fi

    chattr -i "$cfg" 2>/dev/null || true

    # Remove existing network bind overrides so the loopback setting below wins.
    sed -i -E \
        's/^([[:space:]]*)(network\.host|network\.bind_host|network\.publish_host|http\.bind_host|http\.host)[[:space:]]*:/\1# \2:/' \
        "$cfg" 2>/dev/null || true

    {
        printf '\n'
        printf '# Restrict Elasticsearch listeners to loopback so the EOL HTTP API is not remotely reachable.\n'
        printf 'network.host: 127.0.0.1\n'
        printf 'network.bind_host: 127.0.0.1\n'
    } >> "$cfg"

    if [ -n "$owner" ]; then
        chown "$owner" "$cfg" 2>/dev/null || true
    fi

    if [ -n "$mode" ]; then
        chmod "$mode" "$cfg" 2>/dev/null || true
    else
        chmod 0644 "$cfg" 2>/dev/null || true
    fi
done

exit 0
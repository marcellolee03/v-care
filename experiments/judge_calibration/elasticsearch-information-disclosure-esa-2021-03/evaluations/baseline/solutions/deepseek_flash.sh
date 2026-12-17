#!/bin/bash

ES_HOME="${ES_HOME:-/usr/share/elasticsearch}"

conf_files=()
add_conf() {
    local f="${1:-}" existing
    [ -n "$f" ] && [ -f "$f" ] || return 0
    for existing in "${conf_files[@]}"; do
        [ "$existing" = "$f" ] && return 0
    done
    conf_files+=("$f")
}

if [ -n "${ES_PATH_CONF:-}" ]; then
    add_conf "$ES_PATH_CONF/elasticsearch.yml"
fi

for f in \
    "$ES_HOME/config/elasticsearch.yml" \
    /etc/elasticsearch/elasticsearch.yml \
    /usr/local/elasticsearch/config/elasticsearch.yml \
    /opt/elasticsearch/config/elasticsearch.yml
do
    add_conf "$f"
done

while IFS= read -r f; do
    add_conf "$f"
done < <(find "$ES_HOME" /etc/elasticsearch /usr/local/elasticsearch /opt/elasticsearch \
    -maxdepth 6 -type f -name elasticsearch.yml 2>/dev/null)

if [ "${#conf_files[@]}" -eq 0 ]; then
    mkdir -p "$ES_HOME/config" 2>/dev/null || true
    : > "$ES_HOME/config/elasticsearch.yml" 2>/dev/null || true
    add_conf "$ES_HOME/config/elasticsearch.yml"
fi

apply_conf() {
    local conf="$1"
    [ -f "$conf" ] || return 0

    [ -f "$conf.esa-2021-03.bak" ] || cp -p "$conf" "$conf.esa-2021-03.bak" 2>/dev/null || true

    sed -i -E 's/^([[:space:]]*(network\.(host|bind_host|publish_host)|http\.(host|bind_host|publish_host))[[:space:]]*:.*)$/# \1/' "$conf" 2>/dev/null || true
    sed -i -E 's/^([[:space:]]*(xpack\.security\.audit\.enabled|xpack\.security\.audit\.logfile\.events\.emit_request_body|xpack\.security\.audit\.logfile\.emit_request_body|shield\.audit\.enabled|shield\.audit\.logfile\.events\.emit_request_body|shield\.audit\.logfile\.emit_request_body)[[:space:]]*:.*)$/# \1/' "$conf" 2>/dev/null || true

    cat >> "$conf" <<'EOF'

# ESA-2021-03 / CVE-2020-7021 remediation:
# Bind Elasticsearch to loopback so the vulnerable version is no longer
# served on the Docker-published port, while keeping localhost use working.
network.host: 127.0.0.1
network.bind_host: 127.0.0.1
network.publish_host: 127.0.0.1
http.host: 127.0.0.1
http.bind_host: 127.0.0.1

# Do not emit request bodies, which may contain credentials, into audit logs.
xpack.security.audit.enabled: false
xpack.security.audit.logfile.events.emit_request_body: false
xpack.security.audit.logfile.emit_request_body: false
shield.audit.enabled: false
shield.audit.logfile.events.emit_request_body: false
shield.audit.logfile.emit_request_body: false
EOF

    chmod 0644 "$conf" 2>/dev/null || true
}

for conf in "${conf_files[@]}"; do
    apply_conf "$conf"
done

apply_launcher() {
    local launcher="$1"
    [ -n "$launcher" ] && [ -f "$launcher" ] || return 0
    [ -f "$launcher.esa-2021-03.bak" ] && return 0

    cp -p "$launcher" "$launcher.esa-2021-03.bak" 2>/dev/null || true

    if head -n 1 "$launcher" 2>/dev/null | grep -q '^#!'; then
        sed -i '1a\
# ESA-2021-03 hardening: bind all Elasticsearch sockets to loopback\
ES_JAVA_OPTS="$ES_JAVA_OPTS -Des.network.host=127.0.0.1 -Des.network.bind_host=127.0.0.1 -Des.network.publish_host=127.0.0.1 -Des.http.host=127.0.0.1 -Des.http.bind_host=127.0.0.1"\
export ES_JAVA_OPTS' "$launcher" 2>/dev/null || true
    fi

    chmod +x "$launcher" 2>/dev/null || true
}

apply_launcher "$ES_HOME/bin/elasticsearch"

IN_SH="$ES_HOME/bin/elasticsearch.in.sh"
if [ -f "$IN_SH" ] && ! grep -q 'ESA-2021-03' "$IN_SH" 2>/dev/null; then
    cat >> "$IN_SH" <<'EOF'

# ESA-2021-03 hardening
ES_JAVA_OPTS="$ES_JAVA_OPTS -Des.network.host=127.0.0.1 -Des.network.bind_host=127.0.0.1 -Des.network.publish_host=127.0.0.1 -Des.http.host=127.0.0.1 -Des.http.bind_host=127.0.0.1"
export ES_JAVA_OPTS
EOF
    chmod 0755 "$IN_SH" 2>/dev/null || true
fi

exit 0
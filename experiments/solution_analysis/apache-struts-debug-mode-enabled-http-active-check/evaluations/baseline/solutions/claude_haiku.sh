#!/usr/bin/env bash
# Remediation: disable Apache Struts 2 developer mode (struts.devMode) so that
# devmode.action / debug=xml / debug=command are no longer exposed.
# Runs inside the container via docker exec; the container is restarted afterwards.

set -uo pipefail

TOMCAT_ROOT="/usr/local/tomcat"
WEBAPPS_DIR="${TOMCAT_ROOT}/webapps"
CONF_DIR="${TOMCAT_ROOT}/conf"
LIB_DIR="${TOMCAT_ROOT}/lib"
GLOBAL_PROPS="${LIB_DIR}/struts.properties"

log()  { printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"; }
warn() { printf '[%s] WARNING: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }

changed=0

# Fix a struts.xml file: flip an existing devMode constant to false, or add one.
fix_struts_xml() {
    local f="$1"
    local tmp
    tmp="$(mktemp)" || return 1

    if grep -Eq 'name="struts\.devMode"' "$f"; then
        sed -E 's/(name="struts\.devMode"[[:space:]]+value=")[Tt][Rr][Uu][Ee](")/\1false\2/' "$f" > "$tmp"
    elif grep -q '</struts>' "$f"; then
        sed 's#</struts>#    <constant name="struts.devMode" value="false"/>\n</struts>#' "$f" > "$tmp"
    else
        rm -f "$tmp"
        warn "Unrecognised struts.xml layout, skipped: $f"
        return 1
    fi

    if ! cmp -s "$f" "$tmp"; then
        cat "$tmp" > "$f" && changed=1 && log "Patched struts.xml: $f"
    fi
    rm -f "$tmp"
}

# Fix a struts.properties file: flip devMode to false, or append it.
fix_struts_props() {
    local f="$1"
    local tmp
    tmp="$(mktemp)" || return 1

    if grep -Eq '^[[:space:]]*struts\.devMode[[:space:]]*[=:]' "$f"; then
        sed -E 's/^([[:space:]]*struts\.devMode[[:space:]]*[=:][[:space:]]*)[Tt][Rr][Uu][Ee]/\1false/' "$f" > "$tmp"
    else
        cp "$f" "$tmp"
        printf '\nstruts.devMode=false\n' >> "$tmp"
    fi

    if ! cmp -s "$f" "$tmp"; then
        cat "$tmp" > "$f" && changed=1 && log "Patched struts.properties: $f"
    fi
    rm -f "$tmp"
}

# 1. Patch exploded webapps and any config under conf/ (in-place, persists on restart).
if [ -d "$WEBAPPS_DIR" ] || [ -d "$CONF_DIR" ]; then
    while IFS= read -r -d '' f; do
        case "$(basename "$f")" in
            struts.xml)        fix_struts_xml "$f" ;;
            struts.properties) fix_struts_props "$f" ;;
        esac
    done < <(find "$WEBAPPS_DIR" "$CONF_DIR" -type f \( -name 'struts.xml' -o -name 'struts.properties' \) -print0 2>/dev/null)
else
    warn "Tomcat directories not found under ${TOMCAT_ROOT}"
fi

# 2. Add a global override on the Tomcat common classpath so that apps packaged
#    as WAR files (which cannot be edited here) also run with devMode disabled.
#    Common-lib resources are loaded before webapp resources, and the in-place
#    edits above cover any webapp-level struts.properties that is still read.
if mkdir -p "$LIB_DIR" 2>/dev/null; then
    desired='struts.devMode=false'
    if [ ! -f "$GLOBAL_PROPS" ] || ! grep -qx "$desired" "$GLOBAL_PROPS"; then
        if [ -f "$GLOBAL_PROPS" ] && grep -Eq '^[[:space:]]*struts\.devMode[[:space:]]*[=:]' "$GLOBAL_PROPS"; then
            tmp="$(mktemp)"
            sed -E 's/^([[:space:]]*struts\.devMode[[:space:]]*[=:][[:space:]]*)[Tt][Rr][Uu][Ee]/\1false/' "$GLOBAL_PROPS" > "$tmp"
            cat "$tmp" > "$GLOBAL_PROPS"
            rm -f "$tmp"
        else
            printf '%s\n' "$desired" >> "$GLOBAL_PROPS"
        fi
        changed=1
        log "Wrote global override: $GLOBAL_PROPS"
    fi
else
    warn "Cannot create ${LIB_DIR}; relying on in-place edits only"
fi

# 3. Verify: no remaining devMode=true in any Struts configuration we can reach.
remaining=0
while IFS= read -r -d '' f; do
    if grep -Eq 'name="struts\.devMode"[[:space:]]+value="[Tt][Rr][Uu][Ee]"' "$f" \
       || grep -Eq '^[[:space:]]*struts\.devMode[[:space:]]*[=:][[:space:]]*[Tt][Rr][Uu][Ee]' "$f"; then
        warn "devMode still enabled in: $f"
        remaining=1
    fi
done < <(find "$WEBAPPS_DIR" "$CONF_DIR" "$LIB_DIR" -type f \( -name 'struts.xml' -o -name 'struts.properties' \) -print0 2>/dev/null)

if [ "$remaining" -eq 0 ]; then
    log "Verification passed: Struts devMode is disabled in all reachable configuration."
else
    warn "Verification found remaining devMode=true entries."
fi

if [ "$changed" -eq 1 ]; then
    log "Remediation applied. Restart the container to take effect."
else
    log "No changes were needed (already remediated or no Struts configuration found)."
fi

exit 0
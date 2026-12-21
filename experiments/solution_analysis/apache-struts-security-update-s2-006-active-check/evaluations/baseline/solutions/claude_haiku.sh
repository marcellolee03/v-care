#!/bin/bash
# Remediation for Apache Struts S2-006 (CVE-2011-1772 / CVE-2011-2088) on Tomcat.
# Strategy: config_change. Disable Struts developer mode so that requests for
# nonexistent methods no longer leak internal class paths. Edits are made to
# each deployed webapp's Struts configuration. Originals are backed up.

export DEBIAN_FRONTEND=noninteractive

TOMCAT_HOME="/usr/local/tomcat"
WEBAPPS_DIR="${TOMCAT_HOME}/webapps"
CONF_DIR="${TOMCAT_HOME}/conf"
BACKUP_SUFFIX=".s2006.bak"
CHANGED=0

log() {
    echo "[s2-006-remediation] $*"
}

backup_once() {
    local f="$1"
    if [ -f "$f" ] && [ ! -f "${f}${BACKUP_SUFFIX}" ]; then
        cp -p "$f" "${f}${BACKUP_SUFFIX}" 2>/dev/null || log "WARN: could not back up $f"
    fi
}

# Disable devMode in any struts.xml/struts.properties/web.xml under a directory.
disable_devmode_in_tree() {
    local root="$1"
    local f

    # Java properties style: struts.devMode=true
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if grep -Eq '^[[:space:]]*struts\.devMode[[:space:]]*[=:][[:space:]]*true' "$f"; then
            backup_once "$f"
            sed -i -E 's/^([[:space:]]*struts\.devMode[[:space:]]*[=:][[:space:]]*)true/\1false/' "$f" && CHANGED=1
            log "Disabled devMode in $f"
        fi
    done < <(find "$root" -type f \( -name 'struts.properties' -o -name 'struts.xml' -o -name 'web.xml' \) 2>/dev/null)

    # XML constant style in struts.xml: <constant name="struts.devMode" value="true"/>
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if grep -Eq 'name="struts\.devMode"' "$f" && grep -Eq 'name="struts\.devMode"[^>]*value="true"' "$f"; then
            backup_once "$f"
            perl -0pi -e 's#(name="struts\.devMode"[^>]*value=")true(")#${1}false${2}#g' "$f" && CHANGED=1
            log "Disabled devMode constant in $f"
        fi
    done < <(find "$root" -type f \( -name 'struts.xml' -o -name '*.xml' \) 2>/dev/null)

    # web.xml init-param style
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if perl -0ne 'exit(/<param-name>\s*struts\.devMode\s*<\/param-name>\s*<param-value>\s*true\s*<\/param-value>/ ? 0 : 1)' "$f"; then
            backup_once "$f"
            perl -0pi -e 's#(<param-name>\s*struts\.devMode\s*</param-name>\s*<param-value>\s*)true(\s*</param-value>)#${1}false${2}#g' "$f" && CHANGED=1
            log "Disabled devMode init-param in $f"
        fi
    done < <(find "$root" -type f -name 'web.xml' 2>/dev/null)
}

# Ensure every Struts-based webapp has devMode explicitly off.
ensure_devmode_off_per_webapp() {
    local app_dir app_name props
    [ -d "$WEBAPPS_DIR" ] || return 0

    for app_dir in "$WEBAPPS_DIR"/*/; do
        [ -d "$app_dir" ] || continue
        app_name=$(basename "$app_dir")

        # Only touch apps that actually ship Struts/XWork.
        if ! ls "${app_dir}WEB-INF/lib/"struts2-core*.jar "${app_dir}WEB-INF/lib/"xwork*.jar >/dev/null 2>&1; then
            continue
        fi

        # If devMode is already configured somewhere in this app, we handled it above.
        if grep -rqs 'struts\.devMode' "${app_dir}WEB-INF" 2>/dev/null; then
            continue
        fi

        props="${app_dir}WEB-INF/classes/struts.properties"
        mkdir -p "$(dirname "$props")" 2>/dev/null
        backup_once "$props"
        if [ -f "$props" ]; then
            grep -q 'struts\.devMode' "$props" || echo "struts.devMode=false" >> "$props"
        else
            echo "struts.devMode=false" > "$props"
        fi
        CHANGED=1
        log "Set struts.devMode=false explicitly for webapp '$app_name'"
    done
}

# Also cover Struts config shipped in the Tomcat conf directory, if present.
if [ -d "$CONF_DIR" ]; then
    disable_devmode_in_tree "$CONF_DIR"
fi

if [ -d "$WEBAPPS_DIR" ]; then
    disable_devmode_in_tree "$WEBAPPS_DIR"
    ensure_devmode_off_per_webapp
else
    log "WARN: ${WEBAPPS_DIR} not found; nothing to configure"
fi

# Sanity check: confirm no devMode=true remains in the config trees we touched.
REMAINING=$(grep -rIl --include='*.properties' --include='*.xml' -E 'struts\.devMode[^=<"]*[=">][^<]*true' "$WEBAPPS_DIR" "$CONF_DIR" 2>/dev/null | grep -v "${BACKUP_SUFFIX}$" | head -n 5)
if [ -n "$REMAINING" ]; then
    log "WARN: devMode=true still present in:"
    echo "$REMAINING"
else
    log "No remaining struts.devMode=true entries found"
fi

if [ "$CHANGED" -eq 1 ]; then
    log "Configuration updated. Container restart required to apply changes."
else
    log "No changes were needed."
fi

exit 0
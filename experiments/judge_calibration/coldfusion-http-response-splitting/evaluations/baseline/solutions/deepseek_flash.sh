#!/bin/bash
# Remediation for Adobe ColdFusion HTTP Response Splitting (CVE-2012-2041)
# via the CFIDE/adminapi/base.cfc endpoint.  The endpoint is disabled on disk
# so it cannot be reached after the container is restarted.

PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
umask 022

CF_ROOT="${CF_ROOT:-/opt/coldfusion8}"

log() {
    printf '%s\n' "$*"
}

add_webxml_deny_rule() {
    f="$1"
    [ -f "$f" ] || return 0
    grep -q 'VT_RESPONSE_SPLITTING_FIX' "$f" 2>/dev/null && return 0
    grep -q '</web-app>' "$f" 2>/dev/null || return 0

    tmp="${f}.vt-bak.$$"
    cp -p "$f" "$tmp" 2>/dev/null || return 1

    if command -v python3 >/dev/null 2>&1; then
        python3 -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$f" >/dev/null 2>&1 || {
            rm -f "$tmp" 2>/dev/null
            return 0
        }
    fi

    if ! perl -0777 -i -pe '
        my $block = "  <!-- VT_RESPONSE_SPLITTING_FIX: CVE-2012-2041 -->\n" .
                    "  <security-constraint>\n" .
                    "    <display-name>Block CFIDE adminapi response splitting surface</display-name>\n" .
                    "    <web-resource-collection>\n" .
                    "      <web-resource-name>CFIDE adminapi</web-resource-name>\n" .
                    "      <url-pattern>/CFIDE/adminapi/*</url-pattern>\n" .
                    "      <url-pattern>/CFIDE/adminapi</url-pattern>\n" .
                    "      <url-pattern>/cfide/adminapi/*</url-pattern>\n" .
                    "      <url-pattern>/cfide/adminapi</url-pattern>\n" .
                    "    </web-resource-collection>\n" .
                    "    <auth-constraint/>\n" .
                    "  </security-constraint>\n";
        if (m{</web-app>}i) {
            if (m{(<(?:login-config|security-role|env-entry|ejb-ref|ejb-local-ref|service-ref|message-destination-ref)\b)}i) {
                my $tag = $1;
                s{\Q$tag\E}{$block$tag}i;
            } else {
                s{</web-app>}{$block</web-app>}i;
            }
        }
    ' "$f" 2>/dev/null; then
        mv -f "$tmp" "$f" 2>/dev/null
        return 1
    fi

    if command -v python3 >/dev/null 2>&1; then
        if ! python3 -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$f" >/dev/null 2>&1; then
            mv -f "$tmp" "$f" 2>/dev/null
            return 1
        fi
    fi

    rm -f "$tmp" 2>/dev/null
    log "Added CFIDE/adminapi deny rule to: $f"
    return 0
}

ROOTS="$CF_ROOT /opt /var/www /srv /usr/local /home"
UNIQUE_ROOTS=""
for r in $ROOTS; do
    [ -d "$r" ] || continue
    case " $UNIQUE_ROOTS " in
        *" $r "*) ;;
        *) UNIQUE_ROOTS="$UNIQUE_ROOTS $r" ;;
    esac
done

BASE_FILES=()
while IFS= read -r f; do
    [ -n "$f" ] && BASE_FILES+=("$f")
done < <(
    for root in $UNIQUE_ROOTS; do
        find "$root" -ipath '*/cfide/adminapi/*' -iname 'base.cfc' -print 2>/dev/null
    done | sort -u
)

if [ "${#BASE_FILES[@]}" -gt 0 ]; then
    for f in "${BASE_FILES[@]}"; do
        [ -e "$f" ] || continue
        if mv -f "$f" "$f.vt-disabled" 2>/dev/null; then
            chmod 000 "$f.vt-disabled" 2>/dev/null || true
            log "Disabled vulnerable ColdFusion endpoint: $f"
        else
            chmod 000 "$f" 2>/dev/null || true
            log "Restricted vulnerable ColdFusion endpoint: $f"
        fi
    done
else
    ADMIN_DIRS=()
    while IFS= read -r d; do
        [ -n "$d" ] && ADMIN_DIRS+=("$d")
    done < <(
        for root in $UNIQUE_ROOTS; do
            find "$root" -type d -ipath '*/cfide/adminapi' -print 2>/dev/null
        done | sort -u
    )

    if [ "${#ADMIN_DIRS[@]}" -gt 0 ]; then
        for d in "${ADMIN_DIRS[@]}"; do
            [ -d "$d" ] || continue
            if mv -f "$d" "$d.vt-disabled" 2>/dev/null; then
                chmod 000 "$d.vt-disabled" 2>/dev/null || true
                log "Disabled ColdFusion adminapi directory: $d"
            fi
        done
    else
        WEBXMLS=()
        while IFS= read -r f; do
            [ -n "$f" ] && WEBXMLS+=("$f")
        done < <(
            for root in $UNIQUE_ROOTS; do
                find "$root" -type f \( -name 'web.xml' -o -name 'default-web.xml' \) -print 2>/dev/null
            done | sort -u
        )
        for f in "${WEBXMLS[@]}"; do
            add_webxml_deny_rule "$f" || true
        done
    fi
fi

# Remove cached compiled CFML so a stale copy of base.cfc cannot survive restart.
CACHE_DIRS=()
while IFS= read -r d; do
    [ -n "$d" ] && CACHE_DIRS+=("$d")
done < <(
    for root in $UNIQUE_ROOTS; do
        find "$root" -type d -name cfclasses -print 2>/dev/null
    done | sort -u
)

for d in "${CACHE_DIRS[@]}"; do
    [ -d "$d" ] || continue
    if find "$d" -mindepth 1 -delete 2>/dev/null; then
        log "Cleared ColdFusion class cache: $d"
    else
        find "$d" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
        log "Cleared ColdFusion class cache (fallback): $d"
    fi
done

exit 0
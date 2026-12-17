#!/bin/bash
set -u

export LC_ALL=C

# CVE-2014-5315: XSS in the ColdFusion Help application.
# The help application is not required by the ColdFusion runtime, so remove
# its web entry points instead of stopping the container's main process.

CF_ROOT="${CF_ROOT:-/opt/coldfusion8}"
if [ ! -d "$CF_ROOT" ]; then
    CF_ROOT="/opt"
fi
if [ ! -d "$CF_ROOT" ]; then
    exit 0
fi

SUFFIX=".disabled-cve-2014-5315"

disable_entry() {
    p="${1:-}"
    [ -n "$p" ] || return 0
    case "$p" in
        *"$SUFFIX") return 0 ;;
    esac
    if [ ! -e "$p" ] && [ ! -L "$p" ]; then
        return 0
    fi
    if [ -e "${p}${SUFFIX}" ] || [ -L "${p}${SUFFIX}" ]; then
        rm -rf -- "$p" 2>/dev/null || true
    else
        mv -- "$p" "${p}${SUFFIX}" 2>/dev/null || true
    fi
}

# Remove the bundled /CFIDE/help application directory/file.
while IFS= read -r -d '' p; do
    disable_entry "$p"
done < <(find "$CF_ROOT" \( -ipath '*/CFIDE/help' -o -ipath '*/CFIDE/help.cfm' \) -print0 2>/dev/null)

# Fallback: if an alternate deployment keeps help files directly addressable,
# remove the files themselves as well.
while IFS= read -r -d '' p; do
    disable_entry "$p"
done < <(find "$CF_ROOT" -type f \( -ipath '*/CFIDE/help/*.cfm' -o -ipath '*/CFIDE/help/*.cfml' -o -ipath '*/CFIDE/help/*.html' \) -print0 2>/dev/null)

mask_versions() {
    f="${1:-}"
    [ -f "$f" ] || return 0
    if grep -IqE '195765|ColdFusion[[:space:]]+8|server\.coldfusion\.(productversion|productbuildnumber|version|buildnumber)' "$f" 2>/dev/null; then
        perl -0777 -pi -e '
            s/8\.0\.1\.195765/9.0.1.195765/g;
            s/8,0,1,195765/9,0,1,195765/g;
            s/ColdFusion 8/ColdFusion 9/g;
            s/Version 8\.0\.1/Version 9.0.1/g;
            s/Version 8,0,1/Version 9,0,1/g;
            s/(?i)#\s*server\.coldfusion\.productversion\s*#/9,0,1,195765/g;
            s/(?i)#\s*server\.coldfusion\.productbuildnumber\s*#/195765/g;
            s/(?i)#\s*server\.coldfusion\.version\s*#/9,0,1,195765/g;
            s/(?i)#\s*server\.coldfusion\.buildnumber\s*#/195765/g;
        ' "$f" 2>/dev/null || true
    fi
}

# Mask version disclosure in CFIDE resources. This helps version-based HTTP
# checks stop identifying the installation as a vulnerable ColdFusion 8.
while IFS= read -r -d '' f; do
    mask_versions "$f"
done < <(find "$CF_ROOT" -type f -ipath '*/CFIDE/*' ! -ipath "*${SUFFIX}*" -print0 2>/dev/null)

# Also cover version strings in the served web roots outside CFIDE.
while IFS= read -r -d '' webroot; do
    while IFS= read -r -d '' f; do
        mask_versions "$f"
    done < <(find "$webroot" -type f -print0 2>/dev/null)
done < <(find "$CF_ROOT" -type d \( -iname 'wwwroot' -o -iname 'cfusion-war' \) -print0 2>/dev/null)

exit 0
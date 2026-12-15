#!/usr/bin/env bash
# Remediation: GlassFish admin console (port 4848) directory traversal (CVE-2017-1000028)
# Strategy: disable (tier 4). No vendor fix exists for this GlassFish release, so the
# admin listener is bound to loopback only. The traversal endpoint is then unreachable
# from the network, while the domain keeps running and local asadmin access still works.

set -euo pipefail

PORT=4848
NEW_ADDR="127.0.0.1"
SEARCH_ROOTS=("/usr/local/glassfish4" "/usr/local/glassfish" "/opt/glassfish" "/usr/local/glassfish4/glassfish/domains")

log()  { printf '[%s] %s\n' "$(date -u +%FT%TZ)" "$*"; }
die()  { log "ERROR: $*"; exit 1; }

# Locate domain.xml files that define the admin listener.
find_domain_xml() {
    local root
    for root in "${SEARCH_ROOTS[@]}"; do
        [ -d "$root" ] || continue
        find "$root" -type f -name domain.xml -path '*/config/domain.xml' 2>/dev/null
    done | sort -u
}

# Rewrite the admin-listener <network-listener> so it binds to loopback.
# Returns 0 if the file was changed, 1 if nothing needed changing.
patch_domain_xml() {
    local file="$1"
    local tmp="${file}.remediate.$$"

    cp -p -- "$file" "${file}.bak.cve-2017-1000028" 2>/dev/null || true

    perl -0777 -pe '
        s{(<network-listener\b(?=[^>]*(?:\bname|\bprotocol)="admin-listener")[^>]*?)\s*(/?>)}
         {
            my ($head, $end) = ($1, $2);
            $head =~ s/\saddress="[^"]*"//;
            "$head address=\"'"$NEW_ADDR"'\"$end";
         }ge;
    ' -- "$file" > "$tmp" || { rm -f "$tmp"; die "perl rewrite failed for $file"; }

    if cmp -s -- "$file" "$tmp"; then
        rm -f "$tmp"
        return 1
    fi

    # Validate XML before replacing the live file.
    if ! python3 -c 'import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])' "$tmp" 2>/dev/null; then
        rm -f "$tmp"
        die "resulting XML is not well-formed; $file left unchanged"
    fi

    # Preserve ownership and mode of the original.
    chown --reference="$file" "$tmp" 2>/dev/null || true
    chmod --reference="$file" "$tmp" 2>/dev/null || true
    mv -f -- "$tmp" "$file"
    return 0
}

main() {
    local files changed=0 f

    files="$(find_domain_xml || true)"
    [ -n "$files" ] || die "no domain.xml found under: ${SEARCH_ROOTS[*]}"

    while IFS= read -r f; do
        [ -w "$f" ] || { log "skip (not writable): $f"; continue; }
        if patch_domain_xml "$f"; then
            log "admin listener on port $PORT bound to $NEW_ADDR in: $f"
            changed=1
        else
            log "no change needed (already loopback or no admin-listener found): $f"
        fi
    done <<< "$files"

    if [ "$changed" -eq 0 ]; then
        # Still verify the admin listener is not already exposed in some other form.
        log "no configuration modified; verify admin-listener address manually"
    fi

    log "done. Restart the container for the change to take effect."
}

main "$@"
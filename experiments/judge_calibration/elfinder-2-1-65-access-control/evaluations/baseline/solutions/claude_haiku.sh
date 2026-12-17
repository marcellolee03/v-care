#!/bin/bash
# Remediation: elFinder < 2.1.65 access control vulnerability (CVE-2024-38909)
# Strategy: patch_update to elFinder 2.1.65 from upstream, with a backup,
# syntax validation and rollback. Fallback: deny web access to the elFinder
# directory via an Apache conf snippet.

set -u
export DEBIAN_FRONTEND=noninteractive

FIXED_VERSION="2.1.65"
TAG_URLS=(
  "https://github.com/Studio-42/elFinder/archive/refs/tags/${FIXED_VERSION}.tar.gz"
  "https://codeload.github.com/Studio-42/elFinder/tar.gz/refs/tags/${FIXED_VERSION}"
)
SEARCH_ROOTS=(/var/www /usr/share /usr/local /opt /srv /home /root /var/lib)
TS="$(date +%Y%m%d%H%M%S)"
WORK="$(mktemp -d /tmp/elfinder-fix.XXXXXX)"
BACKUP_DIR="/var/backups/elfinder-fix-${TS}"
APACHE_CONF_AVAIL="/etc/apache2/conf-available"
APACHE_CONF_ENAB="/etc/apache2/conf-enabled"
DENY_CONF_NAME="elfinder-cve-2024-38909.conf"

log() { echo "[elfinder-fix] $*"; }

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

# Returns 0 if version $1 < $2 (dotted numeric comparison)
version_lt() {
  [ "$1" = "$2" ] && return 1
  [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]
}

# Find all elFinder installations (directories containing the backend class)
find_installs() {
  for root in "${SEARCH_ROOTS[@]}"; do
    [ -d "$root" ] || continue
    find "$root" -xdev -type f -name 'elFinder.class.php' 2>/dev/null
  done | sort -u | while read -r f; do
    # install root is the directory containing php/ (parent of the php dir)
    phpdir="$(dirname "$f")"
    echo "$(dirname "$phpdir")"
  done | sort -u
}

# Best-effort detection of installed elFinder version in an install root
detect_version() {
  local root="$1" v=""
  v="$(grep -rhoE "(elFinder|elfinder)[^0-9]{0,12}2\.1\.[0-9]{1,2}" "$root" 2>/dev/null \
        | grep -oE "2\.1\.[0-9]{1,2}" | sort -uV | tail -n1)"
  [ -z "$v" ] && v="$(grep -rhoE "version[\"' :=]+2\.1\.[0-9]{1,2}" "$root/js" "$root/php" 2>/dev/null \
        | grep -oE "2\.1\.[0-9]{1,2}" | sort -uV | tail -n1)"
  echo "$v"
}

fetch_fixed_release() {
  local tarball="$WORK/elfinder.tar.gz"
  for url in "${TAG_URLS[@]}"; do
    if curl -fsSL --connect-timeout 15 --max-time 180 -o "$tarball" "$url" 2>/dev/null; then
      if tar -xzf "$tarball" -C "$WORK" 2>/dev/null; then
        local src
        src="$(find "$WORK" -mindepth 1 -maxdepth 1 -type d -name 'elFinder*' | head -n1)"
        if [ -n "$src" ] && [ -f "$src/php/elFinder.class.php" ]; then
            echo "$src"
            return 0
        fi
      fi
    fi
  done
  return 1
}

# Validate all PHP files under a directory
php_lint_tree() {
  local dir="$1" bad=0
  command -v php >/dev/null 2>&1 || { log "php binary not found; skipping lint"; return 0; }
  while IFS= read -r -d '' f; do
    if ! php -l "$f" >/dev/null 2>&1; then
      log "PHP syntax error in $f"
      bad=1
    fi
  done < <(find "$dir" -type f -name '*.php' -print0 2>/dev/null)
  return $bad
}

apply_deny_fallback() {
  local root="$1"
  log "Falling back to access denial for $root"
  mkdir -p "$APACHE_CONF_AVAIL" "$APACHE_CONF_ENAB"
  cat > "$APACHE_CONF_AVAIL/$DENY_CONF_NAME" <<EOF
# CVE-2024-38909: elFinder < ${FIXED_VERSION} - deny web access to vulnerable install
<Directory "${root}">
    Require all denied
</Directory>
EOF
  ln -sfn "$APACHE_CONF_AVAIL/$DENY_CONF_NAME" "$APACHE_CONF_ENAB/$DENY_CONF_NAME"
  if command -v apache2 >/dev/null 2>&1; then
    if ! apache2 -t >/dev/null 2>&1; then
      log "Apache config test failed; removing deny snippet"
      rm -f "$APACHE_CONF_ENAB/$DENY_CONF_NAME" "$APACHE_CONF_AVAIL/$DENY_CONF_NAME"
      return 1
    fi
  fi
  return 0
}

main() {
  local installs found=0 overall=0
  installs="$(find_installs)"

  if [ -z "$installs" ]; then
    log "No elFinder installation found; nothing to remediate."
    exit 0
  fi

  local release_src=""
  release_src="$(fetch_fixed_release)" || release_src=""

  while IFS= read -r root; do
    [ -n "$root" ] || continue
    found=1
    local ver
    ver="$(detect_version "$root")"
    log "Found elFinder at $root (detected version: ${ver:-unknown})"

    if [ -n "$ver" ] && ! version_lt "$ver" "$FIXED_VERSION"; then
      log "Version $ver is already >= $FIXED_VERSION; skipping."
      continue
    fi

    mkdir -p "$BACKUP_DIR"
    local bk="$BACKUP_DIR/$(echo "$root" | tr '/' '_')"
    if ! cp -a "$root" "$bk"; then
      log "Backup failed for $root; aborting this install."
      overall=1
      continue
    fi
    log "Backup written to $bk"

    if [ -n "$release_src" ]; then
      # Overwrite with upstream fixed release; leave any extra local files intact
      if cp -a "$release_src/." "$root/" && php_lint_tree "$root/php"; then
        log "Upgraded $root to elFinder $FIXED_VERSION"
      else
        log "Upgrade failed validation; restoring $root from backup"
        rm -rf "$root"
        cp -a "$bk" "$root"
        if ! apply_deny_fallback "$root"; then overall=1; fi
      fi
    else
      log "Upstream release unavailable."
      if ! apply_deny_fallback "$root"; then overall=1; fi
    fi
  done <<< "$installs"

  if [ "$found" -eq 0 ]; then
    log "No elFinder installation found; nothing to remediate."
  fi
  exit "$overall"
}

main "$@"
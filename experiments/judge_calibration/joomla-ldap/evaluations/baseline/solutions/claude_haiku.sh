#!/bin/bash
# Remediation: upgrade Joomla! core (3.4.2 -> 3.8.2+) to fix CVE-2017-14596 (LDAP info disclosure).
# Tier: patch_update (same major version, vendor release).
# Preserves configuration.php, images/ and .htaccess. Keeps a backup and restores it on failure.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

JOOMLA_ROOT="/var/www/html"
TARGET_VERSION="3.8.2"
WORK="$(mktemp -d /tmp/joomla-fix.XXXXXX)"
BACKUP="/root/joomla-pre-fix-$(date +%Y%m%d%H%M%S).tar.gz"
PKG_TGZ="${WORK}/joomla.tar.gz"
PKG_ZIP="${WORK}/joomla.zip"
NEW_DIR="${WORK}/new"

URLS_TGZ=(
  "https://github.com/joomla/joomla-cms/releases/download/${TARGET_VERSION}/Joomla_${TARGET_VERSION}-Stable-Full_Package.tar.gz"
  "https://downloads.joomla.org/cms/joomla3/${TARGET_VERSION}/Joomla_${TARGET_VERSION}-Stable-Full_Package.tar.gz"
)
URLS_ZIP=(
  "https://github.com/joomla/joomla-cms/releases/download/${TARGET_VERSION}/Joomla_${TARGET_VERSION}-Stable-Full_Package.zip"
  "https://downloads.joomla.org/cms/joomla3/${TARGET_VERSION}/Joomla_${TARGET_VERSION}-Stable-Full_Package.zip"
)

log()  { echo "[joomla-fix] $*"; }
fail() { echo "[joomla-fix] ERROR: $*" >&2; exit 1; }
cleanup() { rm -rf "${WORK}"; }
trap cleanup EXIT

# Read "RELEASE.DEV_LEVEL" from the Joomla version file (e.g. 3.4 + 2 -> 3.4.2).
get_version() {
  local f="${JOOMLA_ROOT}/libraries/cms/version/version.php"
  [ -f "${f}" ] || return 1
  local rel dev
  rel=$(grep -oP "RELEASE\s*=\s*'\K[^']+" "${f}" | head -1) || return 1
  dev=$(grep -oP "DEV_LEVEL\s*=\s*'\K[^']+" "${f}" | head -1) || return 1
  [ -n "${rel}" ] && [ -n "${dev}" ] || return 1
  echo "${rel}.${dev}"
}

version_ge() {
  # true if $1 >= $2
  [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" = "$2" ]
}

# ---- sanity checks ----
[ -f "${JOOMLA_ROOT}/configuration.php" ] && [ -f "${JOOMLA_ROOT}/index.php" ] \
  || fail "Joomla not found in ${JOOMLA_ROOT}"

CURRENT="$(get_version)" || fail "Cannot determine installed Joomla version"
log "Installed Joomla version: ${CURRENT}"

if version_ge "${CURRENT}" "${TARGET_VERSION}"; then
  log "Already at ${CURRENT} (>= ${TARGET_VERSION}); nothing to do."
  exit 0
fi

# ---- backup ----
log "Backing up ${JOOMLA_ROOT} to ${BACKUP}"
tar -czf "${BACKUP}" -C "${JOOMLA_ROOT}" . || fail "Backup failed"

restore() {
  log "Restoring from ${BACKUP}"
  tar -xzf "${BACKUP}" -C "${JOOMLA_ROOT}" || log "WARNING: restore reported errors"
}

# ---- download and extract the vendor release ----
mkdir -p "${NEW_DIR}"
EXTRACTED=0

for url in "${URLS_TGZ[@]}"; do
  if curl -fsSL --retry 3 -o "${PKG_TGZ}" "${url}" 2>/dev/null \
     && tar -xzf "${PKG_TGZ}" -C "${NEW_DIR}" 2>/dev/null; then
    EXTRACTED=1
    log "Downloaded tar.gz package from ${url}"
    break
  fi
  rm -rf "${NEW_DIR}"; mkdir -p "${NEW_DIR}"
done

if [ "${EXTRACTED}" -eq 0 ]; then
  for url in "${URLS_ZIP[@]}"; do
    if curl -fsSL --retry 3 -o "${PKG_ZIP}" "${url}" 2>/dev/null \
       && php -r '$z=new ZipArchive; if($z->open($argv[1])!==TRUE) exit(1); if(!$z->extractTo($argv[2])) exit(1); $z->close(); exit(0);' -- "${PKG_ZIP}" "${NEW_DIR}" 2>/dev/null; then
      EXTRACTED=1
      log "Downloaded zip package from ${url}"
      break
    fi
    rm -rf "${NEW_DIR}"; mkdir -p "${NEW_DIR}"
  done
fi

[ "${EXTRACTED}" -eq 1 ] || fail "Could not download/extract Joomla ${TARGET_VERSION}"

NEW_VERSION_FILE="${NEW_DIR}/libraries/cms/version/version.php"
[ -f "${NEW_VERSION_FILE}" ] || fail "Downloaded package is not a Joomla package"

# ---- deploy new files, preserving site-specific data ----
# Owner of the live install (taken from configuration.php) so new files match.
OWNER="$(stat -c '%u:%g' "${JOOMLA_ROOT}/configuration.php")"

EXCLUDES=(--exclude='./configuration.php' --exclude='./images' --exclude='./.htaccess' --exclude='./robots.txt')

log "Deploying Joomla ${TARGET_VERSION} files (preserving configuration.php, images/, .htaccess)"
tar -C "${NEW_DIR}" "${EXCLUDES[@]}" -cf - . | tar -C "${JOOMLA_ROOT}" -xf - \
  || { restore; fail "File deployment failed"; }

# Match ownership of the deployed files to the live install.
for entry in $(ls -A "${NEW_DIR}"); do
  case "${entry}" in
    configuration.php|images|.htaccess|robots.txt) continue ;;
  esac
  [ -e "${JOOMLA_ROOT}/${entry}" ] && chown -R "${OWNER}" "${JOOMLA_ROOT}/${entry}"
done

# Clear stale caches so the new code is used.
find "${JOOMLA_ROOT}/cache" "${JOOMLA_ROOT}/administrator/cache" -mindepth 1 -delete 2>/dev/null || true

# ---- verify ----
NEW="$(get_version)" || { restore; fail "Cannot read version after upgrade"; }
if ! version_ge "${NEW}" "${TARGET_VERSION}"; then
  restore
  fail "Version after upgrade is ${NEW}, expected >= ${TARGET_VERSION}"
fi
log "Joomla is now ${NEW}"

# Confirm Apache still serves the site (Apache is not restarted here, the container restart follows).
HTTP_CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 http://127.0.0.1:80/ || echo 000)"
case "${HTTP_CODE}" in
  000|5*)
    restore
    fail "Site returned HTTP ${HTTP_CODE} after upgrade" ;;
  *)
    log "Site responds with HTTP ${HTTP_CODE}" ;;
esac

# Note: Joomla 3.x database schema updates are applied from the administrator
# interface (System > Maintenance > Database). The core files are updated here.
log "Done. Backup kept at ${BACKUP}"
exit 0
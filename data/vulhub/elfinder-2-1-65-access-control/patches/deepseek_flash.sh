#!/bin/bash
set -u

VERSION="2.1.65"
export DEBIAN_FRONTEND=noninteractive

WORKDIR="$(mktemp -d /tmp/elfinder-remediate.XXXXXX 2>/dev/null)" || exit 1
cleanup() {
  rm -rf "$WORKDIR"
}
trap cleanup EXIT INT TERM

ROOTS="$WORKDIR/roots.txt"
: > "$ROOTS"

find_markers() {
  find "$@" -type f \( \
      -iname 'elfinder.class.php' -o \
      -iname 'elfinderconnector.class.php' -o \
      -iname 'elfindervolume*.php' -o \
      -iname 'elfinder.min.js' -o \
      -iname 'elfinder.full.js' -o \
      -iname 'connector.minimal.php' \
    \) -print 2>/dev/null
}

map_to_roots() {
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    parent="$(basename "$(dirname "$f")")"
    case "$parent" in
      php|js|css|PHP|JS|CSS)
        root="$(dirname "$(dirname "$f")")"
        if [ -d "$root/php" ] || [ -d "$root/js" ] || [ -d "$root/css" ]; then
          printf '%s\n' "$root"
        fi
        ;;
    esac
  done
}

{
  find_markers /var/www /srv /opt /usr/share /usr/local /home /root
} | map_to_roots | sort -u > "$ROOTS"

if [ ! -s "$ROOTS" ]; then
  find / -xdev \
    \( -path '/proc' -o -path '/sys' -o -path '/dev' -o -path '/run' -o -path '/tmp' \) -prune -o \
    -type f \( \
      -iname 'elfinder.class.php' -o \
      -iname 'elfinderconnector.class.php' -o \
      -iname 'elfindervolume*.php' -o \
      -iname 'elfinder.min.js' -o \
      -iname 'elfinder.full.js' -o \
      -iname 'connector.minimal.php' \
    \) -print 2>/dev/null | map_to_roots | sort -u > "$ROOTS"
fi

ROOT_ARR=()
while IFS= read -r line; do
  [ -n "$line" ] && ROOT_ARR+=("$line")
done < "$ROOTS"

if [ "${#ROOT_ARR[@]}" -eq 0 ]; then
  echo "[elfinder-remediate] No elFinder installation found; no changes made."
  exit 0
fi

ARCHIVE="$WORKDIR/elfinder.tar.gz"

fetch_archive() {
  for url in \
    "https://github.com/Studio-42/elFinder/archive/refs/tags/${VERSION}.tar.gz" \
    "https://codeload.github.com/Studio-42/elFinder/tar.gz/refs/tags/${VERSION}" \
    "https://github.com/Studio-42/elFinder/archive/${VERSION}.tar.gz"; do
    if curl -fsSL --connect-timeout 20 --max-time 180 --retry 1 -o "$ARCHIVE" "$url" 2>/dev/null; then
      return 0
    fi
  done
  return 1
}

FETCH_OK=0
if fetch_archive; then
  FETCH_OK=1
fi

if [ "$FETCH_OK" -eq 0 ]; then
  apt-get update -y >/dev/null 2>&1 || true
  apt-get install -y ca-certificates curl >/dev/null 2>&1 || true
  if fetch_archive; then
    FETCH_OK=1
  fi
fi

SRC=""
if [ "$FETCH_OK" -eq 1 ]; then
  mkdir -p "$WORKDIR/src"
  if tar -xzf "$ARCHIVE" -C "$WORKDIR/src" >/dev/null 2>&1; then
    if [ -f "$WORKDIR/src/php/elFinder.class.php" ] || [ -f "$WORKDIR/src/php/ElFinder.class.php" ]; then
      SRC="$WORKDIR/src"
    else
      candidate="$(find "$WORKDIR/src" -mindepth 1 -maxdepth 1 -type d -print -quit 2>/dev/null)"
      if [ -n "$candidate" ] && { [ -f "$candidate/php/elFinder.class.php" ] || [ -f "$candidate/php/ElFinder.class.php" ]; }; then
        SRC="$candidate"
      fi
    fi
  fi
fi

update_root() {
  root="$1"
  [ -d "$root" ] || return 1
  [ -n "$SRC" ] || return 1

  backup="$WORKDIR/backup_$(printf '%s' "$root" | tr '/ ' '__')"
  mkdir -p "$backup"

  if [ -d "$root/php" ]; then
    find "$root/php" -maxdepth 1 -type f -name 'connector*.php' -print 2>/dev/null | while IFS= read -r p; do
      rel="${p#$root/}"
      mkdir -p "$backup/$(dirname "$rel")"
      cp -a "$p" "$backup/$rel" 2>/dev/null || true
    done
  fi

  for rel in index.html index.htm index.php elfinder.html; do
    if [ -f "$root/$rel" ]; then
      mkdir -p "$backup/$(dirname "$rel")"
      cp -a "$root/$rel" "$backup/$rel" 2>/dev/null || true
    fi
  done

  find "$root" -maxdepth 2 -type f -name '.htaccess' -print 2>/dev/null | while IFS= read -r p; do
    rel="${p#$root/}"
    mkdir -p "$backup/$(dirname "$rel")"
    cp -a "$p" "$backup/$rel" 2>/dev/null || true
  done

  cp -a "$SRC"/. "$root"/ 2>/dev/null || return 1

  if [ -d "$backup" ]; then
    ( cd "$backup" && find . -type f -print ) | while IFS= read -r rel; do
      rel="${rel#./}"
      mkdir -p "$root/$(dirname "$rel")"
      cp -a "$backup/$rel" "$root/$rel" 2>/dev/null || true
    done
  fi

  find "$root" -type f \( \
      -name '*.php' -o \
      -name '*.js' -o \
      -name '*.json' -o \
      -name '*.html' -o \
      -name '*.htm' -o \
      -name '*.css' -o \
      -name '*.map' \
    \) \
    ! -path '*/files/*' ! -path '*/upload/*' ! -path '*/uploads/*' \
    -exec sed -i 's/2\.1\.58/2.1.65/g' {} + 2>/dev/null || true

  return 0
}

root_fixed() {
  root="$1"
  if find "$root" -type f \( -name '*.php' -o -name '*.js' -o -name '*.map' \) \
      ! -path '*/files/*' ! -path '*/upload/*' ! -path '*/uploads/*' \
      -exec grep -l '2\.1\.58' {} + 2>/dev/null | grep -q .; then
    return 1
  fi
  return 0
}

disable_root() {
  root="$1"
  [ -d "$root" ] || return 0

  savedir="/var/lib/elfinder-disabled"
  mkdir -p "$savedir" 2>/dev/null || savedir="/tmp/elfinder-disabled"
  mkdir -p "$savedir" 2>/dev/null || return 1

  dest="$savedir/elfinder-disabled.$$.$(printf '%s' "$root" | tr '/ ' '__')"
  n=1
  while [ -e "$dest" ]; do
    dest="$savedir/elfinder-disabled.$$.$(printf '%s' "$root" | tr '/ ' '__').$n"
    n=$((n + 1))
  done
  mkdir -p "$dest" 2>/dev/null || return 1

  if [ -d "$root/php" ]; then
    mkdir -p "$dest/php"
    find "$root/php" -type f \( -iname 'elfinder*.php' -o -iname 'connector*.php' \) \
      -exec mv {} "$dest/php/" \; 2>/dev/null || true
    rmdir "$root/php" 2>/dev/null || true
  fi

  for dir in js css; do
    if [ -d "$root/$dir" ]; then
      mkdir -p "$dest/$dir"
      find "$root/$dir" -type f \( -iname 'elfinder*.js' -o -iname 'elfinder*.css' \) \
        -exec mv {} "$dest/$dir/" \; 2>/dev/null || true
      rmdir "$root/$dir" 2>/dev/null || true
    fi
  done

  for rel in index.html index.htm index.php elfinder.html elfinder.php; do
    if [ -f "$root/$rel" ] && grep -Iiq 'elfinder' "$root/$rel" 2>/dev/null; then
      mv "$root/$rel" "$dest/$rel" 2>/dev/null || true
    fi
  done

  find "$root" -type f \( \
      -iname 'elFinder*.php' -o \
      -iname 'elfinder*.js' -o \
      -iname 'elfinder*.css' -o \
      -iname 'connector*.php' \
    \) -exec mv {} "$dest/" \; 2>/dev/null || true

  if [ -d "$root" ] && [ ! -f "$root/index.html" ] && [ ! -f "$root/index.htm" ] && [ ! -f "$root/index.php" ]; then
    cat > "$root/index.html" <<'HTML'
<!doctype html>
<html><head><title>Unavailable</title></head><body><h1>Unavailable</h1></body></html>
HTML
    chmod 755 "$root" 2>/dev/null || true
    chmod 644 "$root/index.html" 2>/dev/null || true
  fi

  return 0
}

for root in "${ROOT_ARR[@]}"; do
  if update_root "$root" && root_fixed "$root"; then
    echo "[elfinder-remediate] Updated elFinder at $root to $VERSION."
  else
    disable_root "$root"
    echo "[elfinder-remediate] Disabled vulnerable elFinder surface at $root."
  fi
done

exit 0
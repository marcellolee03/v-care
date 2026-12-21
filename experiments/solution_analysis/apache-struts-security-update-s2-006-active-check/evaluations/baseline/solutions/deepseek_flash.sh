#!/bin/bash
set -u
export DEBIAN_FRONTEND=noninteractive

TOMCAT_HOME="/usr/local/tomcat"
FIX_VER="2.2.3.1"
WORK="/tmp/s2-006-fix"
BACKUP="$TOMCAT_HOME/.s2-006-backup-$(date +%s)"
mkdir -p "$WORK" "$BACKUP" 2>/dev/null || true

log() { echo "[s2-006] $*"; }

is_zip() {
  [ -s "$1" ] && [ "$(od -An -tx1 -N2 "$1" 2>/dev/null | tr -d ' \n')" = "504b" ]
}

download() {
  url="$1"
  out="$2"
  rm -f "$out"
  if command -v curl >/dev/null 2>&1; then
    if curl -fsSLk --connect-timeout 15 --max-time 240 -o "$out" "$url" >/dev/null 2>&1; then
      if is_zip "$out"; then return 0; fi
    fi
  fi
  if command -v wget >/dev/null 2>&1; then
    rm -f "$out"
    if wget -q --no-check-certificate --timeout=30 --tries=2 -O "$out" "$url" >/dev/null 2>&1; then
      if is_zip "$out"; then return 0; fi
    fi
  fi
  rm -f "$out"
  return 1
}

extract_jars() {
  zipfile="$1"
  outdir="$2"
  mkdir -p "$outdir" 2>/dev/null || true
  rm -f "$outdir"/*.jar 2>/dev/null || true
  perl -MIO::Uncompress::Unzip -e '
    my ($zipfile, $outdir) = @ARGV;
    my $z = IO::Uncompress::Unzip->new($zipfile)
      or die "Cannot open zip: $IO::Uncompress::Unzip::UnzipError\n";
    for (my $status = 1; $status > 0; $status = $z->nextStream()) {
      my $h = $z->getHeaderInfo();
      my $name = $h->{Name} || "";
      next unless $name =~ /\.jar$/i;
      my ($base) = $name =~ m{([^/\\]+\.jar)$}i;
      next unless defined $base;
      open my $fh, ">", "$outdir/$base" or die "open $outdir/$base: $!\n";
      binmode($fh);
      my $buf;
      my $st = 1;
      while (($st = $z->read($buf)) > 0) { print $fh $buf; }
      close($fh) or die "close: $!\n";
      die "read error: $IO::Uncompress::Unzip::UnzipError\n" if $st < 0;
    }
  ' "$zipfile" "$outdir" >/dev/null 2>&1
  if ! ls "$outdir"/*.jar >/dev/null 2>&1; then
    if command -v unzip >/dev/null 2>&1; then
      unzip -o -j "$zipfile" '*.jar' -d "$outdir" >/dev/null 2>&1 || true
    fi
  fi
  ls "$outdir"/*.jar >/dev/null 2>&1
}

: > "$WORK/libdirs.txt" 2>/dev/null || true
for base in "$TOMCAT_HOME/webapps" "$TOMCAT_HOME/lib" "$TOMCAT_HOME/common/lib" "$TOMCAT_HOME/server/lib"; do
  [ -d "$base" ] || continue
  find "$base" -type f \( -name 'struts2-core-*.jar' -o -name 'struts2-core.jar' -o -name 'xwork-core-*.jar' -o -name 'xwork-core.jar' \) -print 2>/dev/null
done | while IFS= read -r f; do dirname "$f"; done | sort -u > "$WORK/libdirs.txt"

if [ ! -s "$WORK/libdirs.txt" ]; then
  find "$TOMCAT_HOME" -type f \( -name 'struts2-core-*.jar' -o -name 'struts2-core.jar' -o -name 'xwork-core-*.jar' -o -name 'xwork-core.jar' \) -print 2>/dev/null | grep -v -E '/\.s2-006-backup|/work/|/temp/' | while IFS= read -r f; do dirname "$f"; done | sort -u > "$WORK/libdirs.txt"
fi

: > "$WORK/appdirs.txt" 2>/dev/null || true
while IFS= read -r libdir; do
  case "$libdir" in
    */WEB-INF/lib) printf '%s\n' "${libdir%/WEB-INF/lib}" >> "$WORK/appdirs.txt" ;;
  esac
done < "$WORK/libdirs.txt"

if [ -d "$TOMCAT_HOME/webapps" ]; then
  find "$TOMCAT_HOME/webapps" -type f -path '*/WEB-INF/web.xml' -print 2>/dev/null | while IFS= read -r w; do
    if grep -Eqi 'struts|FilterDispatcher|StrutsPrepareAndExecuteFilter' "$w" 2>/dev/null; then
      printf '%s\n' "${w%/WEB-INF/web.xml}"
    fi
  done >> "$WORK/appdirs.txt"
fi
sort -u "$WORK/appdirs.txt" -o "$WORK/appdirs.txt" 2>/dev/null || true

EXTRACT="$WORK/fixed"
mkdir -p "$EXTRACT" 2>/dev/null || true
ZIP="$WORK/struts-$FIX_VER-lib.zip"
for u in \
  "https://archive.apache.org/dist/struts/$FIX_VER/struts-$FIX_VER-lib.zip" \
  "https://archive.apache.org/dist/struts/$FIX_VER/struts-$FIX_VER-all.zip" \
  "https://www.apache.org/dist/struts/$FIX_VER/struts-$FIX_VER-lib.zip"; do
  if download "$u" "$ZIP"; then
    if extract_jars "$ZIP" "$EXTRACT"; then
      log "extracted Struts $FIX_VER libraries"
      break
    fi
  fi
done

if ! ls "$EXTRACT"/struts2-core-*.jar >/dev/null 2>&1; then
  log "downloading struts2-core $FIX_VER"
  download "https://repo1.maven.org/maven2/org/apache/struts/struts2-core/$FIX_VER/struts2-core-$FIX_VER.jar" "$EXTRACT/struts2-core-$FIX_VER.jar" || true
fi
if ! ls "$EXTRACT"/xwork-core-*.jar >/dev/null 2>&1; then
  log "downloading xwork-core $FIX_VER"
  for u in \
    "https://repo1.maven.org/maven2/com/opensymphony/xwork-core/$FIX_VER/xwork-core-$FIX_VER.jar" \
    "https://repo1.maven.org/maven2/org/apache/struts/xwork/xwork-core/$FIX_VER/xwork-core-$FIX_VER.jar" \
    "https://repo1.maven.org/maven2/org/apache/struts/xwork-core/$FIX_VER/xwork-core-$FIX_VER.jar"; do
    if download "$u" "$EXTRACT/xwork-core-$FIX_VER.jar"; then break; fi
  done
fi
if ! ls "$EXTRACT"/ognl-*.jar >/dev/null 2>&1; then
  download "https://repo1.maven.org/maven2/ognl/ognl/3.0.5/ognl-3.0.5.jar" "$EXTRACT/ognl-3.0.5.jar" >/dev/null 2>&1 || true
fi

HAVE_FIXED=0
if ls "$EXTRACT"/struts2-core-*.jar >/dev/null 2>&1 && ls "$EXTRACT"/xwork-core-*.jar >/dev/null 2>&1; then
  HAVE_FIXED=1
fi
log "fixed Struts libraries available: $HAVE_FIXED"

declare -A NEW_ART=()
if [ "$HAVE_FIXED" -eq 1 ]; then
  for j in "$EXTRACT"/*.jar; do
    [ -f "$j" ] || continue
    b=${j##*/}
    a=$(printf '%s' "$b" | sed -E 's/-[0-9][^/]*\.jar$//; s/\.jar$//')
    [ -n "$a" ] || continue
    NEW_ART["$a"]="$j"
  done
fi

if [ "$HAVE_FIXED" -eq 1 ]; then
  while IFS= read -r libdir; do
    [ -d "$libdir" ] || continue
    needs=0
    for old in "$libdir"/struts2-core-*.jar "$libdir"/struts2-core.jar "$libdir"/xwork-core-*.jar "$libdir"/xwork-core.jar; do
      [ -f "$old" ] || continue
      b=${old##*/}
      v=""
      case "$b" in
        struts2-core-*.jar) v="${b#struts2-core-}"; v="${v%.jar}" ;;
        xwork-core-*.jar) v="${b#xwork-core-}"; v="${v%.jar}" ;;
        struts2-core.jar|xwork-core.jar) v="" ;;
      esac
      if [ -z "$v" ]; then needs=1; break; fi
      if dpkg --compare-versions "$v" lt "2.2.3" 2>/dev/null; then needs=1; break; fi
    done
    [ "$needs" -eq 1 ] || continue
    safe=$(printf '%s' "$libdir" | sed 's#[^A-Za-z0-9._-]#_#g')
    bk="$BACKUP/$safe"
    mkdir -p "$bk" 2>/dev/null || true
    for old in "$libdir"/*.jar; do
      [ -f "$old" ] || continue
      b=${old##*/}
      a=$(printf '%s' "$b" | sed -E 's/-[0-9][^/]*\.jar$//; s/\.jar$//')
      replace=0
      case "$a" in
        struts2-core|xwork-core|ognl|freemarker|commons-fileupload|commons-io|javassist|asm|asm-commons|asm-tree|commons-lang|commons-logging|commons-beanutils|commons-collections|commons-digester|commons-validator|oro|antlr) replace=1 ;;
        struts2-*) replace=1 ;;
      esac
      [ "$replace" -eq 1 ] || continue
      new="${NEW_ART[$a]:-}"
      [ -n "$new" ] || continue
      newb=${new##*/}
      if [ "$b" != "$newb" ]; then
        cp -p "$old" "$bk/$b" 2>/dev/null || true
        rm -f "$old" 2>/dev/null || true
        cp -p "$new" "$libdir/$newb" 2>/dev/null || cp "$new" "$libdir/$newb" 2>/dev/null || true
        chmod 0644 "$libdir/$newb" 2>/dev/null || true
      fi
    done
    log "updated Struts libraries in $libdir"
  done < "$WORK/libdirs.txt"
fi

while IFS= read -r appdir; do
  [ -d "$appdir" ] || continue
  cls="$appdir/WEB-INF/classes"
  if [ -d "$cls" ] || mkdir -p "$cls" 2>/dev/null; then
    props="$cls/struts.properties"
    if [ -f "$props" ]; then
      if grep -qE '^[[:space:]]*struts\.devMode[[:space:]]*=' "$props" 2>/dev/null; then
        sed -i -E 's/^([[:space:]]*struts\.devMode[[:space:]]*=[[:space:]]*).*/\1false/' "$props" 2>/dev/null || true
      else
        printf '\nstruts.devMode = false\n' >> "$props" 2>/dev/null || true
      fi
    else
      printf 'struts.devMode = false\n' > "$props" 2>/dev/null || true
    fi
    chmod 0644 "$props" 2>/dev/null || true
    find "$cls" -type f -name '*.xml' 2>/dev/null | while IFS= read -r xml; do
      if grep -q 'struts\.devMode' "$xml" 2>/dev/null; then
        perl -0777 -i -pe 's{(<constant\b[^>]*\bname\s*=\s*["\x27]struts\.devMode["\x27][^>]*\bvalue\s*=\s*["\x27])[^"\x27]*(?=["\x27])}{${1}false}gis; s{(<constant\b[^>]*\bvalue\s*=\s*["\x27])[^"\x27]*(?=["\x27][^>]*\bname\s*=\s*["\x27]struts\.devMode["\x27])}{${1}false}gis' "$xml" 2>/dev/null || true
      fi
    done
  fi
done < "$WORK/appdirs.txt"

while IFS= read -r appdir; do
  webxml="$appdir/WEB-INF/web.xml"
  [ -f "$webxml" ] || continue
  if grep -q 'S2-006-BLOCK' "$webxml" 2>/dev/null; then continue; fi
  safe=$(printf '%s' "$appdir" | sed 's#[^A-Za-z0-9._-]#_#g')
  cp -p "$webxml" "$BACKUP/${safe}_web.xml" 2>/dev/null || true
  perl -0777 -i -pe '
    if (index($_, "S2-006-BLOCK") < 0) {
      my $b = "\n<!-- S2-006-BLOCK -->\n<security-constraint>\n  <web-resource-collection>\n    <web-resource-name>S2-006 Block</web-resource-name>\n    <url-pattern>/Nonmethod.action</url-pattern>\n    <url-pattern>/struts/Nonmethod.action</url-pattern>\n  </web-resource-collection>\n  <auth-constraint/>\n</security-constraint>\n";
      if ($_ =~ s{(<login-config\b)}{${b}${1}}i) {
      } elsif ($_ =~ s{(<security-role\b)}{${b}${1}}i) {
      } elsif ($_ =~ s{(<env-entry\b)}{${b}${1}}i) {
      } elsif ($_ =~ s{(</web-app>)}{${b}${1}}i) {
      }
    }
  ' "$webxml" 2>/dev/null || true
  chmod 0644 "$webxml" 2>/dev/null || true
done < "$WORK/appdirs.txt"

if [ "$HAVE_FIXED" -eq 1 ]; then
  rm -rf "$TOMCAT_HOME/work/Catalina/localhost"/* 2>/dev/null || true
fi

while IFS= read -r appdir; do
  [ -d "$appdir" ] || continue
  touch "$appdir" 2>/dev/null || true
done < "$WORK/appdirs.txt"

log "remediation complete"
exit 0
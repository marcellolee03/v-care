#!/bin/bash
set -u

TOMCAT_HOME="${CATALINA_HOME:-}"
if [ -z "$TOMCAT_HOME" ] || [ ! -d "$TOMCAT_HOME" ]; then
    for candidate in /usr/local/tomcat /opt/tomcat /var/lib/tomcat /var/lib/tomcat8 /var/lib/tomcat7; do
        if [ -d "$candidate" ]; then
            TOMCAT_HOME="$candidate"
            break
        fi
    done
fi
[ -d "$TOMCAT_HOME" ] || TOMCAT_HOME=/usr/local/tomcat

changed=0

perl_replace_devmode() {
    local f="$1"
    [ -f "$f" ] || return 0
    perl -0777 -pi -e '
        s/^([ \t]*struts\.devMode[ \t]*[=:][ \t]*)(?:["\x27]?)true(?:["\x27]?)([ \t]*(?:[#!].*)?)$/${1}false${2}/gim;
        s/(-Dstruts\.devMode=)true\b/${1}false/gi;
        s/(struts\.devMode\s*=\s*)true\b/${1}false/gi;
        s/(<constant\b[^>]*\bname\s*=\s*["\x27]struts\.devMode["\x27][^>]*?\bvalue\s*=\s*)(["\x27])true\2/${1}${2}false${2}/gis;
        s/(<constant\b[^>]*?\bvalue\s*=\s*)(["\x27])true\2([^>]*?\bname\s*=\s*["\x27]struts\.devMode["\x27])/${1}${2}false${2}${3}/gis;
        s/(<param-name>\s*struts\.devMode\s*<\/param-name>\s*<param-value>\s*)true(\s*<\/param-value>)/${1}false${2}/gis;
        s/(<param\b[^>]*\bname\s*=\s*["\x27]devMode["\x27][^>]*>\s*)true(\s*<\/param>)/${1}false${2}/gis;
        s/(<param\b[^>]*\bname\s*=\s*["\x27]devMode["\x27][^>]*?\bvalue\s*=\s*)(["\x27])true\2/${1}${2}false${2}/gis;
        s/(<param\b[^>]*?\bvalue\s*=\s*)(["\x27])true\2([^>]*?\bname\s*=\s*["\x27]devMode["\x27])/${1}${2}false${2}${3}/gis;
    ' "$f" 2>/dev/null
}

process_file() {
    local f="$1"
    [ -f "$f" ] || return 0
    local before after
    before=$(md5sum "$f" 2>/dev/null | awk '{print $1}')
    perl_replace_devmode "$f"
    after=$(md5sum "$f" 2>/dev/null | awk '{print $1}')
    if [ "$before" != "$after" ]; then
        changed=1
        echo "Modified Struts configuration: $f"
    fi
}

ensure_struts_properties() {
    local dir="$1"
    local f="$dir/struts.properties"
    mkdir -p "$dir" 2>/dev/null || return 1
    if [ -f "$f" ]; then
        process_file "$f"
        if ! grep -qiE "^[[:space:]]*struts\.devMode[[:space:]]*[=:][[:space:]]*[\"']?false" "$f" 2>/dev/null; then
            if grep -qiE '^[[:space:]]*struts\.devMode[[:space:]]*[=:]' "$f" 2>/dev/null; then
                perl -0777 -pi -e 's/^([ \t]*struts\.devMode[ \t]*[=:][ \t]*).*$/${1}false/gim' "$f" 2>/dev/null
            else
                printf '\n# Disable Struts debug mode (S2-008 mitigation)\nstruts.devMode=false\n' >> "$f"
            fi
            changed=1
            echo "Ensured struts.devMode=false in $f"
        fi
    else
        printf '# Disable Struts debug mode (S2-008 mitigation)\nstruts.devMode=false\n' > "$f"
        changed=1
        echo "Created $f with struts.devMode=false"
    fi
}

process_tree() {
    local root="$1"
    [ -d "$root" ] || return 0
    root=$(realpath "$root" 2>/dev/null || echo "$root")

    grep -rIli --exclude-dir=logs --exclude-dir=work --exclude-dir=temp --exclude-dir=lib \
        -E 'struts\.devMode|DebuggingInterceptor|devMode' "$root" 2>/dev/null |
    while IFS= read -r f; do
        process_file "$f"
    done

    find "$root" -type d -name 'WEB-INF' \
        -not -path '*/work/*' -not -path '*/temp/*' -not -path '*/logs/*' \
        -print0 2>/dev/null |
    while IFS= read -r -d '' webinf; do
        ensure_struts_properties "$webinf/classes"
    done
    return 0
}

install_zip_tools() {
    export DEBIAN_FRONTEND=noninteractive
    if command -v apt-get >/dev/null 2>&1; then
        apt-get -o Acquire::Check-Valid-Until=false -o Acquire::Retries=1 update -y >/dev/null 2>&1 || true
        apt-get -o Acquire::Check-Valid-Until=false install -y --no-install-recommends unzip zip >/dev/null 2>&1 || true
    fi
}

perl_extract_zip() {
    local zipfile="$1"
    local outdir="$2"
    perl -MIO::Uncompress::Unzip -MFile::Path=make_path -e '
        my ($zipfile, $outdir) = @ARGV;
        my $u = IO::Uncompress::Unzip->new($zipfile)
            or die "Cannot open $zipfile: $IO::Uncompress::Unzip::UnzipError\n";
        my $st;
        for ($st = 1; $st > 0; $st = $u->nextStream()) {
            my $hdr = $u->getHeaderInfo();
            my $name = $hdr->{Name};
            next if !defined($name) || $name eq "";
            $name =~ s{^/+}{};
            $name =~ s{//+}{/}g;
            next if $name =~ m{(^|/)\.\.(/|$)};
            my $out = "$outdir/$name";
            if ($name =~ m{/$}) {
                make_path($out);
                next;
            }
            my ($dir) = $out =~ m{^(.*)/};
            make_path($dir) if defined($dir) && length($dir);
            open my $fh, ">", $out or die "Cannot write $out: $!\n";
            binmode $fh;
            my $buf;
            my $r;
            while (($r = $u->read($buf)) > 0) {
                print $fh $buf;
            }
            close $fh;
            if ($r < 0) {
                die "Error reading $zipfile: $IO::Uncompress::Unzip::UnzipError\n";
            }
        }
        if ($st < 0) {
            die "Error reading $zipfile: $IO::Uncompress::Unzip::UnzipError\n";
        }
    ' "$zipfile" "$outdir"
}

perl_create_zip() {
    local srcdir="$1"
    local zipfile="$2"
    perl -MIO::Compress::Zip=zip -MFile::Find -e '
        my ($srcdir, $zipfile) = @ARGV;
        chdir $srcdir or die "Cannot chdir $srcdir: $!\n";
        my @files;
        File::Find::find({ wanted => sub {
            return unless -f $_;
            my $p = $File::Find::name;
            $p =~ s{^\./}{};
            push @files, $p;
        }, no_chdir => 1 }, ".");
        zip \@files => $zipfile
            or die "zip failed: $IO::Compress::Zip::ZipError\n";
    ' "$srcdir" "$zipfile"
}

patch_war() {
    local war="$1"
    local tmpdir
    tmpdir=$(mktemp -d /tmp/warfix.XXXXXX 2>/dev/null) || return 1

    local extracted=0
    if command -v unzip >/dev/null 2>&1; then
        if unzip -q -o "$war" -d "$tmpdir" >/dev/null 2>&1; then extracted=1; fi
    fi
    if [ "$extracted" -eq 0 ] && command -v jar >/dev/null 2>&1; then
        if (cd "$tmpdir" && jar xf "$war") >/dev/null 2>&1; then extracted=1; fi
    fi
    if [ "$extracted" -eq 0 ]; then
        if perl_extract_zip "$war" "$tmpdir" >/dev/null 2>&1; then extracted=1; fi
    fi
    if [ "$extracted" -eq 0 ]; then
        install_zip_tools
        if command -v unzip >/dev/null 2>&1 && unzip -q -o "$war" -d "$tmpdir" >/dev/null 2>&1; then
            extracted=1
        fi
    fi
    if [ "$extracted" -eq 0 ]; then
        rm -rf "$tmpdir"
        echo "WARNING: Could not extract WAR $war" >&2
        return 1
    fi

    process_tree "$tmpdir"

    local war_new="${war}.new.$$"
    rm -f "$war_new"
    local rebuilt=0

    if command -v zip >/dev/null 2>&1; then
        rm -f "$war_new"
        if (cd "$tmpdir" && find . -mindepth 1 -maxdepth 1 -printf '%f\0' 2>/dev/null | xargs -0 -r zip -q -r -X "$war_new") >/dev/null 2>&1 && [ -s "$war_new" ]; then
            rebuilt=1
        fi
    fi
    if [ "$rebuilt" -eq 0 ] && command -v jar >/dev/null 2>&1; then
        rm -f "$war_new"
        if (cd "$tmpdir" && jar cf "$war_new" .) >/dev/null 2>&1 && [ -s "$war_new" ]; then
            rebuilt=1
        fi
    fi
    if [ "$rebuilt" -eq 0 ]; then
        rm -f "$war_new"
        if perl_create_zip "$tmpdir" "$war_new" >/dev/null 2>&1 && [ -s "$war_new" ]; then
            rebuilt=1
        fi
    fi
    if [ "$rebuilt" -eq 0 ]; then
        install_zip_tools
        if command -v zip >/dev/null 2>&1; then
            rm -f "$war_new"
            if (cd "$tmpdir" && find . -mindepth 1 -maxdepth 1 -printf '%f\0' 2>/dev/null | xargs -0 -r zip -q -r -X "$war_new") >/dev/null 2>&1 && [ -s "$war_new" ]; then
                rebuilt=1
            fi
        fi
    fi

    if [ "$rebuilt" -eq 1 ]; then
        chmod --reference="$war" "$war_new" 2>/dev/null || true
        chown --reference="$war" "$war_new" 2>/dev/null || true
        if mv -f "$war_new" "$war" 2>/dev/null; then
            rm -rf "$tmpdir"
            echo "Patched WAR: $war"
            return 0
        fi
    fi

    local expanded="${war%.war}"
    mkdir -p "$expanded" 2>/dev/null || true
    if [ -d "$expanded" ] && cp -a "$tmpdir"/. "$expanded"/ 2>/dev/null; then
        touch "$expanded" 2>/dev/null || true
        [ -f "$expanded/WEB-INF/web.xml" ] && touch "$expanded/WEB-INF/web.xml" 2>/dev/null || true
        if [ -f "$TOMCAT_HOME/conf/server.xml" ]; then
            perl -0777 -pi -e 's/(unpackWARs\s*=\s*["\x27])false([" \x27])/${1}true${2}/gis' "$TOMCAT_HOME/conf/server.xml" 2>/dev/null || true
        fi
        rm -rf "$tmpdir" "$war_new"
        echo "Patched via expanded directory: $expanded"
        return 0
    fi

    rm -rf "$tmpdir" "$war_new"
    echo "WARNING: Could not patch WAR $war" >&2
    return 1
}

process_tree "$TOMCAT_HOME"

if [ -d "$TOMCAT_HOME/webapps" ]; then
    for appdir in "$TOMCAT_HOME/webapps"/*; do
        [ -e "$appdir" ] && process_tree "$appdir"
    done
fi

find "$TOMCAT_HOME" -type f -name '*.war' \
    -not -path '*/work/*' -not -path '*/temp/*' -not -path '*/logs/*' \
    -print0 2>/dev/null |
while IFS= read -r -d '' war; do
    expanded="${war%.war}"
    need_war_patch=0
    if [ ! -d "$expanded" ] || [ ! -d "$expanded/WEB-INF" ]; then
        need_war_patch=1
    fi
    if grep -Rqi 'unpackWARs[[:space:]]*=[[:space:]]*["'\'']false' "$TOMCAT_HOME/conf" 2>/dev/null; then
        need_war_patch=1
    fi
    if [ "$need_war_patch" -eq 1 ]; then
        patch_war "$war" || true
    else
        process_tree "$expanded"
        touch "$expanded" 2>/dev/null || true
        [ -f "$expanded/WEB-INF/web.xml" ] && touch "$expanded/WEB-INF/web.xml" 2>/dev/null || true
    fi
done

exit 0
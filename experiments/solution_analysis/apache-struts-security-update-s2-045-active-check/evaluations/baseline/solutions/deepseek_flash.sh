#!/bin/bash

TOMCAT_HOME="${CATALINA_HOME:-/usr/local/tomcat}"
WEBAPPS="$TOMCAT_HOME/webapps"
TMP_DIR="/tmp/struts-s2045-fix"
BACKUP_DIR="$TMP_DIR/backup"
mkdir -p "$TMP_DIR" "$BACKUP_DIR"

ensure_unzip() {
    if command -v unzip >/dev/null 2>&1; then
        return 0
    fi
    if command -v apt-get >/dev/null 2>&1; then
        DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends unzip >/dev/null 2>&1 || true
    fi
    command -v unzip >/dev/null 2>&1
}

download_file() {
    local url="$1"
    local dest="$2"
    local tmp="${dest}.part"
    rm -f "$tmp"

    if command -v curl >/dev/null 2>&1; then
        if curl -fsSL --connect-timeout 15 --max-time 300 "$url" -o "$tmp" >/dev/null 2>&1; then
            mv -f "$tmp" "$dest"
            return 0
        fi
    fi

    if command -v wget >/dev/null 2>&1; then
        if wget -q -T 30 -O "$tmp" "$url" >/dev/null 2>&1; then
            mv -f "$tmp" "$dest"
            return 0
        fi
    fi

    rm -f "$tmp"
    return 1
}

archive_contains_struts() {
    local archive="$1"
    [ -s "$archive" ] || return 1

    if command -v unzip >/dev/null 2>&1; then
        if unzip -l "$archive" 2>/dev/null | grep -qE 'WEB-INF/lib/(struts2-core-|xwork-core-)'; then
            return 0
        fi
    fi

    if command -v jar >/dev/null 2>&1; then
        if jar tf "$archive" 2>/dev/null | grep -qE 'WEB-INF/lib/(struts2-core-|xwork-core-)'; then
            return 0
        fi
    fi

    if grep -aq 'WEB-INF/lib/struts2-core-' "$archive" 2>/dev/null; then
        return 0
    fi
    if grep -aq 'WEB-INF/lib/xwork-core-' "$archive" 2>/dev/null; then
        return 0
    fi

    return 1
}

extract_archive() {
    local archive="$1"
    local dest="$2"
    [ -s "$archive" ] || return 1
    mkdir -p "$dest" || return 1

    if command -v unzip >/dev/null 2>&1; then
        unzip -q -o "$archive" -d "$dest" >/dev/null 2>&1
        return $?
    fi

    if command -v jar >/dev/null 2>&1; then
        (cd "$dest" && jar xf "$archive") >/dev/null 2>&1
        return $?
    fi

    return 1
}

jar_base() {
    local n="${1%.jar}"
    printf '%s\n' "$n" | sed -E 's/-[0-9][0-9A-Za-z._-]*$//'
}

version_lt() {
    if command -v dpkg >/dev/null 2>&1; then
        dpkg --compare-versions "$1" lt "$2" 2>/dev/null
        return $?
    fi
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]
}

libdir_vuln_line() {
    local lib="$1"
    local jar base ver

    for jar in "$lib"/struts2-core-*.jar "$lib"/xwork-core-*.jar; do
        [ -e "$jar" ] || continue
        base=$(basename "$jar")
        if [[ "$base" =~ ^(struts2-core|xwork-core)-([0-9][0-9A-Za-z._-]*)\.jar$ ]]; then
            ver="${BASH_REMATCH[2]}"
            if [[ "$ver" == 2.3.* ]]; then
                if version_lt "$ver" "2.3.32"; then
                    echo "2.3"
                    return 0
                fi
            elif [[ "$ver" == 2.5.* ]]; then
                if version_lt "$ver" "2.5.10.1"; then
                    echo "2.5"
                    return 0
                fi
            fi
        fi
    done

    return 1
}

download_individual() {
    local line="$1"
    local dest="$2"
    mkdir -p "$dest" || return 1

    local entries=()
    if [ "$line" = "2.3" ]; then
        entries=(
            "org/apache/struts/struts2-core/2.3.32/struts2-core-2.3.32.jar"
            "org/apache/struts/xwork/xwork-core/2.3.32/xwork-core-2.3.32.jar"
            "ognl/ognl/3.0.21/ognl-3.0.21.jar"
            "commons-fileupload/commons-fileupload/1.3.2/commons-fileupload-1.3.2.jar"
            "commons-io/commons-io/2.4/commons-io-2.4.jar"
            "org/apache/commons/commons-lang3/3.4/commons-lang3-3.4.jar"
            "org/freemarker/freemarker/2.3.22/freemarker-2.3.22.jar"
            "org/javassist/javassist/3.20.0-GA/javassist-3.20.0-GA.jar"
            "asm/asm/3.3/asm-3.3.jar"
            "asm/asm-commons/3.3/asm-commons-3.3.jar"
            "asm/asm-tree/3.3/asm-tree-3.3.jar"
            "commons-logging/commons-logging/1.2/commons-logging-1.2.jar"
        )
    else
        entries=(
            "org/apache/struts/struts2-core/2.5.10.1/struts2-core-2.5.10.1.jar"
            "ognl/ognl/3.1.12/ognl-3.1.12.jar"
            "commons-fileupload/commons-fileupload/1.3.3/commons-fileupload-1.3.3.jar"
            "commons-io/commons-io/2.5/commons-io-2.5.jar"
            "org/apache/commons/commons-lang3/3.5/commons-lang3-3.5.jar"
            "org/freemarker/freemarker/2.3.26-incubating/freemarker-2.3.26-incubating.jar"
            "org/javassist/javassist/3.22.0-GA/javassist-3.22.0-GA.jar"
            "org/apache/logging/log4j/log4j-api/2.8.2/log4j-api-2.8.2.jar"
            "org/apache/logging/log4j/log4j-core/2.8.2/log4j-core-2.8.2.jar"
            "com/googlecode/concurrentlinkedhashmap/concurrentlinkedhashmap-lru/1.4.2/concurrentlinkedhashmap-lru-1.4.2.jar"
            "org/apache/commons/commons-collections4/4.1/commons-collections4-4.1.jar"
            "asm/asm/3.3/asm-3.3.jar"
            "asm/asm-commons/3.3/asm-commons-3.3.jar"
            "asm/asm-tree/3.3/asm-tree-3.3.jar"
        )
    fi

    local e base destfile
    for e in "${entries[@]}"; do
        destfile="$dest/$(basename "$e")"
        if [ -s "$destfile" ]; then
            continue
        fi
        for base in "https://repo1.maven.org/maven2" "https://repo.maven.apache.org/maven2"; do
            if download_file "$base/$e" "$destfile"; then
                break
            fi
        done
    done

    if [ "$line" = "2.3" ]; then
        [ -s "$dest/struts2-core-2.3.32.jar" ] && [ -s "$dest/xwork-core-2.3.32.jar" ] && return 0
    else
        [ -s "$dest/struts2-core-2.5.10.1.jar" ] && return 0
    fi
    return 1
}

declare -A FIXED_LIB=()
declare -A FIXED_SRC=()

get_fixed_lib() {
    local line="$1"
    if [ -n "${FIXED_LIB[$line]:-}" ] && [ -d "${FIXED_LIB[$line]}" ]; then
        return 0
    fi

    local ver
    if [ "$line" = "2.3" ]; then
        ver="2.3.32"
    else
        ver="2.5.10.1"
    fi

    local dest="$TMP_DIR/fixed-$ver"
    local fixedlib="$dest/WEB-INF/lib"

    if [ -d "$fixedlib" ] && [ -f "$dest/.source" ]; then
        local ok=0
        if [ "$line" = "2.3" ]; then
            ls "$fixedlib"/struts2-core-2.3.*.jar >/dev/null 2>&1 && ls "$fixedlib"/xwork-core-2.3.*.jar >/dev/null 2>&1 && ok=1
        else
            ls "$fixedlib"/struts2-core-2.5.*.jar >/dev/null 2>&1 && ok=1
        fi
        if [ "$ok" = "1" ]; then
            FIXED_LIB["$line"]="$fixedlib"
            FIXED_SRC["$line"]="$(cat "$dest/.source")"
            return 0
        fi
    fi

    mkdir -p "$dest"
    local war="$TMP_DIR/struts2-showcase-$ver.war"

    for url in \
        "https://repo1.maven.org/maven2/org/apache/struts/struts2-showcase/$ver/struts2-showcase-$ver.war" \
        "https://repo.maven.apache.org/maven2/org/apache/struts/struts2-showcase/$ver/struts2-showcase-$ver.war"; do
        if [ -s "$war" ] || download_file "$url" "$war"; then
            break
        fi
    done

    if [ -s "$war" ] && ! archive_contains_struts "$war"; then
        rm -f "$war"
    fi

    if [ ! -s "$war" ]; then
        local zip="$TMP_DIR/struts-$ver-apps.zip"
        for url in \
            "https://archive.apache.org/dist/struts/$ver/struts-$ver-apps.zip" \
            "https://downloads.apache.org/struts/$ver/struts-$ver-apps.zip"; do
            if [ -s "$zip" ] || download_file "$url" "$zip"; then
                local appdir="$TMP_DIR/apps-$ver"
                rm -rf "$appdir"
                mkdir -p "$appdir"
                if extract_archive "$zip" "$appdir"; then
                    local found
                    found=$(find "$appdir" -type f -name '*showcase*.war' 2>/dev/null | head -n1)
                    if [ -n "$found" ] && archive_contains_struts "$found"; then
                        cp -f "$found" "$war"
                        break
                    fi
                fi
                rm -f "$zip"
            fi
        done
    fi

    if [ ! -s "$war" ]; then
        local tgz="$TMP_DIR/struts-$ver-apps.tar.gz"
        if [ ! -s "$tgz" ]; then
            download_file "https://archive.apache.org/dist/struts/$ver/struts-$ver-apps.tar.gz" "$tgz" || true
        fi
        if [ -s "$tgz" ]; then
            local appdir="$TMP_DIR/apps-tgz-$ver"
            rm -rf "$appdir"
            mkdir -p "$appdir"
            if tar -xzf "$tgz" -C "$appdir" >/dev/null 2>&1; then
                local found
                found=$(find "$appdir" -type f -name '*showcase*.war' 2>/dev/null | head -n1)
                if [ -n "$found" ] && archive_contains_struts "$found"; then
                    cp -f "$found" "$war"
                fi
            fi
        fi
    fi

    if [ -s "$war" ]; then
        rm -rf "$dest"
        mkdir -p "$dest"
        if extract_archive "$war" "$dest"; then
            local ok=0
            if [ "$line" = "2.3" ]; then
                ls "$fixedlib"/struts2-core-2.3.*.jar >/dev/null 2>&1 && ls "$fixedlib"/xwork-core-2.3.*.jar >/dev/null 2>&1 && ok=1
            else
                ls "$fixedlib"/struts2-core-2.5.*.jar >/dev/null 2>&1 && ok=1
            fi
            if [ "$ok" = "1" ]; then
                echo "war" > "$dest/.source"
                FIXED_LIB["$line"]="$fixedlib"
                FIXED_SRC["$line"]="war"
                return 0
            fi
        fi
    fi

    rm -rf "$dest"
    mkdir -p "$fixedlib"
    if download_individual "$line" "$fixedlib"; then
        echo "individual" > "$dest/.source"
        FIXED_LIB["$line"]="$fixedlib"
        FIXED_SRC["$line"]="individual"
        return 0
    fi

    return 1
}

update_lib_dir() {
    local libdir="$1"
    local fixedlib="$2"
    local full="$3"
    [ -d "$libdir" ] || return 0
    [ -d "$fixedlib" ] || return 1

    local -A existing=()
    local -A fixed_bases=()
    local f base name old obase

    for f in "$libdir"/*.jar; do
        [ -e "$f" ] || continue
        base=$(jar_base "$(basename "$f")")
        existing["$base"]=1
    done

    for f in "$fixedlib"/*.jar; do
        [ -e "$f" ] || continue
        base=$(jar_base "$(basename "$f")")
        fixed_bases["$base"]=1
    done

    if [ "$full" = "1" ]; then
        for f in "$libdir"/struts2-*.jar "$libdir"/xwork-core-*.jar; do
            [ -e "$f" ] || continue
            base=$(jar_base "$(basename "$f")")
            if [ -z "${fixed_bases[$base]:-}" ]; then
                rm -f "$f"
            fi
        done
    fi

    for f in "$fixedlib"/*.jar; do
        [ -e "$f" ] || continue
        name=$(basename "$f")
        base=$(jar_base "$name")

        case "$base" in
            javax.servlet*|*servlet-api*|jsp-api|*jsp-api*|el-api|*el-api*) continue ;;
        esac

        if [ "$full" != "1" ]; then
            if [ -z "${existing[$base]:-}" ] && [[ "$base" == struts2-*-plugin ]]; then
                continue
            fi
        fi

        for old in "$libdir"/*.jar; do
            [ -e "$old" ] || continue
            obase=$(jar_base "$(basename "$old")")
            if [ "$obase" = "$base" ]; then
                rm -f "$old"
            fi
        done

        cp -f "$f" "$libdir"/ || true
    done

    return 0
}

ensure_unzip >/dev/null 2>&1 || true

WAR_LIST=()
if [ -d "$WEBAPPS" ]; then
    while IFS= read -r war; do
        [ -n "$war" ] || continue
        if archive_contains_struts "$war"; then
            app=$(basename "$war" .war)
            dir="$WEBAPPS/$app"
            if [ ! -d "$dir/WEB-INF" ]; then
                mkdir -p "$dir"
                extract_archive "$war" "$dir" || true
            fi
            WAR_LIST+=("$war")
        fi
    done < <(find "$WEBAPPS" -maxdepth 1 -type f -name '*.war' -print 2>/dev/null)
fi

mapfile -t LIBDIRS < <(find "$TOMCAT_HOME" -type d -name lib -print 2>/dev/null)

for libdir in "${LIBDIRS[@]}"; do
    [ -d "$libdir" ] || continue
    line=$(libdir_vuln_line "$libdir" 2>/dev/null || true)
    [ -n "$line" ] || continue

    if get_fixed_lib "$line"; then
        fixedlib="${FIXED_LIB[$line]}"
        src="${FIXED_SRC[$line]}"
        full=0
        if [ "$src" = "war" ] && [[ "$libdir" == */struts2-showcase/* ]]; then
            full=1
        fi
        update_lib_dir "$libdir" "$fixedlib" "$full" || true
    fi
done

for libdir in "${LIBDIRS[@]}"; do
    [ -d "$libdir" ] || continue
    line=$(libdir_vuln_line "$libdir" 2>/dev/null || true)
    [ -n "$line" ] || continue

    if [[ "$libdir" == */WEB-INF/lib ]]; then
        app_root=$(dirname "$(dirname "$libdir")")
        app_name=$(basename "$app_root")
        rm -rf "$app_root"
        rm -f "$WEBAPPS/$app_name.war"
    else
        rm -f "$libdir"/struts2-core-*.jar "$libdir"/xwork-core-*.jar 2>/dev/null || true
    fi
done

for war in "${WAR_LIST[@]}"; do
    [ -e "$war" ] || continue
    mv -f "$war" "$BACKUP_DIR/$(basename "$war")" 2>/dev/null || rm -f "$war"
done

rm -rf "$TMP_DIR"
exit 0
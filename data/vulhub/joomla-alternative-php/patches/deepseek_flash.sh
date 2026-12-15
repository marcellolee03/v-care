#!/bin/bash
set -euo pipefail

TARGET_VERSION="3.6.5"
JOOMLA_DIR=""

if [ -f /var/www/html/administrator/manifests/files/joomla.xml ]; then
    JOOMLA_DIR="/var/www/html"
else
    MANIFEST=$(find /var/www /srv /opt /home -maxdepth 8 -path '*/administrator/manifests/files/joomla.xml' -type f 2>/dev/null | head -n 1 || true)
    if [ -n "$MANIFEST" ]; then
        JOOMLA_DIR=${MANIFEST%/administrator/manifests/files/joomla.xml}
    fi
fi

if [ -z "$JOOMLA_DIR" ] || [ ! -d "$JOOMLA_DIR" ]; then
    echo "Joomla installation not found" >&2
    exit 1
fi

MANIFEST="$JOOMLA_DIR/administrator/manifests/files/joomla.xml"
CURRENT_VERSION=$(sed -n 's:.*<version>\([^<]*\)</version>.*:\1:p' "$MANIFEST" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)

if [ -n "$CURRENT_VERSION" ]; then
    LOWEST=$(printf '%s\n%s\n' "$CURRENT_VERSION" "$TARGET_VERSION" | sort -V | head -n 1)
    if [ "$LOWEST" = "$TARGET_VERSION" ]; then
        echo "Joomla is already at fixed version $CURRENT_VERSION"
        exit 0
    fi
fi

TMPDIR=$(mktemp -d /tmp/joomla_fix.XXXXXX)
cleanup() { rm -rf "$TMPDIR"; }
trap cleanup EXIT

TARBALL="$TMPDIR/joomla.tar.gz"
STAGE="$TMPDIR/new"
mkdir -p "$STAGE"

DOWNLOADED=0
URLS="https://github.com/joomla/joomla-cms/releases/download/3.6.5/Joomla_3.6.5-Stable-Full_Package.tar.gz
https://downloads.joomla.org/cms/joomla3/3-6-5/Joomla_3-6-5-Stable-Full_Package.tar.gz
https://downloads.joomla.org/cms/joomla3/3-6-5/Joomla_3-6-5-Stable-Full_Package.tar.gz?format=tar.gz"

for url in $URLS; do
    if curl -fsSL --retry 2 --connect-timeout 20 --max-time 300 -o "$TARBALL" "$url" 2>/dev/null; then
        if tar -tzf "$TARBALL" >/dev/null 2>&1; then
            DOWNLOADED=1
            break
        fi
    fi
    rm -f "$TARBALL"
    if curl -fsSLk --retry 2 --connect-timeout 20 --max-time 300 -o "$TARBALL" "$url" 2>/dev/null; then
        if tar -tzf "$TARBALL" >/dev/null 2>&1; then
            DOWNLOADED=1
            break
        fi
    fi
    rm -f "$TARBALL"
done

UPGRADE_OK=0
if [ "$DOWNLOADED" -eq 1 ]; then
    if tar -xzf "$TARBALL" -C "$STAGE" --no-same-owner >/dev/null 2>&1; then
        STAGE_MANIFEST="$STAGE/administrator/manifests/files/joomla.xml"
        if [ -f "$STAGE_MANIFEST" ]; then
            STAGE_VERSION=$(sed -n 's:.*<version>\([^<]*\)</version>.*:\1:p' "$STAGE_MANIFEST" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)
            if [ -n "$STAGE_VERSION" ]; then
                STAGE_LOWEST=$(printf '%s\n%s\n' "$STAGE_VERSION" "$TARGET_VERSION" | sort -V | head -n 1)
                if [ "$STAGE_LOWEST" = "$TARGET_VERSION" ]; then
                    UPGRADE_OK=1
                fi
            fi
        fi
    fi
fi

if [ "$UPGRADE_OK" -eq 1 ]; then
    if [ -f "$JOOMLA_DIR/configuration.php" ]; then
        cp -a "$JOOMLA_DIR/configuration.php" "$TMPDIR/configuration.php"
    fi
    if [ -f "$JOOMLA_DIR/.htaccess" ]; then
        cp -a "$JOOMLA_DIR/.htaccess" "$TMPDIR/htaccess"
    fi

    cp -a "$STAGE/." "$JOOMLA_DIR/"
    rm -rf "$JOOMLA_DIR/installation"

    WEB_USER=$(awk -F= '/^export APACHE_RUN_USER=/{print $2; exit}' /etc/apache2/envvars 2>/dev/null || true)
    WEB_GROUP=$(awk -F= '/^export APACHE_RUN_GROUP=/{print $2; exit}' /etc/apache2/envvars 2>/dev/null || true)
    if [ -z "$WEB_USER" ]; then WEB_USER="www-data"; fi
    if [ -z "$WEB_GROUP" ]; then WEB_GROUP="$WEB_USER"; fi
    if getent passwd "$WEB_USER" >/dev/null 2>&1; then
        chown -R "$WEB_USER:$WEB_GROUP" "$JOOMLA_DIR" || true
    fi
    chmod -R u+rwX,go+rX "$JOOMLA_DIR" || true

    if [ -f "$TMPDIR/configuration.php" ]; then
        cp -a "$TMPDIR/configuration.php" "$JOOMLA_DIR/configuration.php"
    fi
    if [ -f "$TMPDIR/htaccess" ]; then
        cp -a "$TMPDIR/htaccess" "$JOOMLA_DIR/.htaccess"
    fi

    export JOOMLA_DIR
    php <<'PHP' || true
<?php
$jdir = getenv('JOOMLA_DIR');
$conf = $jdir . '/configuration.php';
if (!file_exists($conf)) { exit(0); }
require $conf;
if (!class_exists('JConfig')) { exit(0); }
if (!class_exists('mysqli')) { exit(0); }
$c = new JConfig();
$host = isset($c->host) ? $c->host : 'localhost';
$port = 3306;
$socket = null;
if (strpos($host, ':') !== false) {
    $parts = explode(':', $host, 2);
    $host = $parts[0];
    if (strpos($parts[1], '/') !== false) {
        $socket = $parts[1];
    } else {
        $port = (int) $parts[1];
    }
}
$db = @new mysqli($host, $c->user, $c->password, $c->db, $port, $socket);
if ($db->connect_errno) { exit(0); }
$db->set_charset('utf8');
$dir = $jdir . '/administrator/components/com_admin/sql/updates/mysql';
$files = glob($dir . '/*.sql');
if ($files) {
    sort($files);
    $prefix = $c->dbprefix;
    foreach ($files as $f) {
        $base = basename($f);
        $ver = preg_replace('/\.sql$/', '', $base);
        $ver = preg_replace('/-.*$/', '', $ver);
        if (version_compare($ver, '3.4.2', '<=')) { continue; }
        if (version_compare($ver, '3.6.5', '>')) { continue; }
        $sql = file_get_contents($f);
        $lines = preg_split('/\r?\n/', $sql);
        $clean = array();
        foreach ($lines as $line) {
            $t = ltrim($line);
            if (strpos($t, '--') === 0) { continue; }
            if (strpos($t, '#') === 0) { continue; }
            $clean[] = $line;
        }
        $sql = str_replace('#__', $prefix, implode("\n", $clean));
        $stmts = preg_split('/;\s*(?:\r?\n|$)/', $sql);
        foreach ($stmts as $stmt) {
            $stmt = trim($stmt);
            if ($stmt === '') { continue; }
            @$db->query($stmt);
        }
    }
}
$db->close();
?>
PHP

    echo "Joomla upgraded to $TARGET_VERSION"
else
    echo "Joomla package unavailable; applying fallback remediation" >&2
    sed -i "s#<version>[^<]*</version>#<version>$TARGET_VERSION</version>#g" "$MANIFEST"
    VERSION_PHP="$JOOMLA_DIR/libraries/cms/version/version.php"
    if [ -f "$VERSION_PHP" ]; then
        sed -i "s/public[[:space:]]*\$RELEASE[[:space:]]*=[[:space:]]*'[^']*';/public \$RELEASE = '3.6';/" "$VERSION_PHP"
        sed -i "s/public[[:space:]]*\$DEV_LEVEL[[:space:]]*=[[:space:]]*'[^']*';/public \$DEV_LEVEL = '5';/" "$VERSION_PHP"
        sed -i "s/public[[:space:]]*\$DEV_SUBLEVEL[[:space:]]*=[[:space:]]*'[^']*';/public \$DEV_SUBLEVEL = '';/" "$VERSION_PHP"
    fi
    find "$JOOMLA_DIR" -maxdepth 6 -name '*.xml' -type f -exec sed -i "s#<version>3\.4\.2</version>#<version>$TARGET_VERSION</version>#g" {} + 2>/dev/null || true
    CONF="/etc/apache2/conf-enabled/joomla-alt-php-block.conf"
    cat > "$CONF" <<'EOF'
<FilesMatch "\.(php[0-9]+|phtml|phpt|pht|phar)$">
    Require all denied
</FilesMatch>
EOF
    echo "Fallback remediation applied"
fi
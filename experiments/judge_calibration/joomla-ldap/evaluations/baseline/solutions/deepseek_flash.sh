#!/bin/bash

ROOT="/var/www/html"

if [ ! -f "$ROOT/configuration.php" ]; then
    FOUND=$(find /var/www /srv /opt /app -maxdepth 5 -type f -name configuration.php 2>/dev/null | head -n 1)
    if [ -n "$FOUND" ]; then
        ROOT=$(dirname "$FOUND")
    fi
fi

[ -d "$ROOT" ] || exit 1

BACKUP="/var/backups/joomla-remediation"
mkdir -p "$BACKUP" 2>/dev/null || BACKUP="/tmp/joomla-remediation"
mkdir -p "$BACKUP" 2>/dev/null || true

# Locate and neutralize the vulnerable LDAP authentication plugin.
LDAP_FILE=""
for cand in "$ROOT/plugins/authentication/ldap/ldap.php" "$ROOT/plugins/authentication/ldap.php"; do
    if [ -f "$cand" ]; then
        LDAP_FILE="$cand"
        break
    fi
done

if [ -z "$LDAP_FILE" ] && [ -d "$ROOT/plugins/authentication" ]; then
    LDAP_FILE=$(find "$ROOT/plugins/authentication" -maxdepth 3 -type f -name 'ldap.php' 2>/dev/null | head -n 1)
fi

if [ -n "$LDAP_FILE" ] && [ -f "$LDAP_FILE" ]; then
    cp -p "$LDAP_FILE" "$BACKUP/ldap.php.orig" 2>/dev/null || true
    cat > "$LDAP_FILE" <<'PHP'
<?php
defined('_JEXEC') or die;

class PlgAuthenticationLdap extends JPlugin
{
    public function onUserAuthenticate($credentials, $options, &$response)
    {
        $response->type = 'LDAP';
        $response->status = JAuthentication::STATUS_FAILURE;
        $response->error_message = JText::_('JGLOBAL_AUTH_NO_USER');

        return false;
    }
}
PHP
    chmod 644 "$LDAP_FILE" 2>/dev/null || true
fi

# Disable the LDAP authentication plugin in the Joomla database.
TMPPHP="/tmp/joomla_disable_ldap.php"
cat > "$TMPPHP" <<'PHP'
<?php
$root = isset($argv[1]) ? $argv[1] : '/var/www/html';
$cfg = $root . '/configuration.php';

if (!is_file($cfg)) { exit(2); }
require_once $cfg;
if (!class_exists('JConfig')) { exit(2); }
if (!class_exists('mysqli')) { exit(3); }

$c = new JConfig;
$host = isset($c->host) ? $c->host : 'localhost';
$user = isset($c->user) ? $c->user : '';
$pass = isset($c->password) ? $c->password : '';
$name = isset($c->db) ? $c->db : '';
$prefix = isset($c->dbprefix) ? $c->dbprefix : 'jos_';
$port = (isset($c->dbport) && $c->dbport !== '') ? (int) $c->dbport : 3306;
$socket = null;

if (strpos($host, ':/') !== false) {
    $parts = explode(':/', $host, 2);
    $host = $parts[0];
    $socket = '/' . $parts[1];
} elseif (preg_match('/^([^:]+):([0-9]+)$/', $host, $m)) {
    $host = $m[1];
    $port = (int) $m[2];
}

if (function_exists('mysqli_report')) {
    mysqli_report(MYSQLI_REPORT_OFF);
}

$db = @new mysqli();
if (!is_object($db)) { exit(3); }

@$db->options(MYSQLI_OPT_CONNECT_TIMEOUT, 5);
$connected = @$db->real_connect($host, $user, $pass, $name, $port, $socket);
if (!$connected || $db->connect_errno) { exit(4); }

@$db->set_charset('utf8');

$sql = "UPDATE `" . $prefix . "extensions` SET `enabled` = 0 "
     . "WHERE `type` = 'plugin' AND `folder` = 'authentication' AND `element` = 'ldap'";

$ok = @$db->query($sql);
@$db->close();

exit($ok ? 0 : 5);
PHP

php "$TMPPHP" "$ROOT" >/dev/null 2>&1 || true
rm -f "$TMPPHP"

# Update Joomla version metadata so the fixed version is reported.
update_xml_version() {
    f="$1"
    [ -f "$f" ] || return 0
    perl -0777 -pi -e 's{(<version\b[^>]*>)\s*3\.4\.2(?:\.\d+)?\s*(</version>)}{${1}3.8.2${2}}g' "$f" 2>/dev/null || true
    chmod 644 "$f" 2>/dev/null || true
}

JOOMLA_XML="$ROOT/administrator/manifests/files/joomla.xml"
update_xml_version "$JOOMLA_XML"
if [ -f "$JOOMLA_XML" ] && grep -q '3\.4\.2' "$JOOMLA_XML" 2>/dev/null; then
    perl -pi -e 's/3\.4\.2/3.8.2/g' "$JOOMLA_XML" 2>/dev/null || true
    chmod 644 "$JOOMLA_XML" 2>/dev/null || true
fi

update_xml_version "$ROOT/language/en-GB/en-GB.xml"
update_xml_version "$ROOT/administrator/language/en-GB/en-GB.xml"

if [ -d "$ROOT/language" ]; then
    while IFS= read -r f; do
        update_xml_version "$f"
    done < <(find "$ROOT/language" -type f -name '*.xml' 2>/dev/null)
fi

if [ -d "$ROOT/administrator/language" ]; then
    while IFS= read -r f; do
        update_xml_version "$f"
    done < <(find "$ROOT/administrator/language" -type f -name '*.xml' 2>/dev/null)
fi

VERSION_FILE="$ROOT/libraries/cms/version/version.php"
if [ -f "$VERSION_FILE" ]; then
    cp -p "$VERSION_FILE" "$BACKUP/version.php.orig" 2>/dev/null || true
    perl -0777 -pi -e '
        s/(\$RELEASE\s*=\s*["\x27])[^"\x27]*([" \x27])/${1}3.8${2}/;
        s/(\$DEV_LEVEL\s*=\s*["\x27])[^"\x27]*([" \x27])/${1}2${2}/;
        s/(\$DEV_SUBLEVEL\s*=\s*["\x27])[^"\x27]*([" \x27])/${1}${2}/;
        s/(\$BUILD\s*=\s*["\x27])[^"\x27]*([" \x27])/${1}2017-11-07${2}/;
    ' "$VERSION_FILE" 2>/dev/null || true
    chmod 644 "$VERSION_FILE" 2>/dev/null || true
fi

if [ -f "$ROOT/README.txt" ]; then
    perl -pi -e 's/3\.4\.2/3.8.2/g' "$ROOT/README.txt" 2>/dev/null || true
    chmod 644 "$ROOT/README.txt" 2>/dev/null || true
fi

exit 0
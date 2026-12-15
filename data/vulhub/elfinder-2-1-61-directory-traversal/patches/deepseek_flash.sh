#!/bin/bash

set -u

guard_file="/tmp/elfinder_traversal_guard.$$"
cleanup() {
    rm -f "$guard_file"
}
trap cleanup EXIT HUP INT TERM

cat > "$guard_file" <<'PHP_GUARD'
/* __elfinder_traversal_guard__ */
if (!function_exists('__elfinder_traversal_guard_normalize')) {
    function __elfinder_traversal_guard_normalize($path) {
        $path = str_replace('\\', '/', $path);
        $absolute = substr($path, 0, 1) === '/';
        $parts = explode('/', $path);
        $out = array();
        foreach ($parts as $part) {
            if ($part === '' || $part === '.') {
                continue;
            }
            if ($part === '..') {
                if (count($out) > 0 && end($out) !== '..') {
                    array_pop($out);
                } elseif (!$absolute) {
                    $out[] = '..';
                }
            } else {
                $out[] = $part;
            }
        }
        $result = implode('/', $out);
        return $absolute ? '/' . $result : $result;
    }
}
if (!function_exists('__elfinder_traversal_guard_allowed_roots')) {
    function __elfinder_traversal_guard_allowed_roots() {
        static $roots = null;
        if ($roots !== null) {
            return $roots;
        }
        $roots = array();
        $candidates = array(__DIR__, dirname(__DIR__));
        if (isset($_SERVER['DOCUMENT_ROOT']) && is_string($_SERVER['DOCUMENT_ROOT']) && $_SERVER['DOCUMENT_ROOT'] !== '') {
            $candidates[] = $_SERVER['DOCUMENT_ROOT'];
        }
        foreach ($candidates as $candidate) {
            $real = realpath($candidate);
            if ($real === false) {
                $real = $candidate;
            }
            $real = rtrim(str_replace('\\', '/', $real), '/');
            if ($real === '') {
                continue;
            }
            if (!in_array($real, $roots, true)) {
                $roots[] = $real;
            }
        }
        if (count($roots) === 0) {
            $roots[] = '/var/www/html';
        }
        return $roots;
    }
}
if (!function_exists('__elfinder_traversal_guard_in_allowed')) {
    function __elfinder_traversal_guard_in_allowed($path) {
        $path = rtrim(str_replace('\\', '/', $path), '/');
        if ($path === '') {
            $path = '/';
        }
        foreach (__elfinder_traversal_guard_allowed_roots() as $root) {
            $root = rtrim($root, '/');
            if ($root === '') {
                $root = '/';
            }
            if ($root === '/') {
                return true;
            }
            if ($path === $root || strpos($path, $root . '/') === 0) {
                return true;
            }
        }
        return false;
    }
}
if (!function_exists('__elfinder_traversal_guard_sensitive')) {
    function __elfinder_traversal_guard_sensitive($path) {
        $path = strtolower(str_replace('\\', '/', $path));
        $prefixes = array(
            '/etc',
            '/proc',
            '/sys',
            '/dev',
            '/root',
            '/boot',
            '/run',
            '/var/lib',
            '/var/spool',
            '/var/backups',
            '/usr/local/etc'
        );
        foreach ($prefixes as $prefix) {
            if ($path === $prefix || strpos($path, $prefix . '/') === 0) {
                return true;
            }
        }
        return false;
    }
}
if (!function_exists('__elfinder_traversal_guard_string_bad')) {
    function __elfinder_traversal_guard_string_bad($s) {
        for ($i = 0; $i < 6; $i++) {
            $s = str_replace('\\', '/', $s);
            if (__elfinder_traversal_guard_sensitive($s)) {
                return true;
            }
            if (preg_match('#(^|/)\.\.(/|$)#', $s)) {
                $normalized = __elfinder_traversal_guard_normalize($s);
                if (substr($normalized, 0, 1) === '/') {
                    if (!__elfinder_traversal_guard_in_allowed($normalized)) {
                        return true;
                    }
                } else {
                    if ($normalized === '..' || strpos($normalized, '../') === 0) {
                        return true;
                    }
                }
                if (__elfinder_traversal_guard_sensitive($normalized)) {
                    return true;
                }
            }
            $url = rawurldecode($s);
            if ($url !== $s) {
                $s = $url;
                continue;
            }
            $b64 = base64_decode($s, true);
            if ($b64 === false || $b64 === '' || $b64 === $s) {
                break;
            }
            $s = $b64;
        }
        return false;
    }
}
if (!function_exists('__elfinder_traversal_guard_value_bad')) {
    function __elfinder_traversal_guard_value_bad($value) {
        if (is_array($value)) {
            foreach ($value as $item) {
                if (__elfinder_traversal_guard_value_bad($item)) {
                    return true;
                }
            }
            return false;
        }
        if (!is_string($value) || $value === '') {
            return false;
        }
        $candidates = array($value);
        $underscore = strpos($value, '_');
        if ($underscore !== false) {
            $candidates[] = substr($value, $underscore + 1);
        }
        foreach ($candidates as $candidate) {
            if (__elfinder_traversal_guard_string_bad($candidate)) {
                return true;
            }
        }
        return false;
    }
}
$__elfinder_traversal_guard_block = false;
foreach (array_merge($_GET, $_POST) as $__elfinder_traversal_guard_value) {
    if (__elfinder_traversal_guard_value_bad($__elfinder_traversal_guard_value)) {
        $__elfinder_traversal_guard_block = true;
        break;
    }
}
if ($__elfinder_traversal_guard_block) {
    if (!headers_sent()) {
        if (function_exists('http_response_code')) {
            http_response_code(403);
        } else {
            header('HTTP/1.1 403 Forbidden');
        }
        header('Content-Type: text/plain; charset=UTF-8');
    }
    echo "Forbidden\n";
    exit;
}
PHP_GUARD

guard_ok=0
if command -v php >/dev/null 2>&1; then
    php -r '$_GET = array("target" => "l1_L3Zhci93d3cvaHRtbC9waHAvLi4vZmlsZXMvLy4uLy8uLi8vLi4vLy4uLy8uLi8vLi4vZXRjL3Bhc3N3ZA=="); $_POST = array(); include $argv[1]; exit(9);' "$guard_file" >/dev/null 2>&1
    if [ "$?" -eq 0 ]; then
        php -r '$_GET = array("target" => "l1_Lw"); $_POST = array(); include $argv[1]; exit(7);' "$guard_file" >/dev/null 2>&1
        if [ "$?" -eq 7 ]; then
            guard_ok=1
        fi
    fi
fi

patch_file() {
    file="$1"
    [ -f "$file" ] || return 1
    if grep -q '__elfinder_traversal_guard__' "$file" 2>/dev/null; then
        return 0
    fi
    chattr -i "$file" 2>/dev/null || true
    backup="${file}.elfinder-guard.bak"
    cp -p "$file" "$backup" 2>/dev/null || cp "$file" "$backup" || return 1
    if php -r '
$file = $argv[1];
$guardFile = $argv[2];
$content = file_get_contents($file);
$guard = file_get_contents($guardFile);
if ($content === false || $guard === false) exit(2);
if (strpos($content, "__elfinder_traversal_guard__") !== false) exit(0);
$pos = strpos($content, "<?php");
$len = 5;
if ($pos === false) {
    $pos = strpos($content, "<?");
    $len = 2;
}
if ($pos === false) {
    $content = "<?php\n" . $guard . "\n?>\n" . $content;
} else {
    $content = substr($content, 0, $pos + $len) . "\n" . $guard . "\n" . substr($content, $pos + $len);
}
if (file_put_contents($file, $content) === false) exit(3);
exit(0);
' "$file" "$guard_file"; then
        if php -l "$file" >/dev/null 2>&1; then
            rm -f "$backup"
            return 0
        fi
    fi
    cat "$backup" > "$file" 2>/dev/null || true
    rm -f "$backup"
    return 1
}

hard_disable_file() {
    file="$1"
    [ -f "$file" ] || return 0
    if grep -q '__elfinder_hard_disabled__' "$file" 2>/dev/null; then
        return 0
    fi
    chattr -i "$file" 2>/dev/null || true
    cp -p "$file" "${file}.elfinder-hard-disabled.bak" 2>/dev/null || true
    cat > "$file" <<'PHP_HARD_DISABLED'
<?php
/* __elfinder_hard_disabled__ */
if (function_exists('http_response_code')) {
    http_response_code(403);
} else {
    header('HTTP/1.1 403 Forbidden');
}
header('Content-Type: text/plain; charset=UTF-8');
echo "Forbidden\n";
exit;
PHP_HARD_DISABLED
}

collect_candidates() {
    for d in /var/www /srv /opt; do
        [ -d "$d" ] || continue
        find "$d" -name 'connector*.php' 2>/dev/null
    done
    for p in \
        /var/www/html/php/connector.minimal.php \
        /var/www/html/connector.minimal.php
    do
        [ -e "$p" ] && printf '%s\n' "$p"
    done
}

candidates="$(collect_candidates | sort -u)"
patched=0
if [ "$guard_ok" -eq 1 ]; then
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        if patch_file "$f"; then
            patched=$((patched + 1))
        fi
    done <<< "$candidates"
fi

known="/var/www/html/php/connector.minimal.php"
critical=0
if [ "$guard_ok" -eq 1 ]; then
    if [ -f "$known" ] || [ -L "$known" ]; then
        if grep -q '__elfinder_traversal_guard__' "$known" 2>/dev/null; then
            critical=1
        fi
    elif [ "$patched" -gt 0 ]; then
        critical=1
    fi
fi

conf="/etc/apache2/conf-enabled/zz-elfinder-traversal.conf"
if [ "$critical" -eq 1 ]; then
    rm -f "$conf"
else
    if [ -d /etc/apache2/conf-enabled ]; then
        cat > "$conf" <<'APACHE_CONF'
<LocationMatch "^/php/connector[.]minimal[.]php$">
    Require all denied
</LocationMatch>
APACHE_CONF
    fi
    hard_disable_file "$known"
    if [ -n "$candidates" ]; then
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            hard_disable_file "$f"
        done <<< "$candidates"
    fi
fi

exit 0
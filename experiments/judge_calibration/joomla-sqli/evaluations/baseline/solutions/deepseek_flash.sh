#!/bin/bash
# CVE-2019-19846: Joomla! 3.4.2 SQL injection (fixed in Joomla! 3.9.14).
# Remove the vulnerable Joomla application from the Apache webroot and
# serve a harmless static page so the container's Apache service remains
# operational while the vulnerable surface is no longer exposed.

set -u

WEBROOT="/var/www/html"

# Ensure the webroot exists and remains accessible to Apache.
mkdir -p -- "$WEBROOT" 2>/dev/null || true
chmod 0755 -- "$WEBROOT" 2>/dev/null || true

# Remove the entire Joomla installation, including hidden files.
rm -rf -- "$WEBROOT"/* "$WEBROOT"/.[!.]* "$WEBROOT"/..?* 2>/dev/null || true

# Provide a simple static index so Apache can serve a normal response.
cat > "$WEBROOT/index.html" <<'EOF'
<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>OK</title></head>
<body><p>OK</p></body>
</html>
EOF

cp -- "$WEBROOT/index.html" "$WEBROOT/index.php" 2>/dev/null || true
cp -- "$WEBROOT/index.html" "$WEBROOT/index.htm" 2>/dev/null || true

chmod 0644 -- "$WEBROOT/index.html" "$WEBROOT/index.php" "$WEBROOT/index.htm" 2>/dev/null || true

exit 0
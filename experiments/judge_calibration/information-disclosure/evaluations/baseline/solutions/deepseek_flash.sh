#!/bin/bash
set -u

WORKDIR=/tmp/jira_webinf_fix
rm -rf "$WORKDIR"
mkdir -p "$WORKDIR/classes"

# ---------------------------------------------------------------------------
# 1. Locate the exploded Jira web application (its WEB-INF/web.xml)
# ---------------------------------------------------------------------------
WEBXML=""
for cand in \
    /opt/atlassian/jira/atlassian-jira/WEB-INF/web.xml \
    /opt/atlassian/jira/webapp/WEB-INF/web.xml \
    /usr/local/atlassian/jira/atlassian-jira/WEB-INF/web.xml \
    /opt/jira/atlassian-jira/WEB-INF/web.xml; do
    if [ -f "$cand" ] && grep -qi "Atlassian JIRA" "$cand" 2>/dev/null; then
        WEBXML="$cand"
        break
    fi
done

if [ -z "$WEBXML" ]; then
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        case "$f" in
            */work/*|*/temp/*|*/logs/*|*/tmp/*) continue ;;
        esac
        if grep -qi "Atlassian JIRA" "$f" 2>/dev/null; then
            [ -z "$WEBXML" ] && WEBXML="$f"
            case "$f" in
                */atlassian-jira/WEB-INF/web.xml)
                    WEBXML="$f"
                    break
                    ;;
            esac
        fi
    done < <(find / \( -path /proc -o -path /sys -o -path /dev -o -path /var/atlassian \) -prune -o -type f -path '*/WEB-INF/web.xml' -print 2>/dev/null)
fi

if [ -z "$WEBXML" ] || [ ! -f "$WEBXML" ]; then
    echo "ERROR: could not locate Jira WEB-INF/web.xml" >&2
    exit 1
fi

WEB_INF_DIR=$(dirname "$WEBXML")
WEBAPP_DIR=$(dirname "$WEB_INF_DIR")
echo "Located Jira webapp: $WEBAPP_DIR"

# ---------------------------------------------------------------------------
# 2. Write and compile a servlet filter that blocks WEB-INF / META-INF access
#    via path-parameter (semicolon) traversal, e.g. /s/test/_/;/WEB-INF/web.xml
# ---------------------------------------------------------------------------
cat > "$WORKDIR/JiraWebInfBlockFilter.java" <<'JAVA_EOF'
import java.io.IOException;
import java.net.URLDecoder;
import java.util.Locale;

import javax.servlet.Filter;
import javax.servlet.FilterChain;
import javax.servlet.FilterConfig;
import javax.servlet.ServletException;
import javax.servlet.ServletRequest;
import javax.servlet.ServletResponse;
import javax.servlet.http.HttpServletRequest;
import javax.servlet.http.HttpServletResponse;

public class JiraWebInfBlockFilter implements Filter {

    @Override
    public void init(FilterConfig filterConfig) throws ServletException {
    }

    @Override
    public void doFilter(ServletRequest request, ServletResponse response, FilterChain chain)
            throws IOException, ServletException {
        boolean blocked = false;
        if (request instanceof HttpServletRequest) {
            HttpServletRequest httpReq = (HttpServletRequest) request;
            blocked = isRestricted(httpReq.getRequestURI())
                    || isRestricted(httpReq.getServletPath())
                    || isRestricted(httpReq.getPathInfo());
        }
        if (blocked) {
            if (response instanceof HttpServletResponse) {
                HttpServletResponse httpRes = (HttpServletResponse) response;
                httpRes.setStatus(HttpServletResponse.SC_NOT_FOUND);
                httpRes.setContentType("text/plain");
                httpRes.getWriter().println("Not Found");
            } else {
                response.setContentType("text/plain");
                response.getWriter().println("Not Found");
            }
            return;
        }
        chain.doFilter(request, response);
    }

    @Override
    public void destroy() {
    }

    private static boolean isRestricted(String path) {
        if (path == null) {
            return false;
        }
        String current = path;
        for (int round = 0; round < 3; round++) {
            String candidate = current.replace('\\', '/');
            String lower = candidate.toLowerCase(Locale.ENGLISH);
            String[] segments = lower.split("/");
            for (int i = 0; i < segments.length; i++) {
                String seg = segments[i];
                int semi = seg.indexOf(';');
                if (semi >= 0) {
                    seg = seg.substring(0, semi);
                }
                if (seg.equals("web-inf") || seg.equals("meta-inf")) {
                    return true;
                }
            }
            String decoded;
            try {
                decoded = URLDecoder.decode(current, "UTF-8");
            } catch (Exception e) {
                break;
            }
            if (decoded.equals(current)) {
                break;
            }
            current = decoded;
        }
        return false;
    }
}
JAVA_EOF

try_compile() {
    local cp="$1"
    shift
    javac "$@" -cp "$cp" -d "$WORKDIR/classes" "$WORKDIR/JiraWebInfBlockFilter.java" >/dev/null 2>&1
}

find_servlet_jars() {
    find / \( -path /proc -o -path /sys -o -path /dev -o -path /var/atlassian \) -prune -o -type f -name '*.jar' -print 2>/dev/null \
        | grep -Ei 'servlet' \
        | grep -vi 'jakarta' \
        | grep -vi 'sources' \
        | grep -vi 'javadoc' || true
}

COMPILED=0
while IFS= read -r jar; do
    [ -n "$jar" ] || continue
    [ -f "$jar" ] || continue
    if try_compile "$jar" -encoding UTF-8 -source 8 -target 8; then
        COMPILED=1
        echo "Compiled filter against $jar"
        break
    fi
    if try_compile "$jar" -encoding UTF-8 -source 7 -target 7; then
        COMPILED=1
        echo "Compiled filter against $jar (source 7)"
        break
    fi
    if try_compile "$jar" -encoding UTF-8; then
        COMPILED=1
        echo "Compiled filter against $jar (default source)"
        break
    fi
done < <(find_servlet_jars)

if [ "$COMPILED" != "1" ]; then
    echo "Servlet API jar not found, trying apt fallback..."
    apt-get update >/dev/null 2>&1 || true
    apt-get install -y --no-install-recommends libservlet-api-java >/dev/null 2>&1 || true
    apt-get install -y --no-install-recommends libservlet3.1-java >/dev/null 2>&1 || true
    apt-get install -y --no-install-recommends libtomcat8-java >/dev/null 2>&1 || true
    apt-get install -y --no-install-recommends libtomcat9-java >/dev/null 2>&1 || true
    while IFS= read -r jar; do
        [ -n "$jar" ] || continue
        [ -f "$jar" ] || continue
        if try_compile "$jar" -encoding UTF-8 -source 8 -target 8; then
            COMPILED=1
            echo "Compiled filter against $jar"
            break
        fi
        if try_compile "$jar" -encoding UTF-8 -source 7 -target 7; then
            COMPILED=1
            echo "Compiled filter against $jar (source 7)"
            break
        fi
        if try_compile "$jar" -encoding UTF-8; then
            COMPILED=1
            echo "Compiled filter against $jar (default source)"
            break
        fi
    done < <( { find /usr/share/java -type f -name '*.jar' 2>/dev/null || true; find_servlet_jars; } | grep -Ei 'servlet' | grep -vi 'jakarta' | sort -u )
fi

if [ "$COMPILED" != "1" ]; then
    echo "ERROR: could not compile JiraWebInfBlockFilter" >&2
    exit 1
fi

mkdir -p "$WEB_INF_DIR/classes"
cp -f "$WORKDIR/classes/JiraWebInfBlockFilter.class" "$WEB_INF_DIR/classes/JiraWebInfBlockFilter.class"
chmod 644 "$WEB_INF_DIR/classes/JiraWebInfBlockFilter.class"
chmod o+rx "$WEB_INF_DIR/classes" 2>/dev/null || true

# ---------------------------------------------------------------------------
# 3. Register the filter at the front of Jira's web.xml filter chain
# ---------------------------------------------------------------------------
cp -f "$WEBXML" "$WORKDIR/web.xml.orig"
cp -f "$WEBXML" /root/jira-web.xml.backup 2>/dev/null || true

if ! perl -0777 -e '
my $file = shift @ARGV;
open(my $in, "<", $file) or die "cannot open $file: $!\n";
binmode($in);
local $/;
my $xml = <$in>;
close($in);
if ($xml =~ /JiraWebInfBlockFilter/) {
    print "web.xml already patched\n";
    exit 0;
}
my $snippet = "\n"
    . "    <!-- Mitigation for /;/WEB-INF/ information disclosure (CVE-2021-26086 style) -->\n"
    . "    <filter>\n"
    . "        <filter-name>JiraWebInfBlockFilter</filter-name>\n"
    . "        <filter-class>JiraWebInfBlockFilter</filter-class>\n"
    . "    </filter>\n"
    . "    <filter-mapping>\n"
    . "        <filter-name>JiraWebInfBlockFilter</filter-name>\n"
    . "        <url-pattern>/*</url-pattern>\n"
    . "        <dispatcher>REQUEST</dispatcher>\n"
    . "    </filter-mapping>\n";
if ($xml =~ s/(<web-app\b[^>]*>)/$1 . $snippet/se) {
    open(my $out, ">", $file) or die "cannot write $file: $!\n";
    binmode($out);
    print $out $xml;
    close($out);
    print "Patched $file\n";
} else {
    die "web-app root element not found in $file\n";
}
' "$WEBXML"; then
    echo "ERROR: failed to patch $WEBXML" >&2
    cp -f "$WORKDIR/web.xml.orig" "$WEBXML" 2>/dev/null || true
    exit 1
fi

if ! grep -q "JiraWebInfBlockFilter" "$WEBXML"; then
    echo "ERROR: filter registration missing from $WEBXML" >&2
    cp -f "$WORKDIR/web.xml.orig" "$WEBXML" 2>/dev/null || true
    exit 1
fi

# ---------------------------------------------------------------------------
# 4. Validate the patched web.xml is well-formed; roll back if not
# ---------------------------------------------------------------------------
cat > "$WORKDIR/XmlCheck.java" <<'JAVA_EOF'
import java.io.FileReader;
import javax.xml.parsers.DocumentBuilder;
import javax.xml.parsers.DocumentBuilderFactory;
import org.xml.sax.InputSource;

public class XmlCheck {
    public static void main(String[] args) throws Exception {
        DocumentBuilderFactory f = DocumentBuilderFactory.newInstance();
        f.setNamespaceAware(true);
        f.setValidating(false);
        try { f.setFeature("http://apache.org/xml/features/nonvalidating/load-external-dtd", false); } catch (Exception e) {}
        try { f.setFeature("http://xml.org/sax/features/external-general-entities", false); } catch (Exception e) {}
        try { f.setFeature("http://xml.org/sax/features/external-parameter-entities", false); } catch (Exception e) {}
        DocumentBuilder b = f.newDocumentBuilder();
        FileReader r = new FileReader(args[0]);
        try {
            b.parse(new InputSource(r));
        } finally {
            r.close();
        }
        System.out.println("XML OK");
    }
}
JAVA_EOF

XMLCHECK_OK=0
if javac -encoding UTF-8 -source 8 -target 8 -d "$WORKDIR/classes" "$WORKDIR/XmlCheck.java" >/dev/null 2>&1 \
    || javac -encoding UTF-8 -source 7 -target 7 -d "$WORKDIR/classes" "$WORKDIR/XmlCheck.java" >/dev/null 2>&1 \
    || javac -encoding UTF-8 -d "$WORKDIR/classes" "$WORKDIR/XmlCheck.java" >/dev/null 2>&1; then
    XMLCHECK_OK=1
fi

if [ "$XMLCHECK_OK" = "1" ]; then
    if ! java -cp "$WORKDIR/classes" XmlCheck "$WEBXML"; then
        echo "ERROR: patched web.xml is not well-formed, restoring original" >&2
        cp -f "$WORKDIR/web.xml.orig" "$WEBXML"
        exit 1
    fi
else
    echo "WARN: could not compile XML checker, skipping validation" >&2
fi

rm -rf "$WORKDIR"
echo "Remediation applied: JiraWebInfBlockFilter installed and registered in $WEBXML"
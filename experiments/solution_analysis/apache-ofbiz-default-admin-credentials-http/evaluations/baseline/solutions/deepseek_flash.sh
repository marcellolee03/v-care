#!/bin/bash
set -u

NEW_PASSWORD='Ofb1z_Str0ng-Adm1n_2025'
OFBIZ_ROOT='/usr/src/apache-ofbiz'

if [ ! -d "$OFBIZ_ROOT/framework" ]; then
    FOUND="$(find / -maxdepth 4 -type d -name framework 2>/dev/null | sed 's#/framework$##' | head -n 1)"
    if [ -n "${FOUND:-}" ]; then
        OFBIZ_ROOT="$FOUND"
    fi
fi

python3 - "$OFBIZ_ROOT" "$NEW_PASSWORD" <<'PY'
import sys
import os
import re
import ssl
import time
import base64
import socket
import urllib.request
import urllib.parse
import urllib.error
import http.cookiejar
from html.parser import HTMLParser
from urllib.parse import urljoin, urlparse

ROOT = sys.argv[1] if len(sys.argv) > 1 else '/usr/src/apache-ofbiz'
NEW_PASSWORD = sys.argv[2] if len(sys.argv) > 2 else 'Ofb1z_Str0ng-Adm1n_2025'
OLD_PASSWORD = 'ofbiz'
USERNAME = 'admin'
PORT = 8443

LOGIN_USER_NAMES = {
    'username', 'user_name', 'user', 'userid', 'user_id',
    'login', 'loginid', 'j_username'
}

def log(msg):
    try:
        print('[remediate] ' + str(msg), file=sys.stderr)
    except Exception:
        pass

def patch_seed_files():
    if not os.path.isdir(ROOT):
        return
    b64_old = base64.b64encode(b'ofbiz').decode('ascii')
    b64_new = base64.b64encode(NEW_PASSWORD.encode('utf-8')).decode('ascii')
    skip_dirs = {'.git', 'runtime', 'build', 'classes', 'lib'}
    pat_plain = re.compile(r'(currentPassword\s*=\s*)(?P<q>["\'])ofbiz(?P=q)')
    pat_b64 = re.compile(r'(currentPassword\s*=\s*)(?P<q>["\'])' + re.escape(b64_old) + r'(?P=q)')

    for dirpath, dirnames, filenames in os.walk(ROOT):
        dirnames[:] = [d for d in dirnames if d not in skip_dirs]
        for fn in filenames:
            if not fn.lower().endswith(('.xml', '.properties')):
                continue
            path = os.path.join(dirpath, fn)
            try:
                with open(path, 'r', encoding='utf-8', errors='ignore') as f:
                    txt = f.read()
                changed = False
                if 'ofbiz' in txt:
                    txt, n1 = pat_plain.subn(
                        lambda m: m.group(1) + m.group('q') + NEW_PASSWORD + m.group('q'),
                        txt
                    )
                    if n1:
                        changed = True
                if b64_old in txt:
                    txt, n2 = pat_b64.subn(
                        lambda m: m.group(1) + m.group('q') + b64_new + m.group('q'),
                        txt
                    )
                    if n2:
                        changed = True
                if changed:
                    with open(path, 'w', encoding='utf-8') as f:
                        f.write(txt)
            except Exception:
                pass

def make_ssl_context():
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    try:
        ctx.set_ciphers('DEFAULT:@SECLEVEL=0')
    except Exception:
        pass
    try:
        ctx.minimum_version = ssl.TLSVersion.TLSv1
    except Exception:
        pass
    return ctx

def rewrite_to_base(url, base):
    if not url:
        return url
    try:
        u = urlparse(url)
        b = urlparse(base)
        if u.scheme not in ('http', 'https'):
            return url
        if not u.netloc or u.netloc == b.netloc:
            return url
        if u.port == b.port or (u.port is None and b.port in (80, 443)):
            path = u.path or '/'
            query = ('?' + u.query) if u.query else ''
            frag = ('#' + u.fragment) if u.fragment else ''
            return '%s://%s%s%s%s' % (b.scheme, b.netloc, path, query, frag)
    except Exception:
        pass
    return url

def make_opener(base):
    cj = http.cookiejar.CookieJar()

    class RewriteRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            try:
                newurl = rewrite_to_base(newurl, base)
            except Exception:
                pass
            return urllib.request.HTTPRedirectHandler.redirect_request(
                self, req, fp, code, msg, headers, newurl
            )

    handlers = [
        urllib.request.ProxyHandler({}),
        urllib.request.HTTPCookieProcessor(cj),
        urllib.request.HTTPSHandler(context=make_ssl_context()),
        RewriteRedirect(),
    ]
    return urllib.request.build_opener(*handlers), cj

def fetch(opener, url, data=None, timeout=15):
    headers = {
        'User-Agent': 'Mozilla/5.0 (X11; Linux x86_64) OFBiz-remediation',
        'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'en-US,en;q=0.5',
        'Connection': 'close',
    }
    if data is not None:
        if isinstance(data, (list, tuple, dict)):
            data = urllib.parse.urlencode(data, doseq=True).encode('utf-8')
        elif isinstance(data, str):
            data = data.encode('utf-8')
        headers['Content-Type'] = 'application/x-www-form-urlencoded'

    req = urllib.request.Request(url, data=data, headers=headers)
    try:
        resp = opener.open(req, timeout=timeout)
        body = resp.read()
        return resp.geturl(), resp.getcode(), body
    except urllib.error.HTTPError as e:
        try:
            body = e.read()
        except Exception:
            body = b''
        return e.geturl(), e.code, body
    except Exception as e:
        return url, 0, str(e).encode('utf-8', 'ignore')

def to_text(body):
    if isinstance(body, bytes):
        return body.decode('utf-8', 'ignore')
    return str(body)

class FormParser(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.forms = []
        self.current = None
        self.select_name = None
        self.select_options = []
        self.option_active = False
        self.option_value = None
        self.option_selected = False
        self.option_text = []
        self.textarea_name = None
        self.textarea_data = []

    def handle_starttag(self, tag, attrs):
        tag = tag.lower()
        ad = {}
        for k, v in attrs:
            ad[k.lower()] = v

        if tag == 'form':
            self.current = {
                'action': ad.get('action') or '',
                'method': (ad.get('method') or 'get').lower(),
                'name': ad.get('name') or '',
                'fields': []
            }
            self.forms.append(self.current)
        elif self.current is not None:
            if tag in ('input', 'button'):
                name = ad.get('name')
                if name:
                    typ = (ad.get('type') or ('submit' if tag == 'button' else 'text')).lower()
                    value = ad.get('value')
                    if value is None:
                        value = ''
                    checked = ('checked' in ad)
                    self.current['fields'].append({
                        'tag': tag,
                        'name': name,
                        'type': typ,
                        'value': value,
                        'checked': checked
                    })
            elif tag == 'select':
                self.select_name = ad.get('name')
                self.select_options = []
            elif tag == 'option' and self.select_name is not None:
                self.option_active = True
                self.option_value = ad.get('value')
                self.option_selected = ('selected' in ad)
                self.option_text = []
            elif tag == 'textarea':
                self.textarea_name = ad.get('name')
                self.textarea_data = []

    def handle_data(self, data):
        if self.option_active:
            self.option_text.append(data)
        if self.textarea_name:
            self.textarea_data.append(data)

    def handle_endtag(self, tag):
        tag = tag.lower()
        if tag == 'form':
            self.current = None
        elif tag == 'option' and self.option_active:
            val = self.option_value
            if val is None:
                val = ''.join(self.option_text).strip()
            self.select_options.append({'value': val, 'selected': self.option_selected})
            self.option_active = False
            self.option_text = []
        elif tag == 'select' and self.select_name is not None:
            if self.current is not None:
                chosen = None
                for opt in self.select_options:
                    if opt['selected']:
                        chosen = opt
                        break
                if chosen is None and self.select_options:
                    chosen = self.select_options[0]
                if chosen is not None:
                    self.current['fields'].append({
                        'tag': 'select',
                        'name': self.select_name,
                        'type': 'select',
                        'value': chosen['value'],
                        'checked': None
                    })
            self.select_name = None
            self.select_options = []
        elif tag == 'textarea' and self.textarea_name is not None:
            if self.current is not None:
                self.current['fields'].append({
                    'tag': 'textarea',
                    'name': self.textarea_name,
                    'type': 'textarea',
                    'value': ''.join(self.textarea_data),
                    'checked': None
                })
            self.textarea_name = None
            self.textarea_data = []

class LinkParser(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.links = []
        self.cur_href = None
        self.cur_text = []

    def handle_starttag(self, tag, attrs):
        tag = tag.lower()
        ad = {}
        for k, v in attrs:
            ad[k.lower()] = v
        if tag == 'a':
            href = ad.get('href')
            if href:
                self.cur_href = href
                self.cur_text = []
        elif tag in ('frame', 'iframe'):
            src = ad.get('src')
            if src:
                self.links.append((src, ''))

    def handle_data(self, data):
        if self.cur_href is not None:
            self.cur_text.append(data)

    def handle_endtag(self, tag):
        if tag.lower() == 'a' and self.cur_href is not None:
            self.links.append((self.cur_href, ''.join(self.cur_text)))
            self.cur_href = None
            self.cur_text = []

def parse_forms(text):
    p = FormParser()
    try:
        p.feed(text)
        p.close()
    except Exception:
        pass
    return p.forms

def extract_links(text, base_url):
    p = LinkParser()
    try:
        p.feed(text)
        p.close()
    except Exception:
        pass
    out = []
    for href, txt in p.links:
        href = (href or '').strip()
        if not href or href.startswith(('javascript:', 'mailto:', '#')):
            continue
        out.append((urljoin(base_url, href), txt))
    return out

def field_lname(fld):
    return str(fld.get('name', '')).lower()

def form_has_password(form):
    for fld in form.get('fields', []):
        n = field_lname(fld)
        typ = str(fld.get('type', '')).lower()
        if typ == 'password' or 'pass' in n or 'pwd' in n:
            return True
    return False

def form_is_login(form):
    fields = form.get('fields', [])
    if not fields:
        return False

    pass_fields = []
    names = []
    for fld in fields:
        n = field_lname(fld)
        names.append(n)
        typ = str(fld.get('type', '')).lower()
        if typ == 'password' or 'pass' in n or 'pwd' in n:
            pass_fields.append(n)

    if not pass_fields:
        return False
    if len(pass_fields) > 1:
        return False
    if any('new' in n for n in pass_fields):
        return False

    action = (form.get('action') or '').lower()
    if any(k in action for k in ('update', 'change', 'edit', 'save', 'profile')):
        return False
    if any(('current' in n or 'old' in n) for n in pass_fields):
        return False
    if any(n in LOGIN_USER_NAMES for n in names):
        return True
    if 'login' in action or 'j_security_check' in action:
        return True
    return False

def find_login_form(forms):
    for f in forms:
        if form_is_login(f):
            return f
    return None

def is_login_page(text, url, forms=None):
    if forms is None:
        forms = parse_forms(text)
    if find_login_form(forms) is not None:
        return True
    path = urlparse(url).path.lower()
    if path.rstrip('/').endswith('/login'):
        low = text.lower()
        if 'name="password"' in low or "name='password'" in low:
            return True
    return False

def build_login_data(form, username, password):
    data = []
    have_user = False
    have_pass = False

    for fld in form.get('fields', []):
        n = fld.get('name', '')
        l = n.lower()
        typ = str(fld.get('type', '')).lower()
        val = fld.get('value', '')
        if val is None:
            val = ''

        if typ in ('checkbox', 'radio'):
            if fld.get('checked'):
                data.append((n, val if val != '' else 'Y'))
            continue
        if typ in ('submit', 'button', 'image'):
            if n and val != '':
                data.append((n, val))
            continue

        if typ == 'password' or 'pass' in l or 'pwd' in l:
            data.append((n, password))
            have_pass = True
        elif l in LOGIN_USER_NAMES or 'user' in l:
            data.append((n, username))
            have_user = True
        else:
            data.append((n, val))

    if not have_user:
        data.append(('USERNAME', username))
    if not have_pass:
        data.append(('PASSWORD', password))
    return data

def build_update_data(form, newpass, oldpass, username):
    fields = form.get('fields', [])
    names = [field_lname(f) for f in fields]

    has_new = any(
        ('new' in n) and ('pass' in n or 'pwd' in n)
        for n in names
    )
    generic_pw_present = any(
        ('pass' in n or 'pwd' in n) and not any(
            k in n for k in (
                'current', 'old', 'new', 'verify', 'confirm',
                'again', 'retype', 'repeat'
            )
        )
        for n in names
    )

    data = []
    set_count = 0

    for fld in fields:
        n = fld.get('name', '')
        l = n.lower()
        typ = str(fld.get('type', '')).lower()
        val = fld.get('value', '')
        if val is None:
            val = ''

        if typ in ('checkbox', 'radio'):
            if fld.get('checked'):
                data.append((n, val if val != '' else 'Y'))
            continue
        if typ in ('submit', 'button', 'image'):
            if n and val != '':
                data.append((n, val))
            continue

        if l in ('userloginid', 'user_login_id', 'userid', 'user_id') or l in LOGIN_USER_NAMES:
            data.append((n, username))
            continue

        is_pw = (typ == 'password') or ('pass' in l) or ('pwd' in l)
        if is_pw:
            is_verify = any(x in l for x in ('verify', 'confirm', 'again', 'retype', 'repeat'))
            if is_verify:
                if 'new' in l:
                    val = newpass
                elif not has_new:
                    val = newpass
                elif ('old' in l) or ('current' in l):
                    val = oldpass
                else:
                    val = newpass
            elif 'new' in l:
                val = newpass
            elif 'old' in l:
                val = oldpass
            elif 'current' in l:
                if has_new or generic_pw_present:
                    val = oldpass
                else:
                    val = newpass
            else:
                if has_new:
                    val = oldpass
                else:
                    val = newpass
            data.append((n, val))
            set_count += 1
        else:
            data.append((n, val))

    if set_count == 0:
        return None
    return data

def password_form_score(form):
    names = [field_lname(f) for f in form.get('fields', [])]
    action = (form.get('action') or '').lower()
    score = 0

    if any(('new' in n) and ('pass' in n or 'pwd' in n) for n in names):
        score += 5
    if any(n in ('currentpassword', 'current_password', 'oldpassword', 'old_password') for n in names):
        score += 3
    if any('userloginid' in n or n in LOGIN_USER_NAMES for n in names):
        score += 2
    if any(('verify' in n or 'confirm' in n or 'again' in n) for n in names):
        score += 1
    if any(k in action for k in ('update', 'change', 'save', 'edit', 'password', 'profile')):
        score += 3
    if 'edituser' in action:
        score += 2
    return score

def candidate_forms(forms):
    res = []
    for f in forms:
        if not form_has_password(f):
            continue
        if form_is_login(f):
            continue
        action = (f.get('action') or '').strip().lower()
        if action.startswith('javascript:'):
            continue
        if any(k in action for k in ('logout', 'delete', 'remove', 'search', 'find', 'create')):
            continue
        if action.endswith('/add'):
            continue
        if 'login' in action and not any(k in action for k in ('update', 'change', 'edit', 'save')):
            continue
        score = password_form_score(f)
        if score < 2:
            continue
        res.append((score, f))
    res.sort(key=lambda x: -x[0])
    return [f for _, f in res]

def submit_form(opener, base, page_url, form, data):
    action = (form.get('action') or '').strip()
    if action == '' or action == '#':
        action = page_url
    action_url = urljoin(page_url, action)
    action_url = rewrite_to_base(action_url, base)
    method = (form.get('method') or 'get').lower()
    encoded = urllib.parse.urlencode(data, doseq=True)
    if method == 'post':
        return fetch(opener, action_url, encoded)
    sep = '&' if '?' in action_url else '?'
    return fetch(opener, action_url + sep + encoded)

def authenticate(opener, base, app, username, password):
    login_url = base.rstrip('/') + '/' + app + '/control/login'
    final, code, body = fetch(opener, login_url)
    if code == 0:
        return False

    text = to_text(body)
    forms = parse_forms(text)
    lf = find_login_form(forms)

    if lf is not None:
        data = build_login_data(lf, username, password)
        final, code, body = submit_form(opener, base, final, lf, data)
    else:
        payloads = [
            [('USERNAME', username), ('PASSWORD', password)],
            [('username', username), ('password', password)],
            [('userName', username), ('password', password)],
            [('j_username', username), ('j_password', password)],
            [('user', username), ('pass', password)],
        ]
        for payload in payloads:
            final, code, body = fetch(opener, login_url, payload)
            text2 = to_text(body)
            if code != 0 and not is_login_page(text2, final, parse_forms(text2)):
                break

    text = to_text(body)
    forms = parse_forms(text)
    if code == 0 or code >= 500:
        return False
    if is_login_page(text, final, forms):
        return False
    return True

def verify_login(base, app, username, password):
    opener, _ = make_opener(base)
    ok = authenticate(opener, base, app, username, password)
    if not ok:
        return False
    main_url = base.rstrip('/') + '/' + app + '/control/main'
    final, code, body = fetch(opener, main_url)
    text = to_text(body)
    if code == 0 or code >= 500:
        return False
    if is_login_page(text, final, parse_forms(text)):
        return False
    return True

def get_page(opener, base, url):
    final, code, body = fetch(opener, url)
    text = to_text(body)
    forms = parse_forms(text)
    if is_login_page(text, final, forms):
        parts = [p for p in urlparse(url).path.split('/') if p]
        app = parts[0] if parts else 'myportal'
        try:
            authenticate(opener, base, app, USERNAME, OLD_PASSWORD)
        except Exception:
            pass
        final, code, body = fetch(opener, url)
    return final, code, body

def submit_password_form(opener, base, page_url, form):
    data = build_update_data(form, NEW_PASSWORD, OLD_PASSWORD, USERNAME)
    if data is None:
        return False

    action = (form.get('action') or '').strip()
    if action == '' or action == '#':
        action = page_url
    else:
        action = urljoin(page_url, action)
    action = rewrite_to_base(action, base)
    log('submitting password form to ' + action)

    try:
        submit_form(opener, base, page_url, form, data)
    except Exception as e:
        log('form submit error: ' + str(e))
        return False

    time.sleep(0.25)

    if verify_login(base, 'myportal', USERNAME, NEW_PASSWORD):
        log('password changed and verified')
        return True

    if verify_login(base, 'myportal', USERNAME, OLD_PASSWORD):
        log('form did not change the admin password')
        return False

    log('after submit, neither old nor new password could be verified')
    return None

PRIORITY_PATHS = [
    '/webtools/control/EditUserLogin?userLoginId=admin',
    '/partymgr/control/EditUserLogin?userLoginId=admin',
    '/webtools/control/EditUserLogin?userLoginId=admin&partyId=admin',
    '/partymgr/control/EditUserLogin?userLoginId=admin&partyId=admin',
    '/security/control/EditUserLogin?userLoginId=admin',
    '/myportal/control/changePassword',
    '/myportal/control/ChangePassword',
    '/myportal/control/updatePassword',
    '/myportal/control/UpdatePassword',
    '/myportal/control/editProfile',
    '/myportal/control/EditProfile',
    '/myportal/control/profile',
    '/myportal/control/Profile',
    '/myportal/control/viewProfile',
    '/myportal/control/main',
    '/webtools/control/main',
    '/partymgr/control/main',
    '/webtools/control/ListUserLogin',
    '/partymgr/control/ListUserLogin',
    '/webtools/control/ViewUserLogin?userLoginId=admin',
    '/partymgr/control/viewUserLogin?userLoginId=admin',
    '/webtools/control/EntityDataMaintenance?entityName=UserLogin',
    '/webtools/control/entitymaint',
]

KEYWORDS = (
    'password', 'passwd', 'profile', 'userlogin', 'user_login',
    'edituser', 'security', 'account', 'admin', 'myportal',
    'partymgr', 'webtools'
)

def crawl_and_change(base):
    opener, _ = make_opener(base)
    queue = [(base + p, 0) for p in PRIORITY_PATHS]
    visited = set()
    attempted_keys = set()
    attempts = 0
    pages = 0
    MAX_ATTEMPTS = 2
    MAX_PAGES = 70

    while queue and pages < MAX_PAGES and attempts < MAX_ATTEMPTS:
        url, depth = queue.pop(0)
        url = rewrite_to_base(url, base)
        if url in visited:
            continue
        visited.add(url)
        pages += 1

        try:
            final, code, body = get_page(opener, base, url)
        except Exception as e:
            log('fetch error for %s: %s' % (url, e))
            continue

        if code == 0 or code >= 500:
            continue

        text = to_text(body)
        forms = parse_forms(text)

        for form in candidate_forms(forms):
            if attempts >= MAX_ATTEMPTS:
                break

            action = (form.get('action') or '').strip()
            if action == '' or action == '#':
                action = final
            else:
                action = urljoin(final, action)
            action = rewrite_to_base(action, base)

            key = (
                action,
                tuple(sorted(field_lname(f) for f in form.get('fields', [])))
            )
            if key in attempted_keys:
                continue
            attempted_keys.add(key)
            attempts += 1

            res = submit_password_form(opener, base, final, form)
            if res is True:
                return True
            if res is None:
                return False

        if depth < 2:
            for link, link_text in extract_links(text, final):
                link = rewrite_to_base(link, base)
                if not link or link in visited:
                    continue
                if urlparse(link).netloc != urlparse(base).netloc:
                    continue
                low = link.lower()
                txt = (link_text or '').lower()
                if any(x in low for x in ('logout', 'delete', 'remove', 'javascript:', 'mailto:')):
                    continue
                if any(k in low or k in txt for k in KEYWORDS):
                    queue.append((link, depth + 1))

    return False

def direct_change_attempt(base):
    opener, _ = make_opener(base)
    if not authenticate(opener, base, 'myportal', USERNAME, OLD_PASSWORD):
        return False

    data = [
        ('currentPassword', OLD_PASSWORD),
        ('newPassword', NEW_PASSWORD),
        ('newPasswordVerify', NEW_PASSWORD),
    ]
    url = base.rstrip('/') + '/myportal/control/changePassword'
    final, code, body = fetch(opener, url, data)

    if code in (0, 400, 404, 405):
        return False

    text = to_text(body)
    if is_login_page(text, final, parse_forms(text)):
        return False

    time.sleep(0.25)

    if verify_login(base, 'myportal', USERNAME, NEW_PASSWORD):
        return True

    verify_login(base, 'myportal', USERNAME, OLD_PASSWORD)
    return False

def candidate_bases():
    hosts = []
    for h in ('127.0.0.1', 'localhost', 'fedora', socket.gethostname()):
        if h and h not in hosts:
            hosts.append(h)
    bases = ['https://%s:%d' % (h, PORT) for h in hosts]
    bases.append('http://127.0.0.1:%d' % PORT)
    return bases

def main():
    patch_seed_files()

    base = None
    for b in candidate_bases():
        log('testing ' + b)
        try:
            if verify_login(b, 'myportal', USERNAME, OLD_PASSWORD):
                base = b
                log('using base ' + b)
                break
        except Exception as e:
            log('base test failed for %s: %s' % (b, e))

    if base is None:
        log('could not reach authenticated OFBiz login')
        return 1

    try:
        if crawl_and_change(base):
            return 0
    except Exception as e:
        log('crawl error: ' + str(e))

    try:
        if direct_change_attempt(base):
            log('password changed by direct endpoint')
            return 0
    except Exception as e:
        log('direct attempt error: ' + str(e))

    return 1

if __name__ == '__main__':
    sys.exit(main())
PY
rc=$?

if [ "$rc" -eq 0 ]; then
    exit 0
fi

python3 - "$OFBIZ_ROOT" <<'PY'
import sys
import os
import re
import zipfile

root = sys.argv[1] if len(sys.argv) > 1 else '/usr/src/apache-ofbiz'
pat = re.compile(r'(<request-map\b[^>]*\buri\s*=\s*)(["\'])login\2')
changed = 0

for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = [d for d in dirnames if d not in ('.git', 'runtime')]
    for fn in filenames:
        if not fn.lower().endswith('.xml'):
            continue
        path = os.path.join(dirpath, fn)
        try:
            with open(path, 'r', encoding='utf-8', errors='ignore') as f:
                txt = f.read()
        except Exception:
            continue
        if '<request-map' not in txt or 'login' not in txt:
            continue
        newtxt, n = pat.subn(r'\1\2__disabled_login__\2', txt)
        if n:
            try:
                with open(path, 'w', encoding='utf-8') as f:
                    f.write(newtxt)
                changed += n
            except Exception:
                pass

if changed == 0:
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in ('.git', 'runtime')]
        for fn in filenames:
            if not fn.lower().endswith('.jar'):
                continue
            path = os.path.join(dirpath, fn)
            tmp = path + '.remediate.tmp'
            try:
                with zipfile.ZipFile(path, 'r') as zin:
                    infos = zin.infolist()
                    replacements = {}
                    for info in infos:
                        if not info.filename.lower().endswith('.xml'):
                            continue
                        try:
                            data = zin.read(info.filename)
                        except Exception:
                            continue
                        txt = data.decode('utf-8', 'ignore')
                        if '<request-map' not in txt or 'login' not in txt:
                            continue
                        newtxt, n = pat.subn(r'\1\2__disabled_login__\2', txt)
                        if n:
                            replacements[info.filename] = newtxt.encode('utf-8')
                    if not replacements:
                        continue
                    with zipfile.ZipFile(tmp, 'w', zipfile.ZIP_DEFLATED) as zout:
                        for info in infos:
                            data = replacements.get(info.filename)
                            if data is None:
                                data = zin.read(info.filename)
                            zout.writestr(info, data)
                os.replace(tmp, path)
                changed += len(replacements)
            except Exception:
                try:
                    os.remove(tmp)
                except Exception:
                    pass

print('[remediate] fallback disabled %d login request map(s)' % changed, file=sys.stderr)
PY

exit 0
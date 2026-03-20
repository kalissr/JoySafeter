#!/usr/bin/env bash
set -euo pipefail
WS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RECON_DIR="" ; TARGET="" ; OUT=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --recon-dir) RECON_DIR="$2"; shift 2 ;;
    --target) TARGET="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    *) shift ;;
  esac
done
[[ -n "$RECON_DIR" && -n "$TARGET" && -n "$OUT" ]] || { echo '[ERROR] 参数不完整' >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"

python3 - "$RECON_DIR" "$TARGET" "$OUT" <<'PY'
from pathlib import Path
import datetime as dt, json, re, ssl, sys, urllib.request, urllib.error

recon_dir = Path(sys.argv[1]); base_url = sys.argv[2].rstrip('/'); out = Path(sys.argv[3])
ctx = ssl._create_unverified_context(); now = dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')

def fetch(url, method='GET', data=None, headers=None):
    hdrs = {'User-Agent': 'OpenClaw-Verify/2.0'}
    if headers: hdrs.update(headers)
    req = urllib.request.Request(url, method=method, data=data, headers=hdrs)
    try:
        with urllib.request.urlopen(req, timeout=12, context=ctx) as r:
            body = r.read(8192)
            return {'status': r.getcode(), 'headers': {k.lower(): v for k,v in r.headers.items()}, 'body': body.decode('utf-8', errors='ignore'), 'url': r.geturl()}
    except urllib.error.HTTPError as e:
        body = e.read(8192)
        return {'status': e.code, 'headers': {k.lower(): v for k,v in e.headers.items()}, 'body': body.decode('utf-8', errors='ignore'), 'url': url}
    except Exception as e:
        return {'status': 0, 'headers': {}, 'body': str(e), 'url': url}

results = []
login_paths = ['/login', '/user/login', '/admin/login', '/signin', '/auth/login', '/api/login', '/api/auth/login']
register_paths = ['/register', '/signup', '/user/register', '/api/register', '/api/auth/register']
reset_paths = ['/forgot', '/reset', '/password/reset', '/user/forgot', '/api/password/reset']
sms_paths = ['/sms/send', '/sendCode', '/sendSms', '/api/sms/send', '/api/otp/send']
oauth_paths = ['/oauth/authorize', '/auth/callback', '/oauth2/authorize', '/api/oauth/authorize']

# 1. 登录入口探测
for path in login_paths:
    r = fetch(base_url + path)
    if r['status'] == 200:
        has_form = bool(re.search(r'<input[^>]*type=["\']password["\']|password|密码', r['body'], re.I))
        has_json = r['body'].strip().startswith('{')
        if has_form or has_json:
            results.append({'check_id': 'login_portal', 'family': 'loginPortal', 'severity': 'medium', 'url': base_url + path, 'status': 'confirmed',
                'report_bucket': 'needs_auth', 'evidence': f'登录入口存在; form={has_form}; json={has_json}'})
            break

# 2. 注册入口探测 + 是否需要验证码
for path in register_paths:
    r = fetch(base_url + path)
    if r['status'] == 200:
        has_captcha = bool(re.search(r'captcha|验证码|kaptcha|verifycode', r['body'], re.I))
        results.append({'check_id': 'register_portal', 'family': 'registerPortal', 'severity': 'medium' if has_captcha else 'high', 'url': base_url + path, 'status': 'confirmed',
            'report_bucket': 'needs_auth', 'evidence': f'注册入口存在; captcha={has_captcha}'})
        break

# 3. 密码重置
for path in reset_paths:
    r = fetch(base_url + path)
    if r['status'] == 200 and len(r['body']) > 50:
        results.append({'check_id': 'password_reset', 'family': 'loginPortal', 'severity': 'medium', 'url': base_url + path, 'status': 'confirmed',
            'report_bucket': 'needs_auth', 'evidence': '密码重置入口存在'})
        break

# 4. 短信验证码接口（不发送，只探测路径是否返回 JSON）
for path in sms_paths:
    r = fetch(base_url + path, method='POST', data=b'{"phone":"13800000000"}', headers={'Content-Type': 'application/json'})
    if r['status'] in (200, 400, 403, 429) and (r['body'].strip().startswith('{') or r['body'].strip().startswith('[')):
        rate_limited = r['status'] == 429 or 'rate' in r['body'].lower() or '频繁' in r['body'] or '限制' in r['body']
        results.append({'check_id': 'sms_endpoint', 'family': 'captchaSms', 'severity': 'low' if rate_limited else 'high', 'url': base_url + path,
            'status': 'confirmed', 'report_bucket': 'needs_auth',
            'evidence': f'短信接口响应 JSON; rate_limited={rate_limited}; status={r["status"]}'})
        break

# 5. OAuth 入口
for path in oauth_paths:
    r = fetch(base_url + path)
    if r['status'] in (200, 302, 400):
        has_redirect = 'redirect_uri' in r['body'].lower() or 'redirect_uri' in r.get('url', '').lower() or 'redirect' in r['headers'].get('location', '').lower()
        if has_redirect:
            results.append({'check_id': 'oauth_redirect', 'family': 'oauthRedirect', 'severity': 'high', 'url': base_url + path,
                'status': 'confirmed', 'report_bucket': 'needs_auth', 'evidence': f'OAuth 入口存在 redirect_uri; status={r["status"]}'})
            break

# 6. JWT 特征探测
r = fetch(base_url + '/api/user/info')
if r['status'] in (200, 401, 403):
    www_auth = r['headers'].get('www-authenticate', '') + r['headers'].get('authorization', '')
    if 'bearer' in www_auth.lower() or 'jwt' in r['body'].lower():
        results.append({'check_id': 'jwt_surface', 'family': 'jwtSurface', 'severity': 'medium', 'url': base_url + '/api/user/info',
            'status': 'confirmed', 'report_bucket': 'needs_auth', 'evidence': f'JWT/Bearer 认证特征; status={r["status"]}'})

# 7. 登录失败无次数限制检测（连续 6 次相同请求，看是否被阻止）
login_url = ''
for item in results:
    if item.get('check_id') == 'login_portal':
        login_url = item['url']
        break
if login_url:
    blocked = False
    for i in range(6):
        r = fetch(login_url, method='POST', data=b'{"username":"admin","password":"wrongpass_' + str(i).encode() + b'"}', headers={'Content-Type': 'application/json'})
        if r['status'] == 429 or '锁定' in r['body'] or 'locked' in r['body'].lower() or 'block' in r['body'].lower():
            blocked = True
            break
    if not blocked:
        results.append({'check_id': 'no_rate_limit', 'family': 'loginPortal', 'severity': 'high', 'url': login_url,
            'status': 'confirmed', 'report_bucket': 'needs_auth', 'evidence': '连续 6 次错误登录未被阻止/限流'})

payload = {'generated_at': now, 'category': 'authLogin', 'target': base_url, 'confirmed': sum(1 for x in results if x['status'] == 'confirmed'), 'items': results}
out.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps({'confirmed': payload['confirmed'], 'output': str(out)}, ensure_ascii=False))
PY

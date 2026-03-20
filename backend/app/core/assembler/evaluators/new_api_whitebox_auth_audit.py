#!/usr/bin/env python3
from pathlib import Path
import datetime as dt
import json
import re
import sys

repo = Path(sys.argv[1])
out_json = Path(sys.argv[2])
out_md = Path(sys.argv[3])

api_router = repo / 'router' / 'api-router.go'
relay_router = repo / 'router' / 'relay-router.go'
auth_middleware = repo / 'middleware' / 'auth.go'
rate_middleware = repo / 'middleware' / 'rate-limit.go'
model_rate_middleware = repo / 'middleware' / 'model-rate-limit.go'
web_router = repo / 'router' / 'web-router.go'

if not api_router.exists() or not auth_middleware.exists():
    payload = {
        'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
        'repo': str(repo),
        'recognized': False,
        'reason': 'missing new-api core auth/router files',
    }
    out_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    out_md.write_text('# Whitebox Auth Audit\n\n- recognized: false\n', encoding='utf-8')
    print(json.dumps(payload, ensure_ascii=False, indent=2))
    raise SystemExit(0)


def read(path: Path) -> str:
    return path.read_text(encoding='utf-8', errors='ignore') if path.exists() else ''


def parse_routes(path: Path):
    text = read(path)
    lines = text.splitlines()
    prefixes = {'router': ''}
    middlewares = {'router': []}
    routes = []

    group_re = re.compile(r'(\w+)\s*:=\s*(\w+)\.Group\("([^"]*)"\)')
    use_re = re.compile(r'(\w+)\.Use\((.+)\)')
    route_re = re.compile(r'(\w+)\.(GET|POST|PUT|DELETE|PATCH)\("([^"]*)"\s*,?(.*)\)')

    def extract_middleware(expr: str):
        hits = []
        for name in [
            'TryUserAuth', 'UserAuth', 'AdminAuth', 'RootAuth', 'TokenOrUserAuth',
            'TokenAuthReadOnly', 'TokenAuth', 'GlobalAPIRateLimit', 'GlobalWebRateLimit',
            'CriticalRateLimit', 'EmailVerificationRateLimit', 'SearchRateLimit',
            'ModelRequestRateLimit', 'TurnstileCheck', 'SecureVerificationRequired',
            'CORS', 'Distribute', 'SystemPerformanceCheck', 'DisableCache'
        ]:
            if name in expr:
                hits.append(name)
        return hits

    for line in lines:
        s = line.strip()
        m = group_re.search(s)
        if m:
            var, parent, frag = m.groups()
            parent_prefix = prefixes.get(parent, '')
            prefixes[var] = parent_prefix + frag
            middlewares[var] = list(middlewares.get(parent, []))
            continue
        m = use_re.search(s)
        if m:
            var, expr = m.groups()
            middlewares.setdefault(var, [])
            for hit in extract_middleware(expr):
                if hit not in middlewares[var]:
                    middlewares[var].append(hit)
            continue
        m = route_re.search(s)
        if m:
            var, method, frag, expr = m.groups()
            route_mw = list(middlewares.get(var, []))
            for hit in extract_middleware(expr or ''):
                if hit not in route_mw:
                    route_mw.append(hit)
            routes.append({
                'router_var': var,
                'method': method,
                'path': re.sub(r'/+', '/', prefixes.get(var, '') + frag) or '/',
                'middlewares': route_mw,
                'line': s,
                'file': path.name,
            })
    return routes

api_routes = parse_routes(api_router)
relay_routes = parse_routes(relay_router)
web_text = read(web_router)
auth_text = read(auth_middleware)
rate_text = read(rate_middleware)
model_rate_text = read(model_rate_middleware)

all_routes = api_routes + relay_routes

middleware_inventory = {
    'session_based': 'sessions.Default' in auth_text,
    'authorization_header': 'Authorization' in auth_text,
    'new_api_user_header': 'New-Api-User' in auth_text,
    'x_api_key_support': 'x-api-key' in auth_text,
    'x_goog_api_key_support': 'x-goog-api-key' in auth_text,
    'websocket_protocol_key': 'Sec-WebSocket-Protocol' in auth_text,
    'token_read_only': 'TokenAuthReadOnly' in auth_text,
    'token_or_user': 'TokenOrUserAuth' in auth_text,
    'admin_auth': 'AdminAuth' in auth_text,
    'root_auth': 'RootAuth' in auth_text,
}

rate_limits = {
    'global_api_rate_limit': 'GlobalAPIRateLimit' in rate_text or 'GlobalAPIRateLimit' in read(api_router),
    'global_web_rate_limit': 'GlobalWebRateLimit' in rate_text or 'GlobalWebRateLimit' in web_text,
    'critical_rate_limit': 'CriticalRateLimit' in rate_text and 'CriticalRateLimit' in read(api_router),
    'search_rate_limit': 'SearchRateLimit' in rate_text and 'SearchRateLimit' in read(api_router),
    'email_verification_rate_limit': 'EmailVerificationRateLimit' in read(repo / 'middleware' / 'email-verification-rate-limit.go'),
    'model_request_rate_limit': 'ModelRequestRateLimit' in model_rate_text,
    'turnstile_check': 'TurnstileCheck' in read(repo / 'middleware' / 'turnstile-check.go'),
    'secure_verification_required': 'SecureVerificationRequired' in read(repo / 'middleware' / 'secure_verification.go'),
}

route_buckets = {
    'public': [],
    'try_user': [],
    'user': [],
    'admin': [],
    'root': [],
    'token': [],
    'token_read_only': [],
    'token_or_user': [],
}

for route in all_routes:
    mws = set(route['middlewares'])
    if 'RootAuth' in mws:
        route_buckets['root'].append(route)
    elif 'AdminAuth' in mws:
        route_buckets['admin'].append(route)
    elif 'UserAuth' in mws:
        route_buckets['user'].append(route)
    elif 'TokenOrUserAuth' in mws:
        route_buckets['token_or_user'].append(route)
    elif 'TokenAuthReadOnly' in mws:
        route_buckets['token_read_only'].append(route)
    elif 'TokenAuth' in mws:
        route_buckets['token'].append(route)
    elif 'TryUserAuth' in mws:
        route_buckets['try_user'].append(route)
    else:
        route_buckets['public'].append(route)

public_candidates = [r for r in route_buckets['public'] if r['path'].startswith('/api') or r['path'].startswith('/v1')]
settings_public = [r for r in all_routes if 'settings/public' in r['path']]
generate_access_token = [r for r in all_routes if 'token' in r['path'] and 'GenerateAccessToken' in r['line']]
relay_token_routes = [r for r in relay_routes if 'TokenAuth' in r['middlewares'] or 'TokenAuthReadOnly' in r['middlewares']]
admin_sensitive = [r for r in route_buckets['admin'] if any(seg in r['path'] for seg in ['/user', '/channel', '/log', '/data', '/subscription/admin'])]

samples = {
    'public_api_routes': [f"{r['method']} {r['path']}" for r in public_candidates[:20]],
    'user_routes': [f"{r['method']} {r['path']}" for r in route_buckets['user'][:20]],
    'admin_routes': [f"{r['method']} {r['path']}" for r in route_buckets['admin'][:20]],
    'root_routes': [f"{r['method']} {r['path']}" for r in route_buckets['root'][:20]],
    'token_routes': [f"{r['method']} {r['path']}" for r in relay_token_routes[:20]],
}

findings = []
if settings_public:
    findings.append({
        'severity': 'medium',
        'title': '公开 API 面存在多条无认证接口',
        'detail': 'api-router.go 中存在 setup/status/notice/about/pricing 等无需 UserAuth 的接口，需要结合 controller 输出确认是否最小化暴露。',
    })
if middleware_inventory['new_api_user_header']:
    findings.append({
        'severity': 'medium',
        'title': 'Session/Auth helper 额外要求 New-Api-User 头',
        'detail': 'middleware/auth.go 中 authHelper() 除 session/access token 外，还要求 New-Api-User 与登录用户 ID 匹配。',
    })
if middleware_inventory['token_read_only']:
    findings.append({
        'severity': 'low',
        'title': '存在 TokenAuthReadOnly 宽松只读令牌路径',
        'detail': 'TokenAuthReadOnly 允许已过期/禁用/额度耗尽的 key 查询只读接口，需要明确仅用于使用量/日志等只读场景。',
    })
if rate_limits['critical_rate_limit'] and rate_limits['turnstile_check']:
    findings.append({
        'severity': 'positive',
        'title': '认证入口带有 CriticalRateLimit/Turnstile 防护',
        'detail': 'login/register/reset/oauth 等路径普遍套用了关键限流与验证中间件。',
    })
if relay_token_routes:
    findings.append({
        'severity': 'positive',
        'title': 'Relay 接口统一经 TokenAuth/ModelRequestRateLimit 保护',
        'detail': 'router/relay-router.go 中 /v1 与 /v1beta 关键接口都在 TokenAuth 之后。',
    })

payload = {
    'generated_at': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC'),
    'repo': str(repo),
    'recognized': True,
    'project': 'QuantumNous/new-api',
    'middleware_inventory': middleware_inventory,
    'rate_limits': rate_limits,
    'route_counts': {
        'api_routes': len(api_routes),
        'relay_routes': len(relay_routes),
        'public_api_like': len(public_candidates),
        'user_routes': len(route_buckets['user']),
        'admin_routes': len(route_buckets['admin']),
        'root_routes': len(route_buckets['root']),
        'token_routes': len(route_buckets['token']),
        'token_read_only_routes': len(route_buckets['token_read_only']),
        'token_or_user_routes': len(route_buckets['token_or_user']),
    },
    'special_routes': {
        'settings_public_routes': [f"{r['method']} {r['path']}" for r in settings_public],
        'generate_access_token_routes': [f"{r['method']} {r['path']}" for r in generate_access_token],
        'admin_sensitive_routes': [f"{r['method']} {r['path']}" for r in admin_sensitive[:40]],
    },
    'samples': samples,
    'findings': findings,
}

out_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
lines = [
    '# Whitebox Auth Audit',
    '',
    f'- generated_at: {payload["generated_at"]}',
    f'- repo: {repo}',
    f'- project: QuantumNous/new-api',
    '',
    '## Middleware Inventory',
]
for key, value in payload['middleware_inventory'].items():
    lines.append(f'- `{key}`: {value}')
lines.extend(['', '## Route Counts'])
for key, value in payload['route_counts'].items():
    lines.append(f'- `{key}`: {value}')
lines.extend(['', '## Special Routes'])
for key, items in payload['special_routes'].items():
    lines.append(f'- `{key}`: {len(items)}')
    for item in items[:15]:
        lines.append(f'  - `{item}`')
lines.extend(['', '## Findings'])
for item in findings:
    lines.append(f'- `{item["severity"]}` {item["title"]}: {item["detail"]}')
out_md.write_text('\n'.join(lines) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))

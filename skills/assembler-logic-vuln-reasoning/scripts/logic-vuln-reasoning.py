#!/usr/bin/env python3
"""
logic-vuln-reasoning.py — LLM 驱动的多轮逻辑漏洞推理引擎

架构：LLM 做决策者，Python 做执行者。
每一轮：LLM 分析上下文 → 输出测试指令 → Python 执行 → 结果喂回 LLM → 下一轮。
"""

import argparse
import base64
import datetime as dt
import hashlib
import html
import json
import os
import re
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

VERSION = "1.0.0"
MAX_BODY_PREVIEW = 2000
SSL_CTX = ssl._create_unverified_context()
USER_AGENT = "OpenClaw-LogicReasoning/1.0"

# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def parse_args():
    p = argparse.ArgumentParser(description="LLM-driven multi-round logic vulnerability reasoning engine")
    p.add_argument("--recon-dir", required=True, help="recon pipeline output directory")
    p.add_argument("--target", required=True, help="target base URL")
    p.add_argument("--max-rounds", type=int, default=5)
    p.add_argument("--timeout", type=int, default=900, help="total timeout in seconds")
    p.add_argument("--agent", default="exploit", help="OpenClaw agent id")
    p.add_argument("--thinking", default="high", choices=["off","minimal","low","medium","high"])
    p.add_argument("--dry-run", action="store_true", help="print prompts without calling LLM")
    return p.parse_args()

# ---------------------------------------------------------------------------
# HTTP executor
# ---------------------------------------------------------------------------

def http_request(url, method="GET", data=None, headers=None, follow_redirects=False, timeout=12):
    hdrs = {"User-Agent": USER_AGENT, "Accept": "*/*"}
    if headers:
        hdrs.update(headers)
    req = urllib.request.Request(url, method=method, data=data, headers=hdrs)
    start = time.monotonic()
    try:
        opener = urllib.request.build_opener(urllib.request.HTTPHandler, urllib.request.HTTPSHandler(context=SSL_CTX))
        if not follow_redirects:
            class NoRedirect(urllib.request.HTTPRedirectHandler):
                def redirect_request(self, req, fp, code, msg, headers, newurl):
                    return None
            opener = urllib.request.build_opener(NoRedirect, urllib.request.HTTPSHandler(context=SSL_CTX))
        with opener.open(req, timeout=timeout) as r:
            body = r.read(32768)
            elapsed = int((time.monotonic() - start) * 1000)
            return {
                "status": r.getcode(),
                "headers": {k.lower(): v for k, v in r.headers.items()},
                "body": body.decode("utf-8", errors="replace"),
                "final_url": r.geturl(),
                "elapsed_ms": elapsed,
            }
    except urllib.error.HTTPError as e:
        body = e.read(32768) if e.fp else b""
        elapsed = int((time.monotonic() - start) * 1000)
        return {
            "status": e.code,
            "headers": {k.lower(): v for k, v in e.headers.items()},
            "body": body.decode("utf-8", errors="replace"),
            "final_url": url,
            "elapsed_ms": elapsed,
        }
    except Exception as e:
        elapsed = int((time.monotonic() - start) * 1000)
        return {
            "status": 0,
            "headers": {},
            "body": f"[CONNECTION ERROR] {e}",
            "final_url": url,
            "elapsed_ms": elapsed,
        }


def execute_test(base_url, test: dict) -> dict:
    """Execute a single test instruction from the LLM."""
    raw_url = test.get("url", "/")
    if raw_url.startswith("http"):
        url = raw_url
    else:
        url = base_url.rstrip("/") + ("" if raw_url.startswith("/") else "/") + raw_url

    method = test.get("method", "GET").upper()
    content_type = test.get("content_type", "form")
    body_dict = test.get("body", {})
    extra_headers = test.get("headers", {})

    req_headers = dict(extra_headers)
    data = None
    if body_dict and method in ("POST", "PUT", "PATCH"):
        if content_type == "json":
            data = json.dumps(body_dict).encode()
            req_headers["Content-Type"] = "application/json"
        else:
            data = urllib.parse.urlencode(body_dict).encode()
            req_headers["Content-Type"] = "application/x-www-form-urlencoded"

    resp = http_request(url, method=method, data=data, headers=req_headers)

    result = {
        "test": {k: v for k, v in test.items() if k != "expect"},
        "expect": test.get("expect", ""),
        "status": resp["status"],
        "headers_subset": {k: v for k, v in resp["headers"].items()
                          if k in ("location", "set-cookie", "content-type", "www-authenticate",
                                   "x-frame-options", "content-security-policy", "server")},
        "body_length": len(resp["body"]),
        "body_preview": resp["body"][:MAX_BODY_PREVIEW],
        "redirect_to": resp["headers"].get("location", ""),
        "title": extract_title(resp["body"]),
        "elapsed_ms": resp["elapsed_ms"],
    }

    cookie_val = resp["headers"].get("set-cookie", "")
    if cookie_val:
        result["set_cookie"] = cookie_val
        decoded = decode_flask_session(cookie_val)
        if decoded:
            result["flask_session_decoded"] = decoded

    csrf = extract_csrf(resp["body"])
    if csrf:
        result["csrf_token"] = csrf

    return result


# ---------------------------------------------------------------------------
# Built-in analysis (deterministic, no LLM needed)
# ---------------------------------------------------------------------------

def decode_flask_session(cookie_str: str) -> dict | None:
    """Decode the payload portion of a Flask itsdangerous session cookie."""
    match = re.search(r"session=([A-Za-z0-9_-]+\.?[A-Za-z0-9_-]*\.?[A-Za-z0-9_-]*)", cookie_str)
    if not match:
        return None
    token = match.group(1)
    parts = token.split(".")
    if len(parts) < 2:
        return None
    payload = parts[0]
    padding = 4 - len(payload) % 4
    if padding != 4:
        payload += "=" * padding
    try:
        decoded = base64.urlsafe_b64decode(payload)
        if decoded.startswith(b"{"):
            return json.loads(decoded)
        # Flask uses zlib compression if payload starts with '.'
        import zlib
        try:
            decoded = zlib.decompress(decoded)
            return json.loads(decoded)
        except Exception:
            return {"raw": decoded.decode("utf-8", errors="replace")}
    except Exception:
        return None


def extract_title(body: str) -> str:
    m = re.search(r"<title[^>]*>(.*?)</title>", body, re.I | re.S)
    return html.unescape(m.group(1).strip())[:200] if m else ""


def extract_csrf(body: str) -> str | None:
    patterns = [
        r'name=["\']csrf[_-]?token["\'][^>]*value=["\']([^"\']+)["\']',
        r'name=["\']_csrf["\'][^>]*value=["\']([^"\']+)["\']',
        r'name=["\']csrfmiddlewaretoken["\'][^>]*value=["\']([^"\']+)["\']',
        r'name=["\']_token["\'][^>]*value=["\']([^"\']+)["\']',
    ]
    for pat in patterns:
        m = re.search(pat, body, re.I)
        if m:
            return m.group(1)
    return None


def fingerprint_from_response(resp_body: str, cookie_str: str) -> dict:
    """Cross-validate framework fingerprint from cookie format + 404 page."""
    fp = {"detected": [], "conflicts": []}
    if re.search(r"session=eyJ", cookie_str):
        fp["detected"].append("flask/itsdangerous")
    if "<!doctype html>" in resp_body.lower() and "the requested url was not found on the server" in resp_body.lower():
        fp["detected"].append("werkzeug/flask")
    if "JSESSIONID" in cookie_str:
        fp["detected"].append("java/servlet")
    if "PHPSESSID" in cookie_str:
        fp["detected"].append("php")
    if "ASP.NET_SessionId" in cookie_str:
        fp["detected"].append("asp.net")
    return fp


def compute_diff(baseline: dict, current: dict) -> dict:
    d = {}
    if baseline.get("status") != current.get("status"):
        d["status_changed"] = f'{baseline.get("status")} -> {current.get("status")}'
    bl = baseline.get("body_length", 0)
    cl = current.get("body_length", 0)
    if bl and cl and abs(bl - cl) / max(bl, 1) > 0.1:
        d["body_length_delta"] = cl - bl
    if baseline.get("title") != current.get("title"):
        d["title_changed"] = f'{baseline.get("title", "")} -> {current.get("title", "")}'
    if baseline.get("redirect_to") != current.get("redirect_to"):
        d["redirect_changed"] = f'{baseline.get("redirect_to", "")} -> {current.get("redirect_to", "")}'
    return d if d else None


# ---------------------------------------------------------------------------
# LLM interface — OpenAI-compatible API (codex.0u0o.com)
# ---------------------------------------------------------------------------

LLM_API_URL = os.environ.get("LLM_API_URL", "https://codex.0u0o.com/v1/chat/completions")
LLM_API_KEY = os.environ.get("LLM_API_KEY", "sk-fb320a974675ebbab33c0fdc43139a513edceffd7606ef015afa66a195012d60")
LLM_MODEL = os.environ.get("LLM_MODEL", "gpt-5.4")


def ask_llm(agent_id: str, thinking: str, prompt: str, dry_run: bool = False) -> str:
    """Call LLM via OpenAI-compatible chat completions API."""
    if dry_run:
        print(f"\n[DRY-RUN] Prompt ({len(prompt)} chars):\n{prompt[:500]}...\n")
        return '{"hypotheses":[]}'

    body = json.dumps({
        "model": LLM_MODEL,
        "max_tokens": 4096,
        "messages": [
            {"role": "system", "content": "你是一个资深渗透测试专家。请严格按要求的 JSON 格式输出，不要输出其他内容。"},
            {"role": "user", "content": prompt},
        ],
    }).encode()
    headers = {
        "Content-Type": "application/json",
        "Authorization": f"Bearer {LLM_API_KEY}",
    }
    req = urllib.request.Request(LLM_API_URL, data=body, headers=headers, method="POST")
    try:
        ctx = ssl._create_unverified_context()
        with urllib.request.urlopen(req, timeout=180, context=ctx) as r:
            resp = json.loads(r.read())
            text = resp.get("choices", [{}])[0].get("message", {}).get("content", "")
            model_used = resp.get("model", LLM_MODEL)
            usage = resp.get("usage", {})
            print(f"[LLM] model={model_used} prompt_tokens={usage.get('prompt_tokens',0)} completion_tokens={usage.get('completion_tokens',0)}")
            return text
    except urllib.error.HTTPError as e:
        err_body = e.read(2048).decode("utf-8", errors="replace") if e.fp else ""
        print(f"[LLM] HTTP {e.code}: {err_body[:300]}", file=sys.stderr)
        return '{"hypotheses":[]}'
    except Exception as e:
        print(f"[LLM] Error: {e}", file=sys.stderr)
        return '{"hypotheses":[]}'


def parse_llm_json(text: str) -> dict:
    """Extract the first JSON object from LLM response text."""
    # Try the whole text first
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        pass
    # Find JSON block in markdown code fence
    m = re.search(r"```(?:json)?\s*\n(\{.*?\})\s*\n```", text, re.S)
    if m:
        try:
            return json.loads(m.group(1))
        except json.JSONDecodeError:
            pass
    # Find first { ... } block
    depth = 0
    start = None
    for i, ch in enumerate(text):
        if ch == "{":
            if depth == 0:
                start = i
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0 and start is not None:
                try:
                    return json.loads(text[start:i + 1])
                except json.JSONDecodeError:
                    start = None
    return {"hypotheses": [], "parse_error": "Failed to extract JSON from LLM response"}


# ---------------------------------------------------------------------------
# Recon data loader
# ---------------------------------------------------------------------------

def load_recon(recon_dir: Path) -> dict:
    """Load all available recon artifacts from the pipeline output directory."""
    ctx = {}

    # Interface inventory
    for f in sorted(recon_dir.glob("interface-inventory-*.json"), reverse=True):
        ctx["interface_inventory"] = json.loads(f.read_text(encoding="utf-8"))
        break

    # Web scrape
    ws = recon_dir / "web-scrape-summary.json"
    if ws.exists():
        ctx["web_scrape"] = json.loads(ws.read_text(encoding="utf-8"))

    # Nuclei
    for f in sorted(recon_dir.glob("nuclei_*.txt"), reverse=True):
        lines = f.read_text(encoding="utf-8", errors="replace").splitlines()
        ctx["nuclei_findings"] = [l.strip() for l in lines if l.strip() and not l.startswith("[INF]")][:10]
        break

    # Auth surface verification
    for vdir in sorted(recon_dir.glob("verify-*"), reverse=True):
        auth_f = vdir / "auth.json"
        if auth_f.exists():
            ctx["auth_surface"] = json.loads(auth_f.read_text(encoding="utf-8"))
            break

    # Auth regression candidates
    for f in sorted(recon_dir.glob("auth_candidates_*.json"), reverse=True):
        ctx["auth_candidates"] = json.loads(f.read_text(encoding="utf-8"))
        break

    return ctx


def build_round1_prompt(target: str, recon: dict) -> str:
    sections = []
    sections.append(f"你是一个资深渗透测试专家。你的任务是对目标 {target} 进行多轮逻辑漏洞分析。\n")

    if recon.get("interface_inventory"):
        inv = recon["interface_inventory"]
        entries = inv.get("entries", [])
        summary = "\n".join(f"  {e.get('url','')} [{e.get('status','')}] surface={e.get('surface_type','')}"
                          for e in entries[:10])
        sections.append(f"【接口清单】({len(entries)} 个，仅列前10)\n{summary}\n")

    if recon.get("web_scrape"):
        ws = recon["web_scrape"]
        for t in ws.get("targets", [])[:3]:
            sections.append(f"【页面内容 {t.get('url','')}】\n标题: {t.get('title','')}\n文本: {t.get('text_sample','')[:300]}\n")
            if t.get("forms"):
                sections.append(f"【表单】\n{json.dumps(t['forms'], ensure_ascii=False, indent=2)}\n")
            if t.get("script_urls"):
                sections.append(f"【JS资源】 {', '.join(t['script_urls'][:5])}\n")

    if recon.get("nuclei_findings"):
        findings = "\n".join(f"  {f}" for f in recon["nuclei_findings"][:15])
        sections.append(f"【Nuclei 扫描发现】\n{findings}\n")

    if recon.get("auth_surface"):
        items = recon["auth_surface"].get("items", [])
        if items:
            summary = "\n".join(f"  [{it.get('severity','')}] {it.get('check_id','')} @ {it.get('url','')} — {it.get('evidence','')}"
                              for it in items)
            sections.append(f"【认证面验证结果】\n{summary}\n")

    sections.append("""请分析并回答（输出严格 JSON，不要额外文字）：
{
  "app_type": "应用类型描述",
  "tech_stack": ["识别到的技术栈"],
  "business_flows": ["识别到的业务流程"],
  "fingerprint_correction": "如果侦察指纹有误，在此纠正并说明理由，否则为 null",
  "hypotheses": [
    {
      "id": "H1",
      "name": "漏洞假设名称",
      "reasoning": "为什么认为这可能存在，基于哪些证据",
      "severity": "critical/high/medium/low",
      "tests": [
        {
          "method": "POST",
          "url": "/login",
          "content_type": "form",
          "body": {"username": "admin", "password": ""},
          "headers": {},
          "expect": "判定成功的条件描述"
        }
      ]
    }
  ]
}

要求：
1. hypotheses 至少 3 个，优先覆盖：认证绕过、逻辑漏洞、信息泄露
2. 每个 hypothesis 的 tests 必须是可直接执行的 HTTP 请求
3. 如果发现 Flask session cookie，在 tests 中加入 session 解码分析
4. 如果发现无速率限制，生成弱密码测试假设
5. reasoning 中必须引用具体的侦察证据""")

    return "\n".join(sections)


def build_followup_prompt(round_num: int, state: dict) -> str:
    sections = []
    sections.append(f"这是第 {round_num} 轮分析。以下是之前所有轮次的完整上下文：\n")

    for prev in state.get("rounds", []):
        rn = prev["round"]
        sections.append(f"--- 第 {rn} 轮 ---")
        if prev.get("app_type"):
            sections.append(f"应用类型: {prev['app_type']}")
        for h in prev.get("hypotheses", []):
            status = h.get("conclusion", "未验证")
            sections.append(f"\n假设 {h['id']}: {h['name']} (结论: {status})")
            sections.append(f"  推理: {h.get('reasoning', '')}")
            for i, tr in enumerate(h.get("test_results", [])):
                sections.append(f"  测试{i+1}: {tr.get('test',{}).get('method','GET')} {tr.get('test',{}).get('url','')} → HTTP {tr.get('status','?')}")
                sections.append(f"    标题: {tr.get('title','')}")
                sections.append(f"    body长度: {tr.get('body_length','?')}")
                if tr.get("redirect_to"):
                    sections.append(f"    重定向: {tr['redirect_to']}")
                if tr.get("flask_session_decoded"):
                    sections.append(f"    Flask Session: {json.dumps(tr['flask_session_decoded'], ensure_ascii=False)}")
                if tr.get("csrf_token"):
                    sections.append(f"    CSRF Token: {tr['csrf_token']}")
                if tr.get("diff"):
                    sections.append(f"    差异: {json.dumps(tr['diff'], ensure_ascii=False)}")
                sections.append(f"    响应片段: {tr.get('body_preview','')[:400]}")

    confirmed = [f for f in state.get("findings", []) if f.get("confirmed")]
    if confirmed:
        sections.append(f"\n已确认的发现({len(confirmed)} 个):")
        for f in confirmed:
            sections.append(f"  - [{f.get('severity','')}] {f.get('name','')}: {f.get('evidence','')}")

    sections.append(f"""
请进行第 {round_num} 轮分析（输出严格 JSON）：
{{
  "analysis": "对上一轮结果的分析（哪些假设被证实/排除，发现了什么新线索）",
  "hypotheses": [
    {{
      "id": "H{round_num}01",
      "name": "...",
      "reasoning": "基于前几轮结果的推理...",
      "severity": "...",
      "tests": [...]
    }}
  ],
  "attack_chains": [
    {{
      "name": "组合攻击链名称",
      "steps": ["步骤1描述", "步骤2描述"],
      "reasoning": "为什么这些发现可以组合"
    }}
  ]
}}

要求：
1. 不要重复已经测试过的完全相同的请求
2. 根据上一轮结果调整方向——如果发现新线索，深挖它
3. 尝试组合多个发现构造攻击链
4. 如果所有合理假设已经测试完毕，返回空 hypotheses 数组""")

    return "\n".join(sections)


# ---------------------------------------------------------------------------
# Report generator
# ---------------------------------------------------------------------------

def generate_report(state: dict, outdir: Path, timestamp: str):
    lines = []
    lines.append(f"# 逻辑漏洞推理报告 — {state['target']}\n")
    lines.append(f"> 引擎版本: logic-vuln-reasoning v{VERSION}")
    lines.append(f"> 生成时间: {dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%d %H:%M:%S UTC')}")
    lines.append(f"> 总轮次: {len(state.get('rounds', []))}")
    lines.append(f"> 总测试数: {state.get('total_tests', 0)}")
    lines.append(f"> 总发现数: {len(state.get('findings', []))}\n")

    if state.get("app_analysis"):
        a = state["app_analysis"]
        lines.append("## 业务理解\n")
        lines.append(f"- 应用类型: {a.get('app_type', '未识别')}")
        lines.append(f"- 技术栈: {', '.join(a.get('tech_stack', []))}")
        lines.append(f"- 业务流程: {', '.join(a.get('business_flows', []))}")
        if a.get("fingerprint_correction"):
            lines.append(f"- **指纹纠正**: {a['fingerprint_correction']}")
        lines.append("")

    findings = state.get("findings", [])
    confirmed = [f for f in findings if f.get("confirmed")]
    suspected = [f for f in findings if not f.get("confirmed")]

    if confirmed:
        lines.append(f"## 已确认漏洞（{len(confirmed)} 个）\n")
        for i, f in enumerate(confirmed, 1):
            lines.append(f"### {i}. [{f.get('severity','').upper()}] {f.get('name','')}\n")
            lines.append(f"- 推理: {f.get('reasoning','')}")
            lines.append(f"- 证据: {f.get('evidence','')}")
            lines.append(f"- 发现轮次: Round {f.get('round', '?')}")
            lines.append("")

    if suspected:
        lines.append(f"## 疑似/待确认（{len(suspected)} 个）\n")
        for f in suspected:
            lines.append(f"- [{f.get('severity','')}] {f.get('name','')}: {f.get('evidence','')}")
        lines.append("")

    chains = state.get("attack_chains", [])
    if chains:
        lines.append(f"## 组合攻击链（{len(chains)} 条）\n")
        for c in chains:
            lines.append(f"### {c.get('name','')}\n")
            lines.append(f"推理: {c.get('reasoning','')}")
            for j, step in enumerate(c.get("steps", []), 1):
                lines.append(f"{j}. {step}")
            lines.append("")

    lines.append("## 推理过程\n")
    for rnd in state.get("rounds", []):
        lines.append(f"### Round {rnd['round']}\n")
        if rnd.get("analysis"):
            lines.append(f"**分析**: {rnd['analysis']}\n")
        for h in rnd.get("hypotheses", []):
            conclusion = h.get("conclusion", "未验证")
            lines.append(f"- 假设 {h['id']}: {h['name']} → **{conclusion}**")
            lines.append(f"  - 推理: {h.get('reasoning','')[:200]}")
            lines.append(f"  - 测试数: {len(h.get('test_results', []))}")
        lines.append("")

    md_path = outdir / f"logic-reasoning-{timestamp}.md"
    md_path.write_text("\n".join(lines), encoding="utf-8")

    json_path = outdir / f"logic-reasoning-{timestamp}.json"
    json_path.write_text(json.dumps(state, ensure_ascii=False, indent=2, default=str), encoding="utf-8")

    findings_path = outdir / f"logic-findings-{timestamp}.json"
    findings_payload = {
        "generated_at": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC"),
        "engine": f"logic-vuln-reasoning v{VERSION}",
        "target": state["target"],
        "total_rounds": len(state.get("rounds", [])),
        "findings": findings,
        "attack_chains": chains,
    }
    findings_path.write_text(json.dumps(findings_payload, ensure_ascii=False, indent=2), encoding="utf-8")

    return md_path, json_path, findings_path


# ---------------------------------------------------------------------------
# Main reasoning loop
# ---------------------------------------------------------------------------

def run_engine(args):
    recon_dir = Path(args.recon_dir)
    target = args.target.rstrip("/")
    timestamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%d_%H%M%S")
    start_time = time.monotonic()

    print(f"[engine] logic-vuln-reasoning v{VERSION}")
    print(f"[engine] target: {target}")
    print(f"[engine] recon: {recon_dir}")
    print(f"[engine] max_rounds: {args.max_rounds}, timeout: {args.timeout}s")

    recon = load_recon(recon_dir)
    if not recon:
        print("[engine] ERROR: No recon data found")
        sys.exit(1)

    # Capture baseline response
    print("[engine] Capturing baseline response...")
    baseline = http_request(target, follow_redirects=True)
    baseline_info = {
        "status": baseline["status"],
        "title": extract_title(baseline["body"]),
        "body_length": len(baseline["body"]),
        "headers_subset": {k: v for k, v in baseline["headers"].items()
                          if k in ("set-cookie", "server", "content-type", "x-powered-by")},
    }

    cookie_str = baseline["headers"].get("set-cookie", "")
    flask_decoded = decode_flask_session(cookie_str) if cookie_str else None
    fp = fingerprint_from_response(baseline["body"], cookie_str)

    if flask_decoded:
        baseline_info["flask_session_decoded"] = flask_decoded
        print(f"[engine] Flask session decoded: {json.dumps(flask_decoded, ensure_ascii=False)[:200]}")
    if fp["detected"]:
        baseline_info["fingerprint"] = fp
        print(f"[engine] Fingerprint: {fp['detected']}")

    state = {
        "target": target,
        "started_at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "baseline": baseline_info,
        "rounds": [],
        "findings": [],
        "attack_chains": [],
        "total_tests": 0,
        "app_analysis": None,
    }

    empty_rounds = 0

    for round_num in range(1, args.max_rounds + 1):
        elapsed = time.monotonic() - start_time
        if elapsed > args.timeout:
            print(f"[engine] Timeout reached ({int(elapsed)}s)")
            break

        print(f"\n{'='*60}")
        print(f"[engine] Round {round_num}/{args.max_rounds} (elapsed: {int(elapsed)}s)")
        print(f"{'='*60}")

        # Build prompt
        is_round1 = round_num == 1 or (round_num > 1 and not state.get("rounds"))
        if is_round1:
            prompt = build_round1_prompt(target, recon)
            if cookie_str:
                prompt += f"\n\n【Baseline Cookie】\n{cookie_str[:300]}"
            if flask_decoded:
                prompt += f"\n【Flask Session 已解码】\n{json.dumps(flask_decoded, ensure_ascii=False)}"
            if fp["detected"]:
                prompt += f"\n【指纹交叉验证】\n检测到: {fp['detected']}"
        else:
            prompt = build_followup_prompt(round_num, state)

        # Call LLM with retry on failure
        llm_response = ""
        for attempt in range(2):
            print(f"[engine] Calling LLM ({args.agent}, thinking={args.thinking})... (attempt {attempt+1})")
            llm_response = ask_llm(args.agent, args.thinking, prompt, dry_run=args.dry_run)
            if llm_response and llm_response != '{"hypotheses":[]}':
                break
            print(f"[engine] Empty/failed response, retrying in 5s...")
            time.sleep(5)

        parsed = parse_llm_json(llm_response)

        if parsed.get("parse_error"):
            print(f"[engine] WARNING: {parsed['parse_error']}")
            print(f"[engine] Raw response preview: {llm_response[:500]}")

        hypotheses = parsed.get("hypotheses", [])
        print(f"[engine] LLM returned {len(hypotheses)} hypotheses")

        if round_num == 1:
            state["app_analysis"] = {
                "app_type": parsed.get("app_type", ""),
                "tech_stack": parsed.get("tech_stack", []),
                "business_flows": parsed.get("business_flows", []),
                "fingerprint_correction": parsed.get("fingerprint_correction"),
            }
            if state["app_analysis"]["app_type"]:
                print(f"[engine] App type: {state['app_analysis']['app_type']}")
                print(f"[engine] Tech stack: {state['app_analysis']['tech_stack']}")

        if not hypotheses:
            empty_rounds += 1
            print(f"[engine] No hypotheses (empty_rounds={empty_rounds}/2)")
            if empty_rounds >= 2:
                print("[engine] Hypothesis exhaustion — stopping")
                break
            round_data = {
                "round": round_num,
                "analysis": parsed.get("analysis", ""),
                "hypotheses": [],
            }
            state["rounds"].append(round_data)
            continue
        else:
            empty_rounds = 0

        # Execute tests
        round_data = {
            "round": round_num,
            "analysis": parsed.get("analysis", ""),
            "hypotheses": [],
        }

        for h in hypotheses:
            h_data = {
                "id": h.get("id", f"H{round_num}"),
                "name": h.get("name", ""),
                "reasoning": h.get("reasoning", ""),
                "severity": h.get("severity", "medium"),
                "test_results": [],
                "conclusion": "未验证",
            }

            tests = h.get("tests", [])
            if not isinstance(tests, list):
                tests = []
            tests = [t for t in tests if isinstance(t, dict)]
            print(f"\n[test] Hypothesis {h_data['id']}: {h_data['name']} ({len(tests)} tests)")

            for t_idx, test in enumerate(tests):
                # Safety: only allow requests to the target domain
                test_url = test.get("url", "/")
                if test_url.startswith("http") and not test_url.startswith(target):
                    parsed_target = urllib.parse.urlparse(target)
                    parsed_test = urllib.parse.urlparse(test_url)
                    if parsed_test.hostname != parsed_target.hostname:
                        print(f"  [skip] Blocked off-target request: {test_url}")
                        continue

                print(f"  [{t_idx+1}/{len(tests)}] {test.get('method','GET')} {test.get('url','/')}", end="")
                result = execute_test(target, test)
                state["total_tests"] += 1
                print(f" → HTTP {result['status']} ({result['body_length']}B, {result['elapsed_ms']}ms)")

                # Compare with baseline
                diff = compute_diff(baseline_info, result)
                if diff:
                    result["diff"] = diff
                    print(f"       Diff: {diff}")

                h_data["test_results"].append(result)

            round_data["hypotheses"].append(h_data)

        # Collect attack chains from this round
        for chain in parsed.get("attack_chains", []):
            state["attack_chains"].append(chain)

        state["rounds"].append(round_data)

        # Save intermediate state
        state_path = recon_dir / f"logic-reasoning-state-{timestamp}.json"
        state_path.write_text(json.dumps(state, ensure_ascii=False, indent=2, default=str), encoding="utf-8")

    # Final report
    total_elapsed = time.monotonic() - start_time
    state["completed_at"] = dt.datetime.now(dt.timezone.utc).isoformat()
    state["total_elapsed_s"] = int(total_elapsed)

    print(f"\n{'='*60}")
    print(f"[engine] Completed: {len(state['rounds'])} rounds, {state['total_tests']} tests, {int(total_elapsed)}s")

    md_path, json_path, findings_path = generate_report(state, recon_dir, timestamp)
    print(f"[engine] Report: {md_path}")
    print(f"[engine] JSON: {json_path}")
    print(f"[engine] Findings: {findings_path}")

    confirmed = [f for f in state.get("findings", []) if f.get("confirmed")]
    print(f"[engine] Findings: {len(state.get('findings', []))} total, {len(confirmed)} confirmed")

    return state


if __name__ == "__main__":
    args = parse_args()
    run_engine(args)

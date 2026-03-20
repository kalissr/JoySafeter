#!/usr/bin/env python3
"""campaign-planner.py - Attack surface priority planner (Caido-inspired)"""
import argparse, datetime as dt, json, os, re, sys
from collections import defaultdict
from pathlib import Path
from urllib.parse import urlparse

WS = Path(os.environ.get("OPENCLAW_WORKSPACE", "/root/.openclaw/workspace"))
RECON_BASE = WS / "memory" / "recon"

PATTERNS = [
    (re.compile(r"/api/", re.I), 9, "api", "API - test IDOR, injection, auth bypass"),
    (re.compile(r"/graphql", re.I), 9, "graphql", "GraphQL - introspection, batch, IDOR"),
    (re.compile(r"/(auth|oauth|login|sso)", re.I), 9, "auth", "Auth - bypass, token manipulation"),
    (re.compile(r"/(upload|import|attach)", re.I), 8, "upload", "Upload - bypass, path traversal"),
    (re.compile(r"/(admin|manage|dashboard)", re.I), 9, "admin", "Admin - auth bypass, privesc"),
    (re.compile(r"/(order|payment|checkout)", re.I), 8, "business", "Payment - manipulation, bypass"),
    (re.compile(r"/(user|profile|account)", re.I), 7, "user", "User - IDOR, info disclosure"),
    (re.compile(r"/(config|setting|env|debug)", re.I), 8, "config", "Config - info leak, debug"),
    (re.compile(r"/(webhook|callback)", re.I), 7, "webhook", "Callback - SSRF, redirect"),
    (re.compile(r"/(search|query|filter)", re.I), 6, "search", "Search - injection, XSS"),
    (re.compile(r"/(export|download)", re.I), 7, "export", "Export - path traversal, SSRF"),
    (re.compile(r"/(swagger|openapi)", re.I), 6, "apidoc", "API doc - exposed spec"),
]

METHOD_BONUS = {"POST":3, "PUT":3, "PATCH":3, "DELETE":2}
PARAM_IND = [
    (re.compile(r"(id|uid|user_id)=", re.I), 3, "Potential IDOR"),
    (re.compile(r"(url|redirect|next|callback)=", re.I), 3, "Potential SSRF/redirect"),
    (re.compile(r"(file|path|dir|template)=", re.I), 3, "Potential path traversal"),
    (re.compile(r"(q|query|search)=", re.I), 2, "Potential injection"),
]

def score_endpoint(path, method="GET", params=""):
    s, tags, notes = 0, [], []
    for pat, pts, tag, note in PATTERNS:
        if pat.search(path):
            s += pts; tags.append(tag); notes.append(note)
    s += METHOD_BONUS.get(method.upper(), 0)
    for pat, pts, note in PARAM_IND:
        if pat.search(params or path):
            s += pts; notes.append(note)
    return s, tags, notes

def collect_endpoints(recon_dir):
    eps = defaultdict(lambda: {"methods":set(), "count":0, "params":set()})
    for f in sorted(recon_dir.rglob("*.txt")):
        if "subfinder" in f.name or "alive" in f.name:
            continue
        try:
            for line in f.read_text(encoding="utf-8", errors="ignore").splitlines():
                line = line.strip()
                if line.startswith("http"):
                    p = urlparse(line)
                    key = p.scheme + "://" + p.netloc + p.path
                    eps[key]["count"] += 1
                    if p.query:
                        eps[key]["params"].add(p.query)
        except Exception:
            pass
    for f in sorted(recon_dir.rglob("*.json")):
        try:
            data = json.loads(f.read_text(encoding="utf-8"))
            items = data if isinstance(data, list) else data.get("endpoints", data.get("items", []))
            for item in items:
                if isinstance(item, str) and item.startswith("http"):
                    p = urlparse(item)
                    eps[p.scheme + "://" + p.netloc + p.path]["count"] += 1
                elif isinstance(item, dict):
                    url = item.get("url", item.get("endpoint", ""))
                    if url:
                        p = urlparse(url)
                        k = p.scheme + "://" + p.netloc + p.path
                        eps[k]["methods"].add(item.get("method", "GET").upper())
                        eps[k]["count"] += 1
        except Exception:
            pass
    return eps

def build_plan(eps, limit=30):
    scored = []
    for url, meta in eps.items():
        p = urlparse(url)
        methods = meta["methods"] or {"GET"}
        params = "; ".join(list(meta["params"])[:3])
        best_s, best_t, best_n = 0, [], []
        for m in methods:
            s, t, n = score_endpoint(p.path, m, params)
            if s > best_s:
                best_s, best_t, best_n = s, t, n
        scored.append({
            "url": url, "host": p.netloc, "path": p.path,
            "methods": sorted(methods), "score": best_s,
            "tags": best_t, "notes": best_n, "count": meta["count"]
        })
    scored.sort(key=lambda x: (-x["score"], -x["count"]))
    return scored[:limit]

def find_recon_dir(domain):
    today = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d")
    for c in [RECON_BASE / today / domain, RECON_BASE / domain]:
        if c.exists():
            return c
    if RECON_BASE.exists():
        for d in sorted(RECON_BASE.iterdir(), reverse=True):
            if d.is_dir() and (d / domain).is_dir():
                return d / domain
    return None

def main():
    p = argparse.ArgumentParser(description="Campaign Planner")
    p.add_argument("--domain")
    p.add_argument("--recon-dir")
    p.add_argument("--limit", type=int, default=30)
    p.add_argument("--output")
    a = p.parse_args()

    if a.recon_dir:
        rd = Path(a.recon_dir)
    elif a.domain:
        rd = find_recon_dir(a.domain)
        if not rd:
            print("[ERROR] No recon data for " + a.domain, file=sys.stderr)
            sys.exit(1)
    else:
        p.print_help()
        sys.exit(1)

    if not rd.exists():
        print("[ERROR] Dir not found: " + str(rd), file=sys.stderr)
        sys.exit(1)

    eps = collect_endpoints(rd)
    print("[campaign-planner] %d endpoints from %s" % (len(eps), rd))
    plan = build_plan(eps, a.limit)

    for idx, item in enumerate(plan, 1):
        sc = item["score"]
        u = item["url"]
        bar = "#" * min(sc, 30)
        tag_list = ["[" + t + "]" for t in item.get("tags", [])]
        tag_str = " ".join(tag_list)
        print("")
        print("  %d. [%2d] %s" % (idx, sc, bar))
        print("      %s" % u)
        if tag_str:
            print("      %s" % tag_str)
        for nt in item.get("notes", [])[:3]:
            print("      - %s" % nt)

    if a.output:
        out = Path(a.output)
        out.parent.mkdir(parents=True, exist_ok=True)
        payload = {
            "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(),
            "total": len(eps),
            "plan": plan
        }
        out.write_text(json.dumps(payload, indent=2, ensure_ascii=False), encoding="utf-8")
        print("[campaign-planner] Output: " + str(out))

    print("[campaign-planner] Done: %d priority targets (%d total)" % (len(plan), len(eps)))

if __name__ == "__main__":
    main()

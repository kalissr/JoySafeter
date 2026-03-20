#!/usr/bin/env python3
"""event-bridge.py - Real-time finding pipeline (Caido-inspired)"""
import argparse, datetime as dt, hashlib, json, os, re, sys, time
from pathlib import Path

WS = Path(os.environ.get("OPENCLAW_WORKSPACE", "/root/.openclaw/workspace"))
FINDINGS_DIR = WS / "memory" / "runtime" / "findings-inbox"
VAULT_DIR = WS / "memory" / "findings"
QUEUE_FILE = WS / "memory" / "runtime" / "investigation-queue.jsonl"
STATE_FILE = WS / "memory" / "runtime" / "event-bridge-state.json"
RECON_BASE = WS / "memory" / "recon"
POLL_INTERVAL = int(os.environ.get("EVENT_BRIDGE_POLL_INTERVAL", "30"))
MAX_DEDUP = 2000

NOISE_DOMAINS = re.compile(r"(cdn\.|static\.|assets\.|analytics\.|tracking\.|google-analytics|googletagmanager|doubleclick|facebook\.net|hotjar|sentry\.io)", re.I)
NOISE_TITLES = re.compile(r"(missing x-frame|missing x-content|cookie without|strict-transport|content-security-policy not|x-xss-protection)", re.I)

ESCALATION_RULES = {
    "DOM Sink":          {"pattern": re.compile(r"innerHTML|outerHTML|document\.write|eval\(|\.html\(", re.I), "hunter": "xss-hunter", "cooldown": 60, "sev_min": "medium"},
    "CORS Misconfig":    {"pattern": re.compile(r"origin reflected|credentials.*true|allow-origin.*\*", re.I), "hunter": "cors-hunter", "cooldown": 120, "sev_min": "medium"},
    "SSTI":              {"pattern": re.compile(r"template.*inject|ssti|jinja|freemarker", re.I), "hunter": "ssti-hunter", "cooldown": 60, "sev_min": "high"},
    "Open Redirect":     {"pattern": re.compile(r"redirect|location.*=.*http|url.*=.*http", re.I), "hunter": "redirect-hunter", "cooldown": 120, "sev_min": "medium"},
    "JWT Weakness":      {"pattern": re.compile(r"none.*algorithm|HS256|weak.*sign", re.I), "hunter": "auth-hunter", "cooldown": 120, "sev_min": "high"},
    "SSRF":              {"pattern": re.compile(r"ssrf|url.*param|fetch.*url|proxy.*url", re.I), "hunter": "ssrf-hunter", "cooldown": 60, "sev_min": "medium"},
    "GraphQL":           {"pattern": re.compile(r"introspection|graphql.*batch|__schema", re.I), "hunter": "graphql-hunter", "cooldown": 120, "sev_min": "medium"},
    "SQLi":              {"pattern": re.compile(r"sql.*inject|union.*select|blind.*sql", re.I), "hunter": "sqli-hunter", "cooldown": 60, "sev_min": "high"},
    "Sensitive Data":    {"pattern": re.compile(r"api[_-]?key|secret|token|credential", re.I), "hunter": "secrets-hunter", "cooldown": 60, "sev_min": "medium"},
    "RCE":               {"pattern": re.compile(r"rce|remote.*code.*exec|command.*inject", re.I), "hunter": "rce-hunter", "cooldown": 30, "sev_min": "critical"},
    "IDOR":              {"pattern": re.compile(r"idor|insecure.*direct|privilege.*escalat", re.I), "hunter": "idor-hunter", "cooldown": 60, "sev_min": "medium"},
}
SEV = {"info":0,"low":1,"medium":2,"high":3,"critical":4}

def load_state():
    if STATE_FILE.exists(): return json.loads(STATE_FILE.read_text(encoding="utf-8"))
    return {"seen_ids":[],"last_poll":"","cooldowns":{},"stats":{"total":0,"escalated":0,"filtered":0}}

def save_state(s):
    STATE_FILE.parent.mkdir(parents=True,exist_ok=True)
    if len(s["seen_ids"])>MAX_DEDUP: s["seen_ids"]=s["seen_ids"][-MAX_DEDUP:]
    STATE_FILE.write_text(json.dumps(s,indent=2,ensure_ascii=False),encoding="utf-8")

def fid(f):
    raw = "%s%s%s" % (f.get("host",""), f.get("title",""), f.get("path",""))
    return hashlib.sha256(raw.encode()).hexdigest()[:16]

def is_noise(f):
    return bool(NOISE_DOMAINS.search(f.get("host","")) or NOISE_TITLES.search(f.get("title","")))

def check_escalation(f, state):
    now=time.time()
    t=f.get("title","")+" "+f.get("description","")
    sev=f.get("severity","info").lower()
    matched=[]
    for name,rule in ESCALATION_RULES.items():
        if SEV.get(sev,0)<SEV.get(rule["sev_min"],0): continue
        if rule["pattern"].search(t):
            k="%s:%s" % (name, f.get("host",""))
            last=state["cooldowns"].get(k,0)
            if now-last>=rule["cooldown"]:
                state["cooldowns"][k]=now
                matched.append({"rule":name,"hunter":rule["hunter"]})
    return matched

def vault_write(f, sev):
    today=dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d")
    vf=VAULT_DIR / (today + ".md")
    VAULT_DIR.mkdir(parents=True,exist_ok=True)
    ts=dt.datetime.now(dt.timezone.utc).strftime("%H:%M:%S")
    title = f.get("title", "Untitled")
    host = f.get("host", "N/A")
    path = f.get("path", "N/A")
    e = "\n### [%s] %s\n- Host: %s\n- Path: %s\n- Severity: %s\n" % (ts, title, host, path, sev)
    with vf.open("a",encoding="utf-8") as fh: fh.write(e)

def enqueue(f, rules, state):
    QUEUE_FILE.parent.mkdir(parents=True,exist_ok=True)
    for rm in rules:
        entry={"timestamp":dt.datetime.now(dt.timezone.utc).isoformat(),"host":f.get("host",""),"path":f.get("path","/"),"title":f.get("title",""),"severity":f.get("severity","info"),"hunter":rm["hunter"],"rule":rm["rule"],"status":"pending"}
        with QUEUE_FILE.open("a",encoding="utf-8") as fh: fh.write(json.dumps(entry,ensure_ascii=False)+"\n")
        state["stats"]["escalated"]+=1

def collect():
    findings=[]; FINDINGS_DIR.mkdir(parents=True,exist_ok=True)
    for f in sorted(FINDINGS_DIR.glob("*.json")):
        try:
            d=json.loads(f.read_text(encoding="utf-8"))
            items=d if isinstance(d,list) else d.get("items",d.get("findings",[d]))
            findings.extend(items if isinstance(items,list) else [items])
        except: pass
    today=dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d")
    for p in sorted(RECON_BASE.glob(today + "/*/reportable-findings.json")):
        try:
            d=json.loads(p.read_text(encoding="utf-8"))
            findings.extend(d if isinstance(d,list) else d.get("items",[]))
        except: pass
    return findings

def process(findings, state):
    n=0
    for f in findings:
        i=fid(f)
        if i in state["seen_ids"]: continue
        state["seen_ids"].append(i); state["stats"]["total"]+=1
        if is_noise(f): state["stats"]["filtered"]+=1; continue
        sev=f.get("severity","info").lower(); vault_write(f,sev)
        rules=check_escalation(f,state)
        if rules: enqueue(f,rules,state)
        n+=1
    return n

def main():
    p=argparse.ArgumentParser(description="Event Bridge")
    g=p.add_mutually_exclusive_group(required=True)
    g.add_argument("--watch",action="store_true"); g.add_argument("--once",action="store_true")
    g.add_argument("--replay",type=str); g.add_argument("--status",action="store_true")
    a=p.parse_args(); state=load_state()
    if a.status: print(json.dumps(state.get("stats",{}),indent=2)); return
    if a.replay:
        d=json.loads(Path(a.replay).read_text(encoding="utf-8"))
        fs=d if isinstance(d,list) else d.get("items",d.get("findings",[d]))
        n=process(fs,state); save_state(state)
        print("[event-bridge] Replayed: %d" % n); return
    if a.once:
        n=process(collect(),state); save_state(state)
        print("[event-bridge] Scanned: %d" % n); return
    if a.watch:
        print("[event-bridge] Watch mode, poll=%ds" % POLL_INTERVAL)
        while True:
            try:
                n=process(collect(),state)
                state["last_poll"]=dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
                save_state(state)
                if n>0:
                    esc = state["stats"]["escalated"]
                    filt = state["stats"]["filtered"]
                    print("[event-bridge] %d new findings (escalated:%d, filtered:%d)" % (n, esc, filt))
            except KeyboardInterrupt: save_state(state); break
            except Exception as e: print("Error: %s" % e, file=sys.stderr)
            time.sleep(POLL_INTERVAL)

if __name__=="__main__": main()

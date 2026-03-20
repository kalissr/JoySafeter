#!/usr/bin/env python3
"""heuristic-adapter.py - Self-adapting detection rule generator (Caido-inspired)"""
import argparse, datetime as dt, json, os, re, subprocess, sys
from pathlib import Path

WS = Path(os.environ.get("OPENCLAW_WORKSPACE", "/root/.openclaw/workspace"))
TEMPLATES_DIR = WS / "memory" / "runtime" / "ephemeral-templates"
STATE_FILE = WS / "memory" / "runtime" / "heuristic-adapter-state.json"
FINDINGS_DIR = WS / "memory" / "runtime" / "findings-inbox"

TECH_SIGS = {
    "spring": {"headers": [r"x-powered-by.*spring", r"server.*tomcat"], "body": [r"whitelabel error page"], "paths": ["/actuator", "/actuator/env", "/actuator/health"]},
    "django": {"headers": [r"csrfmiddlewaretoken"], "body": [r"You.re seeing this error because"], "paths": ["/admin/", "/__debug__/"]},
    "laravel": {"headers": [r"laravel_session"], "body": [r"PrettyPageHandler"], "paths": ["/telescope", "/_debugbar"]},
    "wordpress": {"headers": [], "body": [r"wp-content", r"wp-includes"], "paths": ["/wp-admin/", "/wp-login.php", "/xmlrpc.php", "/wp-json/wp/v2/"]},
    "express": {"headers": [r"x-powered-by.*express"], "body": [r"cannot (GET|POST)"], "paths": []},
    "php": {"headers": [r"x-powered-by.*php", r"PHPSESSID"], "body": [], "paths": ["/info.php"]},
    "tomcat": {"headers": [r"server.*tomcat"], "body": [r"Apache Tomcat"], "paths": ["/manager/html"]},
    "graphql": {"headers": [], "body": [r"__schema", r"queryType"], "paths": ["/graphql", "/graphiql"]},
}

TEMPLATES = {
    "spring": [{"name":"spring-actuator-env","sev":"high","path":"/actuator/env","match":["property.source"],"note":"Actuator /env exposed - may leak creds"},
               {"name":"spring-heapdump","sev":"critical","path":"/actuator/heapdump","match":["content-length"],"note":"Heap dump accessible"}],
    "django": [{"name":"django-debug","sev":"critical","path":"/nonexistent-trigger","match":["DEBUG = True"],"note":"Django DEBUG=True"}],
    "laravel": [{"name":"laravel-debug","sev":"critical","path":"/nonexistent-trigger","match":["APP_KEY"],"note":"Laravel debug mode"},
                {"name":"laravel-telescope","sev":"high","path":"/telescope","match":["Laravel Telescope"],"note":"Telescope exposed"}],
    "wordpress": [{"name":"wp-xmlrpc","sev":"medium","path":"/xmlrpc.php","match":["XML-RPC server"],"note":"XML-RPC enabled"},
                  {"name":"wp-user-enum","sev":"medium","path":"/wp-json/wp/v2/users","match":["slug"],"note":"User enumeration"}],
    "tomcat": [{"name":"tomcat-manager","sev":"critical","path":"/manager/html","match":["Tomcat Manager"],"note":"Manager exposed"}],
    "graphql": [{"name":"graphql-introspection","sev":"medium","path":"/graphql","match":["__schema"],"note":"Introspection enabled"}],
}

def load_state():
    if STATE_FILE.exists(): return json.loads(STATE_FILE.read_text(encoding="utf-8"))
    return {"targets":{},"templates":[],"feedback":[]}

def save_state(s):
    STATE_FILE.parent.mkdir(parents=True,exist_ok=True)
    STATE_FILE.write_text(json.dumps(s,indent=2,ensure_ascii=False),encoding="utf-8")

def fingerprint(url):
    detected = set()
    try:
        r = subprocess.run(["curl","-sS","-D-","-o/dev/null","--max-time","10",url], capture_output=True, text=True, timeout=15)
        headers = r.stdout or ""
        for tech, sigs in TECH_SIGS.items():
            for pat in sigs.get("headers",[]):
                if re.search(pat, headers, re.I): detected.add(tech); break
    except: pass
    try:
        r = subprocess.run(["curl","-sS","--max-time","10",url], capture_output=True, text=True, timeout=15)
        body = r.stdout or ""
        for tech, sigs in TECH_SIGS.items():
            for pat in sigs.get("body",[]):
                if re.search(pat, body, re.I): detected.add(tech); break
    except: pass
    return list(detected)

def gen_nuclei(tmpl, domain):
    matchers = ""
    for m in tmpl["match"]:
        matchers += "        - type: word\n          words:\n            - \"%s\"\n" % m
    name = tmpl["name"]
    sev = tmpl["sev"]
    note = tmpl["note"]
    path = tmpl["path"]
    return (
        "id: ephemeral-%s\n"
        "info:\n"
        "  name: \"[Ephemeral] %s\"\n"
        "  author: assembler\n"
        "  severity: %s\n"
        "  description: \"%s\"\n"
        "  tags: ephemeral\n"
        "http:\n"
        "  - method: GET\n"
        "    path:\n"
        "      - \"{{BaseURL}}%s\"\n"
        "    matchers-condition: or\n"
        "    matchers:\n"
        "%s"
    ) % (name, name, sev, note, path, matchers)

def create_templates(url, techs, state):
    from urllib.parse import urlparse
    domain = urlparse(url).netloc
    TEMPLATES_DIR.mkdir(parents=True,exist_ok=True)
    created=[]
    for tech in techs:
        for tmpl in TEMPLATES.get(tech,[]):
            if any(t["name"]==tmpl["name"] and t["domain"]==domain for t in state["templates"]): continue
            fname = "ephemeral-%s-%s.yaml" % (domain, tmpl["name"])
            (TEMPLATES_DIR/fname).write_text(gen_nuclei(tmpl, domain), encoding="utf-8")
            rec = {"name":tmpl["name"],"domain":domain,"tech":tech,"sev":tmpl["sev"],"path":str(TEMPLATES_DIR/fname),"created_at":dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")}
            state["templates"].append(rec); created.append(rec)
            print("  [+] %s (%s): %s" % (fname, tmpl["sev"], tmpl["note"]))
    return created

def clean(state):
    n=0
    if TEMPLATES_DIR.exists():
        for f in TEMPLATES_DIR.glob("ephemeral-*.yaml"): f.unlink(); n+=1
    state["templates"]=[]
    print("Cleaned %d templates" % n)
    return n

def main():
    p = argparse.ArgumentParser(description="Heuristic Adapter")
    p.add_argument("--target"); p.add_argument("--tech-stack"); p.add_argument("--domain")
    p.add_argument("--clean-ephemeral", action="store_true"); p.add_argument("--run", action="store_true")
    p.add_argument("--status", action="store_true")
    a = p.parse_args(); state = load_state()
    if a.status:
        tc = len(state.get("templates", []))
        tg = len(state.get("targets", {}))
        print("Templates: %d" % tc)
        print("Targets: %d" % tg)
        for t in state.get("templates", []):
            sv = t.get("sev", "?")
            nm = t.get("name", "?")
            dm = t.get("domain", "?")
            print("  [%s] %s for %s" % (sv, nm, dm))
        return
    if a.clean_ephemeral: clean(state); save_state(state); return
    if a.target:
        from urllib.parse import urlparse
        url = a.target; domain = urlparse(url).netloc
        techs = [t.strip() for t in a.tech_stack.split(",")] if a.tech_stack else fingerprint(url)
        if not techs:
            for tech, sigs in TECH_SIGS.items():
                for pa in sigs.get("paths",[]):
                    try:
                        r = subprocess.run(["curl","-sS","-o/dev/null","-w","%%{http_code}","--max-time","5",url+pa], capture_output=True, text=True, timeout=8)
                        if r.stdout.strip() not in ("000","404","403"): techs.append(tech); break
                    except: pass
        if techs:
            techs = list(set(techs))
            print("[heuristic-adapter] Detected: %s" % ", ".join(techs))
            state["targets"][domain] = {"url":url, "techs":techs}
            created = create_templates(url, techs, state)
            print("[heuristic-adapter] Generated %d new templates" % len(created))
            if a.run and created:
                print("[heuristic-adapter] Running nuclei...")
                subprocess.run(["nuclei","-t",str(TEMPLATES_DIR),"-u",url,"-silent"], timeout=120)
        else: print("[heuristic-adapter] No known tech stack detected")
        save_state(state)
    else: p.print_help()

if __name__=="__main__": main()

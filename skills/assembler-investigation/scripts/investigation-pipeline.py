#!/usr/bin/env python3
"""
investigation-pipeline.py — 调查管道：从队列分派到专家 Hunter
灵感来源: Caido × Mastermind AI Investigation Pipeline

功能:
  1. 读取 investigation-queue.jsonl 中的待处理条目
  2. 按 host 分组（同域最多 5 条一批）
  3. 根据 hunter 类型匹配对应的验证/利用脚本
  4. 执行后回写结果到 findings 和报告

用法:
  python3 investigation-pipeline.py                  # 处理所有 pending
  python3 investigation-pipeline.py --max 10         # 最多处理 10 条
  python3 investigation-pipeline.py --hunter xss     # 只处理 xss 类型
  python3 investigation-pipeline.py --dry-run        # 只显示计划不执行
"""
import argparse
import datetime as dt
import json
import os
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

WS = Path(os.environ.get("OPENCLAW_WORKSPACE", "/root/.openclaw/workspace"))
QUEUE_FILE = WS / "memory" / "runtime" / "investigation-queue.jsonl"
RESULTS_DIR = WS / "memory" / "runtime" / "investigation-results"
LOG_FILE = WS / "memory" / "runtime" / "investigation-pipeline.log"
MAX_BATCH = 5

HUNTER_SCRIPTS = {
    "xss-hunter": "scripts/test-xss-trigger.sh",
    "cors-hunter": "scripts/verify-web-common.sh",
    "ssti-hunter": "scripts/verify-web-common.sh",
    "redirect-hunter": "scripts/verify-web-common.sh",
    "auth-hunter": "scripts/verify-auth-surface.sh",
    "ssrf-hunter": "scripts/test-ssrf-bypass.sh",
    "graphql-hunter": "scripts/verify-web-common.sh",
    "sqli-hunter": "scripts/verify-web-common.sh",
    "secrets-hunter": "scripts/verify-infoleak.sh",
    "rce-hunter": "scripts/final-rce-verify.sh",
    "idor-hunter": "scripts/verify-idor.sh",
    "upload-hunter": "scripts/verify-web-common.sh",
    "prototype-hunter": "scripts/verify-web-common.sh",
    "websocket-hunter": "scripts/ws-traffic-monitor.sh",
    "sec-analyze": "scripts/js-deep-recon.sh",
}


def log(msg):
    ts = dt.datetime.now(dt.timezone.utc).strftime("%H:%M:%S")
    line = "[%s] %s" % (ts, msg)
    print(line)
    LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
    with LOG_FILE.open("a", encoding="utf-8") as fh:
        fh.write(line + "\n")


def load_pending_items(filter_hunter=None):
    items = []
    if not QUEUE_FILE.exists():
        return items
    for line in QUEUE_FILE.read_text(encoding="utf-8", errors="ignore").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            item = json.loads(line)
            if item.get("status") != "pending":
                continue
            if filter_hunter and item.get("hunter") != filter_hunter:
                continue
            items.append(item)
        except json.JSONDecodeError:
            pass
    return items


def main():
    parser = argparse.ArgumentParser(description="调查管道")
    parser.add_argument("--max", type=int, default=0, help="最多处理 N 条（0=全部）")
    parser.add_argument("--hunter", type=str, default="", help="只处理特定 hunter 类型")
    parser.add_argument("--dry-run", action="store_true", help="只显示计划不执行")
    args = parser.parse_args()

    filter_hunter = args.hunter if args.hunter else None
    max_items = args.max
    dry_run = args.dry_run

    RESULTS_DIR.mkdir(parents=True, exist_ok=True)

    items = load_pending_items(filter_hunter)
    if not items:
        log("无待处理调查任务")
        return 0

    log("待处理: %d 条" % len(items))

    by_host = defaultdict(list)
    for item in items:
        by_host[item.get("host", "unknown")].append(item)

    results = []
    processed = 0
    ts = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%d_%H%M%S")
    result_file = RESULTS_DIR / ("batch-%s.json" % ts)

    for host, host_items in by_host.items():
        batch = host_items[:MAX_BATCH]
        for item in batch:
            if max_items and processed >= max_items:
                break

            hunter = item.get("hunter", "sec-analyze")
            script_rel = HUNTER_SCRIPTS.get(hunter, "scripts/verify-web-common.sh")
            script_path = WS / script_rel

            target_url = "https://%s%s" % (item.get("host", ""), item.get("path", "/"))
            result = {
                "host": item.get("host"),
                "path": item.get("path"),
                "hunter": hunter,
                "rule": item.get("rule", ""),
                "target_url": target_url,
                "script": script_rel,
            }

            if dry_run:
                result["status"] = "dry-run"
                result["action"] = "Would run: %s" % script_rel
                print("  [DRY-RUN] %s -> %s via %s" % (hunter, target_url, script_rel))
            else:
                if script_path.exists():
                    try:
                        proc = subprocess.run(
                            ["bash", str(script_path), target_url],
                            capture_output=True,
                            text=True,
                            timeout=120,
                            cwd=str(WS),
                        )
                        result["exit_code"] = proc.returncode
                        result["stdout_tail"] = (proc.stdout or "")[-500:]
                        result["stderr_tail"] = (proc.stderr or "")[-200:]
                        result["status"] = "completed" if proc.returncode == 0 else "failed"
                        print("  [%s] %s -> %s (exit=%d)" % (result["status"].upper(), hunter, target_url, proc.returncode))
                    except subprocess.TimeoutExpired:
                        result["status"] = "timeout"
                        print("  [TIMEOUT] %s -> %s" % (hunter, target_url))
                    except Exception as e:
                        result["status"] = "error"
                        result["error"] = str(e)
                        print("  [ERROR] %s -> %s: %s" % (hunter, target_url, e))
                else:
                    result["status"] = "script-missing"
                    print("  [MISSING] %s" % script_rel)

            results.append(result)
            processed += 1

        if max_items and processed >= max_items:
            break

    output = {
        "timestamp": dt.datetime.now(dt.timezone.utc).isoformat(),
        "total_processed": processed,
        "results": results,
    }
    result_file.write_text(json.dumps(output, indent=2, ensure_ascii=False), encoding="utf-8")
    print("\n处理完成: %d 条, 结果: %s" % (processed, result_file))

    log("调查管道执行完成")
    return 0


if __name__ == "__main__":
    sys.exit(main())

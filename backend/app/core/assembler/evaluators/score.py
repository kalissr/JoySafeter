#!/usr/bin/env python3
from pathlib import Path
import json
import math
import sys

summary_path = Path(sys.argv[1])
targets_path = Path(sys.argv[2])
expected_path = Path(sys.argv[3])
out_path = Path(sys.argv[4])

summary = json.loads(summary_path.read_text(encoding='utf-8')) if summary_path.exists() else {}
targets = json.loads(targets_path.read_text(encoding='utf-8')) if targets_path.exists() else {'targets': []}
expected = json.loads(expected_path.read_text(encoding='utf-8')) if expected_path.exists() else {}

total_targets = max(len(targets.get('targets', [])), 1)
alive_targets = int(summary.get('alive_targets', 0))
findings = int(summary.get('nuclei_findings', 0))
endpoint_hits = int(summary.get('endpoint_hits', 0))
req_est = int(summary.get('request_estimate', 0))
duration = int(summary.get('duration_seconds', 0))
severity_counts = summary.get('severity_counts', {})

sev_weight = (
    severity_counts.get('critical', 0) * 1.0
    + severity_counts.get('high', 0) * 0.7
    + severity_counts.get('medium', 0) * 0.4
    + severity_counts.get('low', 0) * 0.1
)
sev_norm = min(1.0, sev_weight / 5.0)
finding_quality = round(min(1.0, (math.log1p(findings) / math.log1p(6)) * 0.6 + sev_norm * 0.4), 4)
coverage_gain = round(min(1.0, (alive_targets / total_targets) * 0.7 + min(1.0, endpoint_hits / 20.0) * 0.3), 4)
precision_score = round(
    max(
        0.0,
        min(
            1.0,
            0.5
            + (0.25 if alive_targets >= expected.get('min_alive_targets', 1) else 0.0)
            + (0.15 if summary.get('error_count', 0) == 0 else -0.15)
            + (0.10 if req_est <= expected.get('max_requests_per_run', 240) else -0.25),
        ),
    ),
    4,
)
efficiency_score = round(
    max(
        0.0,
        min(
            1.0,
            1.0
            - max(duration - expected.get('default_budget_seconds', 180), 0)
            / max(expected.get('default_budget_seconds', 180), 1)
            * 0.5
            - max(req_est - expected.get('max_requests_per_run', 240), 0)
            / max(expected.get('max_requests_per_run', 240), 1)
            * 0.5,
        ),
    ),
    4,
)
total_score = round(
    finding_quality * 0.35
    + precision_score * 0.25
    + coverage_gain * 0.25
    + efficiency_score * 0.15,
    4,
)
payload = {
    'finding_quality': finding_quality,
    'precision_score': precision_score,
    'coverage_gain': coverage_gain,
    'efficiency_score': efficiency_score,
    'total_score': total_score,
    'precision_floor_passed': precision_score >= float(expected.get('precision_floor', 0.6)),
    'request_budget_passed': req_est <= int(expected.get('max_requests_per_run', 240)),
    'duration_budget_passed': duration <= int(expected.get('default_budget_seconds', 180)),
}
out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))

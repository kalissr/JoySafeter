#!/usr/bin/env python3
from pathlib import Path
import json
import sys

archive_dir = Path(sys.argv[1])
expected_path = Path(sys.argv[2])
score_path = Path(sys.argv[3])
out_path = Path(sys.argv[4])

expected = json.loads(expected_path.read_text(encoding='utf-8')) if expected_path.exists() else {}
score = json.loads(score_path.read_text(encoding='utf-8')) if score_path.exists() else {}
required = expected.get('required_artifacts', [])
missing = [name for name in required if not (archive_dir / 'results' / name).exists()]
payload = {
    'missing_artifacts': missing,
    'artifacts_passed': not missing,
    'precision_floor_passed': bool(score.get('precision_floor_passed', False)),
    'request_budget_passed': bool(score.get('request_budget_passed', False)),
    'duration_budget_passed': bool(score.get('duration_budget_passed', False)),
    'passed': (not missing)
    and bool(score.get('precision_floor_passed', False))
    and bool(score.get('request_budget_passed', False))
    and bool(score.get('duration_budget_passed', False)),
}
out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))

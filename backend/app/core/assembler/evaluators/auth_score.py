#!/usr/bin/env python3
from pathlib import Path
import json
import sys

regression_summary_path = Path(sys.argv[1])
review_summary_path = Path(sys.argv[2])
expected_path = Path(sys.argv[3])
out_path = Path(sys.argv[4])

regression = json.loads(regression_summary_path.read_text(encoding='utf-8')) if regression_summary_path.exists() else {}
review = json.loads(review_summary_path.read_text(encoding='utf-8')) if review_summary_path.exists() else {}
expected = json.loads(expected_path.read_text(encoding='utf-8')) if expected_path.exists() else {}

total_checks = max(int(regression.get('total_checks', 0)), 1)
strict = int(regression.get('strict_reject', 0))
public_ok_reg = int(regression.get('public_ok', 0))
regression_pass_rate = round((strict + public_ok_reg) / total_checks, 4)

review_leaks = int(review.get('review_leaks', 0))
config_public_excessive = int(review.get('config_public_excessive', 0))
config_public_moderate = int(review.get('config_public_moderate', 0))
config_exposure_score_total = int(review.get('config_exposure_score_total', 0))
public_ok_count = int(review.get('public_ok', 0))
protected_total = max(int(review.get('protected_total', 0)), 1)
sensitive_total = max(int(review.get('sensitive_total', 0)), 1)
protected_strict = int(review.get('protected_strict_reject', 0))
protected_soft_404 = int(review.get('protected_soft_404', 0))
protected_allow = int(review.get('protected_unexpected_allow', 0))
sensitive_strict = int(review.get('sensitive_strict_reject', 0))
sensitive_soft_404 = int(review.get('sensitive_soft_404', 0))
sensitive_allow = int(review.get('sensitive_unexpected_allow', 0))

strict_protected_ratio = round(protected_strict / protected_total, 4)
strict_sensitive_ratio = round(sensitive_strict / sensitive_total, 4)
soft_404_ratio = round((protected_soft_404 + sensitive_soft_404) / max(protected_total + sensitive_total, 1), 4)
public_addr = len(review.get('config_exposure_breakdown', {}).get('server_address_public', []))
internal_addr = len(review.get('config_exposure_breakdown', {}).get('server_address_internal', []))
local_addr = len(review.get('config_exposure_breakdown', {}).get('server_address_local', []))
config_penalty = min(1.0, config_public_excessive * 0.40 + config_public_moderate * 0.15 + config_exposure_score_total * 0.025 + public_addr * 0.03 + internal_addr * 0.12 + local_addr * 0.0)

finding_quality = round(max(0.0, min(1.0,
    strict_protected_ratio * 0.40 +
    strict_sensitive_ratio * 0.30 +
    (1.0 if public_ok_count >= 1 else 0.0) * 0.10 +
    (1.0 - config_penalty) * 0.20 -
    (protected_allow + sensitive_allow) * 0.15
)), 4)

precision_score = round(max(0.0, min(1.0,
    regression_pass_rate * 0.45 +
    strict_protected_ratio * 0.20 +
    strict_sensitive_ratio * 0.15 +
    (1.0 - soft_404_ratio) * 0.10 +
    (1.0 - config_penalty) * 0.10 -
    review_leaks * 0.12
)), 4)

coverage_gain = round(max(0.0, min(1.0,
    (public_ok_count / max(int(expected.get('min_public_ok', 1)), 1)) * 0.15 +
    strict_protected_ratio * 0.35 +
    strict_sensitive_ratio * 0.25 +
    (1.0 - min(1.0, (protected_allow + sensitive_allow) / 2.0)) * 0.15 +
    (1.0 - soft_404_ratio) * 0.10
)), 4)

efficiency_score = 1.0

total_score = round(
    finding_quality * 0.30 +
    precision_score * 0.35 +
    coverage_gain * 0.25 +
    efficiency_score * 0.10,
    4,
)

payload = {
    'finding_quality': finding_quality,
    'precision_score': precision_score,
    'coverage_gain': coverage_gain,
    'efficiency_score': efficiency_score,
    'total_score': total_score,
    'regression_pass_rate': regression_pass_rate,
    'review_leaks': review_leaks,
    'config_public_excessive': config_public_excessive,
    'config_public_moderate': config_public_moderate,
    'config_exposure_score_total': config_exposure_score_total,
    'server_address_public_count': public_addr,
    'server_address_internal_count': internal_addr,
    'server_address_local_count': local_addr,
    'strict_protected_reject_ratio': strict_protected_ratio,
    'strict_sensitive_reject_ratio': strict_sensitive_ratio,
    'soft_404_ratio': soft_404_ratio,
    'regression_passed': regression_pass_rate >= float(expected.get('min_regression_pass_rate', 0.9)),
    'review_leak_ok': review_leaks <= int(expected.get('max_review_leaks', 1)),
    'public_ok': public_ok_count >= int(expected.get('min_public_ok', 1)),
    'strict_protected_ok': strict_protected_ratio >= float(expected.get('min_strict_protected_reject_ratio', 0.5)),
    'strict_sensitive_ok': strict_sensitive_ratio >= float(expected.get('min_strict_sensitive_reject_ratio', 0.25)),
    'soft_404_ok': soft_404_ratio <= float(expected.get('max_soft_404_ratio', 0.7)),
    'precision_floor_passed': precision_score >= float(expected.get('precision_floor', 0.7)),
}
out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))

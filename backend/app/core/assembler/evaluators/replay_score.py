#!/usr/bin/env python3
from pathlib import Path
import json
import sys

cases_path = Path(sys.argv[1])
manifest_path = Path(sys.argv[2])
expected_path = Path(sys.argv[3])
out_path = Path(sys.argv[4])

cases = json.loads(cases_path.read_text(encoding='utf-8')) if cases_path.exists() else {'cases': []}
manifest = json.loads(manifest_path.read_text(encoding='utf-8')) if manifest_path.exists() else {'capabilities': []}
expected = json.loads(expected_path.read_text(encoding='utf-8')) if expected_path.exists() else {}

capabilities = set(manifest.get('capabilities', []))
case_results = []
weighted_total = 0.0
weighted_hit = 0.0
keyword_total = 0
keyword_hit = 0

for case in cases.get('cases', []):
    req = case.get('required_capabilities', [])
    weight = float(case.get('weight', 1.0))
    req_hit = sum(1 for item in req if item in capabilities)
    req_cov = round(req_hit / max(len(req), 1), 4)

    source_file = Path(case.get('source_file', ''))
    source_text = source_file.read_text(encoding='utf-8', errors='ignore') if source_file.exists() else ''
    kws = case.get('expected_keywords', [])
    kws_found = [kw for kw in kws if kw.lower() in source_text.lower()]
    kw_cov = round(len(kws_found) / max(len(kws), 1), 4) if kws else 1.0

    case_score = round(req_cov * 0.8 + kw_cov * 0.2, 4)
    case_results.append({
        'id': case.get('id', ''),
        'title': case.get('title', ''),
        'kind': case.get('kind', ''),
        'required_capabilities': req,
        'matched_capabilities': [item for item in req if item in capabilities],
        'required_coverage': req_cov,
        'keyword_coverage': kw_cov,
        'case_score': case_score,
        'passed': req_cov >= 0.5,
        'weight': weight,
    })
    weighted_total += weight
    weighted_hit += case_score * weight
    keyword_total += len(kws)
    keyword_hit += len(kws_found)

weighted_coverage = round(weighted_hit / max(weighted_total, 1.0), 4)
case_passes = sum(1 for item in case_results if item.get('passed'))
precision_score = round(min(1.0, 0.6 + 0.1 * case_passes), 4)
keyword_hit_rate = round(keyword_hit / max(keyword_total, 1), 4) if keyword_total else 1.0
total_score = round(weighted_coverage * 0.70 + precision_score * 0.20 + keyword_hit_rate * 0.10, 4)

payload = {
    'weighted_coverage': weighted_coverage,
    'case_passes': case_passes,
    'total_cases': len(case_results),
    'precision_score': precision_score,
    'keyword_hit_rate': keyword_hit_rate,
    'total_score': total_score,
    'promotion_ready': weighted_coverage >= float(expected.get('promotion_weighted_coverage', 0.7)),
    'coverage_passed': weighted_coverage >= float(expected.get('min_weighted_coverage', 0.45)),
    'min_case_passes_ok': case_passes >= int(expected.get('min_case_passes', 2)),
    'precision_floor_passed': precision_score >= float(expected.get('precision_floor', 0.6)),
    'required_artifacts': expected.get('required_artifacts', []),
    'cases': case_results,
}
out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(json.dumps(payload, ensure_ascii=False, indent=2))

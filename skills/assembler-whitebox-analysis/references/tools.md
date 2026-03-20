# Whitebox Analysis Tools

## Indexing
- code_index_build(source_dir): Build source code index.
- code_path_extract(index_file): Extract source/sink/guard path candidates.

## Analysis
- attack_path_planner(paths_file): Generate exploit hypotheses from static paths.
- static_correlation(dynamic_candidates, whitebox_paths): Correlate dynamic+static.
- candidate_correlator(recon_dir, whitebox_dir): Merge dynamic+whitebox candidates.

## Evidence
- whitebox_evidence_cards(paths_file): Generate source→sink evidence cards.
- validate_whitebox_card(card_file): Validate card completeness.
- queue_whitebox_followups(cards_dir): Derive follow-up exploit tasks.
- generate_source_transfer_sink_coverage(attack_paths_dir): Coverage scoring (reachability/guard_quality/exploit_clarity).

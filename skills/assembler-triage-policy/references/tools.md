# Triage & Policy Tools
- triage_gate(finding_json): Enforce attacker/server/impact triple.
- policy_checker(finding_json, whitebox_signals=""): Classify finding. Absorbs white-box signals.
- exploit_runner(candidate_json, policy_verdict): Execute controlled exploitation for approved candidates.

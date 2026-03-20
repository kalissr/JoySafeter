# Report Engine Tools
- report_gate(policy_check_json, exploit_results_json): Only findings with exploit evidence pass.
- render_pentest_report(recon_dir, routing_json): Structured Markdown report.
- report_stack(audit_dir): Auto-compile audit results with family grouping and remediation priorities.
- exploit_results_merge(exploit_receipts, recon_report): Merge receipts into report.
- prioritize_findings(findings_json): Score and rank by severity+evidence quality.

# Visual Verify Tools

## Browser Verification
- visual_verify(url, check="general", auth_template="", output_dir=""): Launch Chromium, render, verify, screenshot. Returns JSON: confirmed/false_positive/pending.
- finding_verifier(scan_output_file, auth_template=""): Batch verify scan results through browser. Filters false positives.

## Auth Management
- auth_template_select(site, action="list"): Manage auth templates. Actions: list, create, clone, edit.

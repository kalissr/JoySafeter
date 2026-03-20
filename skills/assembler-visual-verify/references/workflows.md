# Visual Verify Workflows

## Single URL Verification
1. Load auth template if specified
2. Launch headless Chromium
3. Set cookies/localStorage from auth context
4. Navigate to target URL
5. Execute check-specific verification
6. Capture screenshot evidence
7. Return JSON result

## Batch Scan Verification
1. Parse nuclei/afrog output
2. Extract unique URLs and finding types
3. For each: visual_verify with appropriate check
4. Aggregate: confirmed list + filtered false positives
5. Output verified-findings.json

## XSS Verification
1. Set up page.on('dialog') listener
2. Navigate to URL with payload
3. Wait for dialog event (5s timeout)
4. Dialog triggered → confirmed; DOM has unescaped payload → pending; else → false_positive

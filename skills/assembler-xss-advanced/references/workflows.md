# XSS Verification Workflows
1. basic_verify: verify-xss.js → monitor dialog events
2. advanced_test: browser-xss-advanced-test.js → HTML/JS file XSS
3. svg_test: browser-xss-test.js → SVG image reference XSS
4. cos_exploit: test-xss-trigger.sh → signed URL exploitation
5. upload_bypass: test-xss-bypass.sh → type check bypass
6. chain_test: test-xss-chain.sh → SVG attack chain
7. waf_bypass: xss-advanced-bypass.sh → encoding evasion
8. playwright_verify: playwright-xss-test.js → cross-engine confirm

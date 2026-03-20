# Auth Testing Workflows
1. surface_discovery: verify-auth-surface.sh → auth-surface-report.md
2. template_setup: auth-template-select.sh → cookie/token extraction
3. regression_testing: auth-regression.sh → classify strict_reject/soft_reject/unexpected_allow/public_ok
4. privilege_testing: verify-privilege-escalation.sh → IDOR + role boundary
5. data_leak_testing: verify-data-leak.sh → user data traversal

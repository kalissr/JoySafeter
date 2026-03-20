# Auth Testing Tools
- auth_regression(target_base_url, auth_token=""): API auth regression candidates. Tests protected/public/admin/token endpoints.
- verify_auth_surface(target): Auth surface verification (login/register/reset/MFA).
- auth_template_select(site, action="list"): Manage auth templates.
- verify_privilege_escalation(target, low_token, high_token): Horizontal+vertical privilege escalation.
- verify_data_leak(target, auth_token): User data enumeration and traversal.

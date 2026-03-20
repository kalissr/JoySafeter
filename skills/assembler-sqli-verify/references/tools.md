# SQLi Verify Tools
- verify_sql_injection(target_url, auth_cookie=""): Second-order SQLi via profile fields.
  Tests: avatar, introduction, nickname fields.
  Detection: time-based blind (response delay) + UNION-based (data structure).
  Auto-restores fields after testing.

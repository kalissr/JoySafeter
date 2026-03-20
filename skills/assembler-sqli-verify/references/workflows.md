# SQLi Verification Workflows
1. inject_avatar: Set avatar field to SQL payload
2. inject_profile: Set introduction/nickname to payloads
3. trigger_read: Access profile/search/user pages
4. detect_blind: Compare response times (>3s delay = positive)
5. detect_union: Check for unexpected data in responses
6. cleanup: Restore original field values

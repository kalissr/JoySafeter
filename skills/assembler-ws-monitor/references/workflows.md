# WS Monitor Workflows
1. connect: Establish WebSocket connection
2. capture: Intercept all messages
3. pattern_match: Check against security patterns (JWT/key/SQL/cmd)
4. alert: Flag HIGH+ matches
5. report: Write ws-security-report.json

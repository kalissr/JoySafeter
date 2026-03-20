# Event Bridge Workflows
1. poll_inbox: Scan findings-inbox/ for new JSON files
2. noise_filter: Match against 11 escalation rules (DOM Sink, CORS, SSTI, SSRF, RCE, etc.)
3. vault_write: Store confirmed findings in vault/
4. investigation_queue: Write HIGH+ findings to investigation-queue.jsonl
5. campaign_planning: Score endpoints → priority-plan.json

# Investigation Workflows
1. load_queue: Read investigation-queue.jsonl
2. route_hunters: Map finding type → hunter script
3. batch_by_host: Group findings by host (max 5)
4. execute_hunters: Run specialized verification
5. writeback_results: Update findings + report

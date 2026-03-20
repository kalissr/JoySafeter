# Logic Vuln Reasoning Workflows
## Multi-Round Loop
1. build_round1_prompt: Describe target + endpoints → LLM
2. LLM returns test plan (HTTP requests to execute)
3. Execute each request via http_request()
4. build_followup_prompt: Results → LLM for evaluation
5. LLM refines hypothesis or declares finding
6. Repeat until max_rounds or confirmed finding
7. Output structured report

# Whitebox Workflows
1. code_indexing: code-index-build.sh → code-index.json
2. path_extraction: code-path-extract.sh → code-paths.json
3. attack_planning: attack-path-planner.sh → attack-paths.json
4. correlation: candidate-correlator.sh → candidate-queue.json
5. evidence_generation: whitebox-evidence-cards.sh → evidence-cards/*.md
6. followup_queue: queue-whitebox-followups.sh → whitebox-followup-queue.json

# Autonomous Loop Workflows
## Main Cycle (every 2 hours via cron)
1. goal_planner: Score priorities → planned-goals.json
2. task_graph_builder: Build graph → task-graph.json
3. autonomous_loop: Take eligible task → execute → report
4. kernel_advisor: Propose changes → kernel-proposals.json

## Health (daily)
5. daily_check: Disk/memory/services → health report
6. control_plane_self_check: Verify scripts → health.json
7. closed_loop_maintenance: Self-repair cycle

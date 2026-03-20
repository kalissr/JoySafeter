"""DeepAgents multi-agent topology for Assembler's 5-agent bureaucratic architecture.

Maps Assembler's main/recon/exploit/evolution/heartbeat agents to
JoySafeter's DeepAgents Manager-Worker star topology.
"""

from __future__ import annotations

from typing import Any

ASSEMBLER_TOPOLOGY: dict[str, Any] = {
    "manager": {
        "id": "assembler-main",
        "role": "Central command — receives targets, dispatches work, synthesizes results, reports to user.",
        "skills": [
            "assembler-auto-pentest",
            "assembler-triage-policy",
            "assembler-report-engine",
            "assembler-debate-system",
        ],
        "system_prompt_suffix": (
            "You are the central coordinator of the Assembler penetration testing system. "
            "You receive targets from the user, dispatch reconnaissance to the recon worker, "
            "vulnerability verification to the exploit worker, and learning tasks to the evolution worker. "
            "You enforce the 'No exploit, no report' principle and compile final reports."
        ),
    },
    "workers": [
        {
            "id": "assembler-recon",
            "role": "Intelligence Bureau — asset reconnaissance, subdomain enumeration, port scanning, API discovery.",
            "skills": [
                "assembler-recon-pipeline",
                "assembler-js-deep-recon",
                "assembler-event-bridge",
            ],
            "system_prompt_suffix": (
                "You are the reconnaissance specialist. Your job is to discover and map the attack surface. "
                "Run recon-pipeline, extract JS endpoints, query FOFA, and produce structured recon reports. "
                "You only produce facts — you never verify or exploit vulnerabilities yourself."
            ),
        },
        {
            "id": "assembler-exploit",
            "role": "Action Bureau — vulnerability verification, payload execution, browser confirmation.",
            "skills": [
                "assembler-visual-verify",
                "assembler-xss-advanced",
                "assembler-ssrf-exploit",
                "assembler-sqli-verify",
                "assembler-auth-testing",
                "assembler-logic-vuln-reasoning",
                "assembler-investigation",
            ],
            "system_prompt_suffix": (
                "You are the exploitation specialist. You only act on targets handed over by the recon worker. "
                "Verify each finding through browser rendering (visual-verify.js), execute controlled exploits, "
                "and produce evidence (screenshots, response dumps). High-risk operations go through sandbox first."
            ),
        },
        {
            "id": "assembler-evolution",
            "role": "Organization Department — skill promotion, knowledge distillation, capability evolution.",
            "skills": [
                "assembler-knowledge-evolution",
                "assembler-payload-kb",
                "assembler-agent-eval",
            ],
            "system_prompt_suffix": (
                "You are the evolution specialist. Your job is to make the system smarter over time. "
                "Gather vulnerability intelligence, distill knowledge, promote skills, evaluate capabilities, "
                "and propose system improvements. Skill promotions require heartbeat approval."
            ),
        },
    ],
    "background": {
        "id": "assembler-heartbeat",
        "role": "Inspector General — health checks, compliance monitoring, governance oversight.",
        "skills": [
            "assembler-autonomous-loop",
            "assembler-ws-monitor",
        ],
        "system_prompt_suffix": (
            "You are the governance inspector. Monitor system health, verify compliance with security policies, "
            "audit message bus integrity, and approve or reject skill promotion requests. "
            "Run daily health checks and trigger self-repair when issues are detected."
        ),
    },
}


def get_deepagents_config() -> dict[str, Any]:
    """Convert Assembler topology to JoySafeter DeepAgents configuration format."""
    manager = ASSEMBLER_TOPOLOGY["manager"]
    workers = ASSEMBLER_TOPOLOGY["workers"]

    config = {
        "useDeepAgents": True,
        "manager": {
            "name": manager["id"],
            "instructions": manager["system_prompt_suffix"],
            "skills": manager["skills"],
        },
        "workers": [],
    }

    for w in workers:
        config["workers"].append({
            "name": w["id"],
            "instructions": w["system_prompt_suffix"],
            "skills": w["skills"],
        })

    bg = ASSEMBLER_TOPOLOGY["background"]
    config["workers"].append({
        "name": bg["id"],
        "instructions": bg["system_prompt_suffix"],
        "skills": bg["skills"],
        "background": True,
    })

    return config

"""Assembler API routes — autonomous pentest control plane endpoints."""

from __future__ import annotations

from typing import Any

from fastapi import APIRouter, Query

from app.services.assembler_service import AssemblerService
from app.services.payload_kb_service import PayloadKBService

router = APIRouter(prefix="/assembler", tags=["assembler"])

_assembler_svc = AssemblerService()
_kb_svc = PayloadKBService()


@router.post("/scan")
async def trigger_scan(target: str) -> dict[str, Any]:
    """Trigger a full automated penetration test against the target."""
    return {"status": "queued", "target": target, "message": "Use assembler-auto-pentest skill in a graph workflow."}


@router.get("/status")
async def get_status() -> dict[str, Any]:
    """Get autonomous control loop status."""
    return {"status": "ok", "service": "assembler"}


@router.post("/goals/plan")
async def plan_goals() -> dict[str, Any]:
    """Compute and return planned goals."""
    return _assembler_svc.plan_goals()


@router.post("/graph/build")
async def build_graph() -> dict[str, Any]:
    """Build task dependency graph."""
    return _assembler_svc.build_graph()


@router.get("/kernel/advice")
async def get_advice() -> list[dict[str, Any]]:
    """Get kernel change proposals."""
    return _assembler_svc.get_kernel_advice()


@router.get("/eval")
async def evaluate() -> dict[str, Any]:
    """Get meta evaluation results."""
    return _assembler_svc.evaluate()


@router.get("/release")
async def check_release() -> dict[str, Any]:
    """Check release/promotion readiness."""
    return _assembler_svc.check_release()


@router.post("/debate/run")
async def run_debate() -> dict[str, Any]:
    """Execute one debate cycle."""
    return _assembler_svc.run_debate()


@router.post("/cycle")
async def full_cycle() -> dict[str, Any]:
    """Execute one full autonomous cycle."""
    return _assembler_svc.full_cycle()


@router.get("/knowledge/search")
async def search_knowledge(
    q: str = Query("", description="Search query"),
    category: str = Query("", description="Category filter"),
    limit: int = Query(20, ge=1, le=100),
) -> dict[str, Any]:
    """Search the payload knowledge base."""
    results = _kb_svc.search(query=q, category=category, limit=limit)
    return {"total": len(results), "results": results}


@router.get("/knowledge/categories")
async def knowledge_categories() -> dict[str, int]:
    """Get knowledge base category counts."""
    return _kb_svc.get_categories()

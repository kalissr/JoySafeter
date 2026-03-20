"""Payload Knowledge Base Service — search and manage 259-entry security catalog."""

from __future__ import annotations

import json
import logging
from pathlib import Path
from typing import Any

logger = logging.getLogger(__name__)


class PayloadKBService:
    """Search and manage the Assembler payload knowledge base."""

    def __init__(self, catalog_path: str = "") -> None:
        self._entries: list[dict[str, Any]] = []
        if catalog_path and Path(catalog_path).exists():
            self._load(catalog_path)

    def _load(self, path: str) -> None:
        try:
            data = json.loads(Path(path).read_text(encoding="utf-8"))
            self._entries = data.get("entries", [])
            logger.info("[payload-kb] loaded %d entries", len(self._entries))
        except Exception as e:
            logger.error("[payload-kb] load error: %s", e)

    def search(self, query: str = "", category: str = "", tags: list[str] | None = None, limit: int = 20) -> list[dict[str, Any]]:
        results = []
        query_lower = query.lower()
        for entry in self._entries:
            if category and entry.get("category") != category:
                continue
            if tags and not any(t in entry.get("tags", []) for t in tags):
                continue
            if query_lower:
                text = " ".join([
                    entry.get("title", ""),
                    entry.get("summary", ""),
                    entry.get("category", ""),
                    " ".join(entry.get("tags", [])),
                ]).lower()
                if query_lower not in text:
                    continue
            results.append(entry)
            if len(results) >= limit:
                break
        return results

    def get_categories(self) -> dict[str, int]:
        cats: dict[str, int] = {}
        for entry in self._entries:
            cat = entry.get("category", "unknown")
            cats[cat] = cats.get(cat, 0) + 1
        return dict(sorted(cats.items(), key=lambda x: -x[1]))

    def get_entry(self, entry_id: str) -> dict[str, Any] | None:
        for entry in self._entries:
            if entry.get("id") == entry_id:
                return entry
        return None

    @property
    def total_entries(self) -> int:
        return len(self._entries)

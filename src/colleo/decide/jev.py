"""Opt-in TypeSafe System One adapter. No network access until decide().

Talks to TypeSafe directly (`jev[:<model>]`, POST /systemone) or to the same
model through OpenRouter's Decisions API (`jev:openrouter:typesafe/jev-1.14`,
POST /decisions), so one OpenRouter key covers planner and decider.
"""

import base64
import json
import os
from time import perf_counter
from uuid import uuid4

import httpx

from .structured import answers, levels, number, validate


def systemone_questions(questions):
    items = {}
    for q in questions:
        item = {"instructions": q.instructions, "type": q.kind}
        if q.kind == "predicate":
            item["type"] = "noul"
        elif q.kind == "choice":
            item["criteria"] = {option: option for option in q.options}
        else:
            item["criteria"] = levels(q)
        items[q.name] = item
    return items


def systemone_answers(questions, reply, backend, start):
    """Answers from a System One reply; ValueError when it is malformed."""
    table = reply.get("answers") if isinstance(reply, dict) else None
    if not isinstance(table, dict):
        raise ValueError("System One reply has no answers object")
    rows = []
    for name, row in table.items():
        if not isinstance(row, dict):
            raise ValueError("Invalid decision answer")
        if row.get("type") == "noul":
            if "noul" not in row:
                raise ValueError("Missing noul in decision answer")
            row = {"type": "predicate", "probability": row["noul"]}
        rows.append(dict(row, name=name))
    return answers(questions, rows, backend, start)


class JevDecider:
    def __init__(self, model="jev-latest", *, api_key=None, base_url="https://api.typesafe.ai/v1", openrouter=False):
        self.model = model
        self.api_key = api_key
        self.base_url = base_url.rstrip("/")
        # OpenRouter serves Jev as "typesafe/jev-x.y" on POST /decisions.
        self.openrouter = openrouter
        self.name = f"openrouter:{model}" if openrouter else f"typesafe:{model}"

    async def locate(self, what, frame):
        """Where `what` is in the picture: {left, top, right, bottom, confidence}
        in fractions of the frame, or None. Only through OpenRouter."""
        if not self.openrouter:
            return None
        image = "data:image/jpeg;base64," + base64.b64encode(frame.jpeg).decode("ascii")
        d = await self._send(
            {
                "model": self.model,
                "state": ["One app's window.", {"type": "image_url", "image_url": {"url": image}}],
                "questions": {"target": {"type": "box", "instructions": f"Locate what to press for: {what!r}."}},
            }
        )
        a = (d.get("answers") or {}).get("target") if isinstance(d, dict) else None
        box = a.get("box") if isinstance(a, dict) else None
        try:
            out = {k: number(box[k]) for k in ("left", "top", "right", "bottom")}
            out["confidence"] = number(a.get("confidence") or 0)
        except (TypeError, KeyError, ValueError):
            return None
        return out if out["left"] < out["right"] and out["top"] < out["bottom"] else None

    async def _send(self, body):
        """One question to OpenRouter's Decisions API, never kept by the host."""
        key = self.api_key or os.environ["OPENROUTER_API_KEY"]
        body = {**body, "provider": {"zdr": True, "data_collection": "deny"}}
        async with httpx.AsyncClient(timeout=30) as client:
            r = await client.post(f"{self.base_url}/decisions", json=body, headers={"Authorization": f"Bearer {key}"})
            r.raise_for_status()
            return r.json()

    async def decide(self, questions, *, text="", images=(), state=None):
        if not questions:
            return []
        validate(questions)
        key = self.api_key or os.environ["OPENROUTER_API_KEY" if self.openrouter else "TYPESAFE_API_KEY"]
        start = perf_counter()
        evidence = {"text": text, "context": state or {}}
        body = {"model": self.model, "state": evidence, "questions": systemone_questions(questions)}
        if self.openrouter:
            # OpenRouter takes inline image parts in a `state` array.
            body["state"] = [json.dumps(evidence)] + [
                {
                    "type": "image_url",
                    "image_url": {"url": "data:image/jpeg;base64," + base64.b64encode(f.jpeg).decode("ascii")},
                }
                for f in images
            ]
        elif images:
            assets = {
                str(uuid4()): {
                    "type": "image",
                    "format": "jpg",
                    "data_base64": base64.b64encode(f.jpeg).decode("ascii"),
                }
                for f in images
            }
            evidence["frames"] = list(assets)
            body["assets"] = assets
        if self.openrouter:
            return systemone_answers(questions, await self._send(body), self.name, start)
        headers = {"Authorization": f"Bearer {key}"}
        if images:
            headers["TypeSafe-Danger-Zone-Images"] = "true"
        async with httpx.AsyncClient(timeout=30) as client:
            response = await client.post(
                f"{self.base_url}/systemone",
                json=body,
                headers=headers,
            )
            response.raise_for_status()
            return systemone_answers(questions, response.json(), self.name, start)


TAP_MODEL = "typesafe/jev-1.16"  # on OpenRouter's list of hosts that keep nothing (checked 2026-12-23)


def create(model, config):
    if model == "colleo":
        # The one that comes with a Colleo plan: same questions, this Mac's sign-in as the key.
        return JevDecider(
            TAP_MODEL, api_key=config.api_key("colleo"), base_url=config.base_url("colleo"), openrouter=True
        )
    if model and model.startswith("openrouter:"):
        # jev:openrouter:typesafe/jev-1.14 -> OpenRouter Decisions API
        return JevDecider(
            model.split(":", 1)[1],
            api_key=config.api_key("openrouter"),
            base_url=config.base_url("openrouter") or "https://openrouter.ai/api/v1",
            openrouter=True,
        )
    return JevDecider(
        model or "jev-latest",
        api_key=config.api_key("typesafe"),
        base_url=config.base_url("typesafe") or "https://api.typesafe.ai/v1",
    )

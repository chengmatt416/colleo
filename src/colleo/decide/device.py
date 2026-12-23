"""The decision model on the user's own computer, asked through the app. It
picks a control or says what the user's words mean, for free and without the
network. Unsure, or no answer in time: the online model is asked, if any.
"""

import time
import uuid

from .base import Answer

WAIT_S = 1.2
SURE = 0.6


class DeviceDecider:
    def __init__(self, session, online=None):
        self.s, self.online = session, online
        self.name = "on this computer"

    async def decide(self, questions, *, text="", images=(), state=None):
        t0 = time.perf_counter()
        q = questions[0] if len(questions) == 1 else None
        answer = await self._ask(q, text) if q and q.kind == "choice" and q.options and not images else None
        if self.online is None:
            if answer is None:
                raise TimeoutError("no answer from the model on this computer")
        elif answer is None or answer.confidence < SURE:
            return await self.online.decide(questions, text=text, images=images, state=state)
        answer.latency_ms = (time.perf_counter() - t0) * 1000
        return [answer]

    async def _ask(self, q, text):
        key = uuid.uuid4().hex
        got = await self.s.request(
            key,
            "decide.request",
            WAIT_S,
            decide_id=key,
            question=q.instructions[:2000],
            options=[o[:200] for o in q.options],
            text=text[:2000],
        )
        numbers = isinstance(got, list) and all(type(p) in (int, float) and 0 <= p <= 1 for p in got)
        if not numbers or len(got) != len(q.options):
            return None
        best = max(range(len(got)), key=got.__getitem__)
        return Answer(
            q.name,
            "choice",
            choice=q.options[best],
            probabilities=dict(zip(q.options, got, strict=True)),
            confidence=got[best],
            backend=self.name,
        )

    async def locate(self, instruction, frame):
        """Where something is in the picture: only the online model can say."""
        find = getattr(self.online, "locate", None)
        return await find(instruction, frame) if find else None

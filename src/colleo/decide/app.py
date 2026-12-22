"""The language model on the user's own Mac (Apple Intelligence), asked through
the app. It names what one step does; the safety gate asks the user about
everything that is not ordinary. Nothing leaves the Mac.
"""

import uuid

from .base import Answer

KINDS = ("ordinary", "sends", "deletes", "pays", "password")
WAIT_S = 2.4  # inside the gate's own time limit


class AppJudge:
    name = "on this Mac"
    text_only = True
    reads_names = True

    def __init__(self, session):
        self.s = session

    async def decide(self, questions, *, text="", images=(), state=None):
        if [q.name for q in questions] != ["risk"]:
            raise ValueError("the on-device model only judges risk")
        step, _, task = text.partition("\nTask: ")
        key = uuid.uuid4().hex
        kind = await self.s.request(
            key,
            "judge.request",
            WAIT_S,
            judge_id=key,
            step=step.removeprefix("Proposed action: ")[:1500],
            task=task.split("\nRecent:")[0][:500],
        )
        if kind not in KINDS:
            raise TimeoutError("no answer from the model on this Mac")  # the word rules decide
        return [
            Answer(
                "risk",
                "score",
                score=0.0 if kind == "ordinary" else float((questions[0].levels or 5) - 1),
                backend=self.name,
            )
        ]

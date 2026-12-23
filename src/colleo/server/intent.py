"""What the user means with something they say or type: judged by a model.

One question goes to the decision model when there is one (a fraction of a
second), else to the agent's own model as one short answer. Word lists
(commander.py) only step in when neither answers in time. One thing never waits
for a model: a bare "stop" while a task runs.
"""

from __future__ import annotations

import asyncio
import re

from ..config import split_spec
from ..decide import Question, get_decider
from ..providers import Message, get_provider

DECIDE_S = 1.5
MODEL_S = 5.0
KINDS = {
    "request": "a task to do now",
    "steer": "a correction, detail or preference for the running task",
    "queue": "a separate new task, to do after the running one",
    "question": "a question to the assistant that wants an answer",
    "approve": "they accept the plan that is waiting, so the work may start",
    "stop": "they want the running work to stop",
    "hang_up": "they want to end this voice call; the running work goes on",
    "unfinished": "the sentence breaks off and the rest is still to come",
    "ignore": "thanks, small talk, background talk, or words for someone else",
}
# The same every time, so a model that keeps a conversation open answers at once.
ALWAYS = "You judge what a person means. Answer with one word: the kind that fits, and nothing else."
_WORD = re.compile(r"[a-z_]+")


def possible(*, task: str, review: bool, call: bool, spoken: bool) -> list[str]:
    out = ["steer", "queue", "question", "stop"] if task else ["request"]
    out += ["approve"] if review else []
    out += ["hang_up"] if call else []
    # What was typed is always for Colleo, and complete.
    return [*out, "unfinished", "ignore"] if spoken else out


def ask(kinds: list[str], call: bool) -> str:
    where = "The person is in a voice call with the assistant. " if call else ""
    return (
        "A person talks to an assistant that works on their computer. "
        f"{where}Judge what their last words mean, in any language. " + " ".join(f"{k}: {KINDS[k]}." for k in kinds)
    )


async def judge(session, text: str, *, task: str = "", review: bool = False, call: bool = False, spoken: bool = True):
    """One of KINDS, or None when no model could say."""
    kinds = possible(task=task, review=review, call=call, spoken=spoken)
    about = f"Running task: {task[:300] or '(nothing is running)'}\n"
    about += "A plan for it waits for the person's OK.\n" if review else ""
    said = f'{about}The person said: "{text[:600]}"'
    cfg = session.cfg
    decider = session.tap_model()
    if decider is None:
        try:
            decider = get_decider(cfg.decider, cfg)
        except Exception:
            decider = None
    if decider is not None and getattr(decider, "name", "") not in ("local", "fake"):  # neither judges anything
        question = Question(name="intent", kind="choice", instructions=ask(kinds, call), options=kinds)
        try:
            async with asyncio.timeout(DECIDE_S):
                answers = await decider.decide([question], text=said)
            choice = next((a.choice for a in answers if a.name == "intent"), None)
            if choice in kinds:
                return choice
        except Exception:
            pass
    try:
        spec = session.text_spec()
        if not spec or split_spec(spec)[0] in ("fake", "demo"):
            return None
        reply = ""
        async with asyncio.timeout(MODEL_S):
            async for part in get_provider(spec, cfg).stream(
                [Message("system", ALWAYS), Message("user", f"{ask(kinds, call)}\n\n{said}")],
                max_tokens=200,
            ):
                reply += part
        return next((w for w in _WORD.findall(reply.lower()) if w in kinds), None)
    except Exception as exc:
        session.last_error = f"intent: {type(exc).__name__}"
        return None

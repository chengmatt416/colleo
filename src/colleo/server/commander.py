"""What to do with something the user says while a task is running.

The auto-commander sorts one utterance (or typed line) into:

  stop      stop the running task
  steer     a correction or detail for the running task
  queue     a new request: runs when the current task ends
  question  a question to answer now, while the task goes on
  ignore    not meant for Colleo (background talk, or its own voice)

Clear wording is decided here at once, offline. Anything else goes to the
session's fast decider with a short time limit. When that has no usable
answer, speech is ignored (nobody judged it as meant for Colleo) unless it
names Colleo or reads as an instruction; typed text is always the user's, so
it steers the running task.
"""

from __future__ import annotations

import asyncio
import re
from dataclasses import dataclass

from ..audio.utterance import clean_transcript, is_stop
from ..decide import Question
from ..decide.local import IMPERATIVE, IMPERATIVE_I18N, IMPERATIVE_I18N_PLAIN

ROUTES = ("stop", "steer", "queue", "question", "ignore")
DECIDE_TIMEOUT_S = 2.5
ECHO_WINDOW_S = 20.0
ECHO_OVERLAP = 0.8


def _starts(words: str, unspaced: str) -> re.Pattern:
    """Starts with one of these: whole words, or (Chinese, Japanese, Korean) any prefix."""
    return re.compile(rf"^(?:(?:{words})\b|(?:{unspaced}))", re.I)


_NAMED = re.compile(r"\bcol+[ei]+o\b", re.I)
_LATER = _starts(
    r"(?:and\s+)?(?:after (?:that|this|you(?:'re| are) done)|"
    r"(?:when|once) (?:that|this|it|you)(?:'s| is|'re| are)? (?:done|finished|ready)|"
    r"afterwards?|later|next task|new task|then also)|después|ensuite|après ça|danach",
    "之後|之后|完成後|完成后|做完|然後|然后|接著|接着|終わったら|その後|끝나면",
)
_CORRECTION = _starts(
    r"no|nope|not (?:that|this|the)|wait|actually|instead|rather|don'?t|do not|i mean(?:t)?|sorry|wrong|"
    r"make (?:it|that)|non|nein",
    "不是|不要|不對|不对|應該|应该|改成|換成|换成|違う|아니",
)
_QUESTION = _starts(
    r"what|what's|why|how|where|when|who|which|is (?:it|that|this)|are you|did you|have you|do you|does|can you tell|"
    r"qué|por qué|quoi|pourquoi|warum",
    "什麼|什么|為什麼|为什么|怎麼|怎么|哪|誰|谁|你在|何|なぜ|뭐|왜",
)

ROUTE = Question(
    name="route",
    kind="choice",
    instructions=(
        "A computer assistant is working on the task in the text, and a person just said something near it. "
        "Pick what the words are. steer: a correction, detail or preference for the task that is running. "
        "queue: a separate new request, to do after it. question: a question to the assistant that needs an "
        "answer and no action. stop: they want the assistant to stop. ignore: background talk, a call, or "
        "words for someone else."
    ),
    options=["steer", "queue", "question", "stop", "ignore"],
)


@dataclass(frozen=True)
class Route:
    kind: str
    why: str  # "words", "decider" or "fallback"
    urgent: bool = False  # a correction: drop what the running turn has not sent yet


def _words(text: str) -> list[str]:
    return re.findall(r"\w+", text.lower())


def is_echo(text: str, said: list[tuple[float, str]], now: float) -> bool:
    """The microphone picked up Colleo's own spoken reply."""
    heard = _words(text)
    if len(heard) < 3:
        return False
    for t, line in said:
        if now - t > ECHO_WINDOW_S:
            continue
        spoken = set(_words(line))
        if spoken and sum(w in spoken for w in heard) / len(heard) >= ECHO_OVERLAP:
            return True
    return False


def by_words(text: str) -> Route | None:
    """The route when the wording alone settles it."""
    text = clean_transcript(text)
    if not text:
        return Route("ignore", "words")
    if is_stop(text):
        return Route("stop", "words")
    bare = _NAMED.sub("", text).strip(" ,.!:;、，")
    if _LATER.match(bare):
        return Route("queue", "words")
    if _CORRECTION.match(bare):
        return Route("steer", "words", urgent=True)
    return None


_ORDINALS = [
    {"1", "one", "first", "一", "第一", "第一個", "第一个", "uno", "un", "eins"},
    {"2", "two", "second", "二", "兩", "两", "第二", "第二個", "第二个", "dos", "deux", "zwei"},
    {"3", "three", "third", "三", "第三", "第三個", "第三个", "tres", "trois", "drei"},
    {"4", "four", "fourth", "四", "第四", "第四個", "第四个", "cuatro", "quatre", "vier"},
]
_FILLER = {"option", "number", "the", "please", "choose", "pick", "go", "with", "選", "选"}


def spoken_choice(text: str, options: list[str]) -> int | None:
    """The option (1-4) a spoken answer names: its number, or its own words."""
    words = _words(text)
    core = [w for w in words if w not in _FILLER]
    if len(core) <= 2:
        numbers = {i for i in range(len(options)) for w in core if w in _ORDINALS[i]}
        if len(numbers) == 2 and core[-1] == "one":
            numbers.discard(0)  # "the second one"
        if len(numbers) == 1 and all(any(w in o for o in _ORDINALS) for w in core):
            return numbers.pop() + 1
    said = set(words)
    named = [i for i, o in enumerate(options) if _words(o) and set(_words(o)) <= said]
    return named[0] + 1 if len(named) == 1 else None


def instruction(text: str) -> bool:
    return bool(
        _NAMED.search(text)
        or IMPERATIVE.search(text)
        or IMPERATIVE_I18N.search(text)
        or IMPERATIVE_I18N_PLAIN.search(text)
    )


_SMALL_TALK = re.compile(
    r"^(?:(?:um+|uh+|hm+|mm+|oh|ah|ok(?:ay)?|yeah|yes|yep|right|well|so|cool|nice|great|good|thanks?(?: you)?|hello|hi|hey|"
    r"嗯+|喔+|哦+|好|好的|謝謝|谢谢|對|对|是)[\s,.!?，。！？]*)+$",
    re.I,
)


def small_talk(text: str) -> bool:
    """Words that ask for nothing ("okay, thanks")."""
    return not text.strip() or _SMALL_TALK.match(text.strip()) is not None


_HANG_UP = re.compile(
    r"^(?:(?:ok(?:ay)?|thanks?(?: you)?|please|and|now|col+[ei]+o)[\s,.!]*)*(?:hang up|end (?:the|this) call|(?:good)?bye(?: bye)?|"
    r"掛斷|挂断|掛電話|挂电话|結束通話|结束通话|再見|再见)(?:[\s,.!]*(?:now|please|col+[ei]+o))*[\s.!。！]*$",
    re.I,
)


def hangs_up(text: str) -> bool:
    return _HANG_UP.match(text.strip()) is not None


def fallback(text: str, spoken: bool) -> Route:
    bare = _NAMED.sub("", text).strip(" ,.!:;")
    named = bool(_NAMED.search(text))
    if _QUESTION.match(bare) and (named or not spoken or text.rstrip().endswith(("?", "？"))):
        return Route("question", "fallback")
    if spoken and not instruction(text):
        return Route("ignore", "fallback")
    return Route("steer", "fallback")


def judged(text: str, kind: str) -> Route:
    """The route for what a model said the words are (intent.py)."""
    bare = _NAMED.sub("", text).strip(" ,.!:;、，")
    return Route(kind, "model", urgent=kind == "steer" and _CORRECTION.match(bare) is not None)


async def route(text: str, task: str, decider=None, spoken: bool = True) -> Route:
    settled = by_words(text)
    if settled is not None:
        return settled
    if decider is not None and getattr(decider, "name", "") != "local":  # word overlap judges nothing here
        try:
            async with asyncio.timeout(DECIDE_TIMEOUT_S):
                answers = await decider.decide(
                    [ROUTE], text=f"Task that is running: {task[:300]}\nThe person said: {text[:600]}"
                )
            choice = next((a.choice for a in answers if a.name == ROUTE.name), None)
        except Exception:
            choice = None
        if choice in ROUTES and not (choice == "ignore" and not spoken):
            return Route(choice, "decider")
    return fallback(text, spoken)

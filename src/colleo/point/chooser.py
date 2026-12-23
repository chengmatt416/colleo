"""A tap found by a decision model: the planner writes `point "Click Save"`,
the model picks the control from the app's own list, or finds it in the
picture when the list has nothing. One small, cheap question for each tap.

It only says where. The line it returns goes through the safety gate like any
other, and an unsure answer is no answer: the planner then decides itself.
"""

import re
import time

from ..commands import element_describe
from ..decide.base import Question
from .dexter import PointResult

SURE_LIST = 0.5
SURE_PICTURE = 0.7  # measured: right boxes scored above it, the one wrong box 0.54
MAX_CHOICES = 60
NONE = "none of these"
_NOT_A_TAP = re.compile(r"\b(drag|scroll|draw|swipe|hold)\b", re.I)
_DOUBLE, _RIGHT = re.compile(r"\bdouble\b", re.I), re.compile(r"\bright[- ]?click\b|\bsecondary\b", re.I)


class ChooserPointer:
    def __init__(self, decider, table=lambda: None):
        self.decider = decider
        self.table = table  # the element table of the newest frame, or None
        self.name = f"choose:{decider.name}"

    async def point(self, instruction, *, frames, dispatch, should_stop=lambda: False, stop_after_press=False):
        t0 = time.perf_counter()
        result = PointResult("impossible")
        if _NOT_A_TAP.search(instruction):
            result.detail = "only clicks can be pointed at; write the drag or scroll line yourself"
            return result
        frame = frames.newest()
        if frame is None:
            result.detail = "no screenshot yet"
            return result
        try:
            line = await self._from_list(instruction, frame) or await self._from_picture(instruction, frame)
        except Exception as exc:
            result.status, result.detail = "error", f"the tap model did not answer ({type(exc).__name__})"
            return result
        ms = (time.perf_counter() - t0) * 1000
        result.step_ms.append(ms)
        if line is None:
            result.detail = "not sure which control is meant; look and write the click yourself"
            return result
        if should_stop():
            result.status = "stopped"
            return result
        result.steps, result.first_press_ms = 1, ms
        result.lines.append(line)
        if await dispatch(line):
            result.status = "pressed" if stop_after_press else "done"
        else:
            result.detail = f"{line} did not run"
        return result

    async def _from_list(self, instruction, frame):
        table = self.table()
        if table is None or not table.fits(frame.width, frame.height):
            return None
        found = [(n, el) for n, el in table.elements.items() if el.get("enabled") is not False][:MAX_CHOICES]
        options = {f"{i}. {element_describe(el)}"[:160]: (n, el) for i, (n, el) in enumerate(found, 1)}
        if not options:
            return None
        q = Question(
            "target",
            "choice",
            f"Elements of the app on screen, in reading order. Which one should be pressed for: {instruction!r}?",
            options=[*options, NONE],
        )
        a = (await self.decider.decide([q]))[0]
        sure = (a.probabilities or {}).get(a.choice, a.confidence or 0)
        if a.choice not in options or sure < SURE_LIST:
            return None
        n, el = options[a.choice]
        if not (_DOUBLE.search(instruction) or _RIGHT.search(instruction)):
            return f"press #{n}"
        return self._click(instruction, el["x"] + el["w"] // 2, el["y"] + el["h"] // 2)

    async def _from_picture(self, instruction, frame):
        locate = getattr(self.decider, "locate", None)
        box = await locate(instruction, frame) if locate else None
        if box is None or box["confidence"] < SURE_PICTURE:
            return None
        x = int((box["left"] + box["right"]) / 2 * frame.width)
        y = int((box["top"] + box["bottom"]) / 2 * frame.height)
        return self._click(instruction, min(x, frame.width - 1), min(y, frame.height - 1))

    @staticmethod
    def _click(instruction, x, y):
        if _DOUBLE.search(instruction):
            return f"double {x} {y}"
        return f"click {x} {y}" + (" right" if _RIGHT.search(instruction) else "")

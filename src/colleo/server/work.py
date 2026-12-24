"""Larger work: ask, propose a plan, let the user review it, run it step by
step, repair it when a step fails, and fit follow-up requests in.

Mixed into Session. The whole plan is one task and one job. Each step is its
own planner run with its own turn and time limit, so a long piece of work never
outgrows them and a failure is noticed at the step where it happened. The
client only shows the plan (`plan.updated`) and sends the user's word on it
(`plan.reply`); a client without the `plan` capability never gets one.

A started plan is not an approval: every step's lines go through the same
safety gate, and anything risky still asks.
"""

from __future__ import annotations

import asyncio
import re
import uuid
from pathlib import Path
from contextlib import suppress

from .. import workplan as wp
from ..brain.loop import RunResult
from ..decide import Question, get_decider
from ..providers import get_provider
from ..providers.base import Message
from ..redact import redact
from ..safety.acting import AgentActing
from ..team import copies, engines
from . import commander, intent
from .chores import REST_S, engine_of

ANSWER_S = 300  # a question before the plan; after it the model decides
STUCK_S = 600  # a question about a stuck step; after it the plan pauses
THINK_S = 120
TRIAGE_S = 2.5
STEP_S = 300.0  # with a time limit set by the user: at least this long per step
MAX_ASKED = 3  # times one step may ask the user something and go on
OTHER = "Something else…"

STATES_WAITING = ("asking", "drafting", "review")  # nothing acts yet

_GO = re.compile(
    r"^(?:yes|yep|yeah|ok(?:ay)?|sure|start|begin|go|go ahead|do it|let'?s go|looks good|sounds good|accept|approve[d]?|"
    r"好|好的|可以|開始|开始|沒問題|没问题|確認|确认|就這樣|就这样|はい|開始して|네|시작)(?: (?:it|the plan|please|now))?$",
    re.I,
)

COMPLEX = Question(
    name="needs_plan",
    kind="choice",
    instructions=(
        "A person asks an assistant that operates their computer for something. chore: a few actions in one place, "
        "clear as it stands. work: several stages, several apps or sources, many items, or a result whose shape "
        "has to be decided first."
    ),
    options=["chore", "work"],
)


class WorkStopped(Exception):
    """The user ended the plan (cancel, or Stop here)."""


class WorkControl:
    def init_work(self):
        self.work = None
        self.plan_next = False  # the Plan switch: plan the next request, whatever its size
        self.work_go = asyncio.Event()
        self.work_go.set()
        self.work_replies = None
        self.work_amending = set()
        self.work_lock = asyncio.Lock()

    @property
    def can_plan(self):
        return "plan" in self.capabilities and self.ws is not None and self.mode != "guide"

    async def publish_work(self):
        if self.work is not None and "plan" in self.capabilities:
            await self.emit("plan.updated", **self.work.payload())

    async def _state(self, state, label=None):
        self.work.state = state
        if label:
            await self.label(label)
        await self.publish_work()

    # ------------------------------------------------------------ model
    async def think(self, system, user, see=True):
        """One JSON answer from the first helper in the user's order that can
        give one."""
        specs = self.writers()
        for spec in specs:
            try:
                return await self._think(spec, system, user, see)
            except Exception as exc:
                if engines._is_limit(str(exc)):
                    self.resting[spec] = self.clock.now() + REST_S
                if spec == specs[-1]:
                    raise

    async def _think(self, spec, system, user, see):
        """The same from one helper, asked again once if unreadable."""
        if engine_of(spec) is not None:
            async with asyncio.timeout(THINK_S):
                try:
                    return wp.read_json(await self.chores.write(system, user, spec))
                except wp.PlanUnreadable:
                    again = f"{user}\n\nReply with the JSON object only."
                    return wp.read_json(await self.chores.write(system, again, spec))
        if see:
            await self.screen_ready()
        frame = self.ring.newest() if see else None
        images = [frame] if frame is not None and self.frame_hold(frame) is None else []
        messages = [Message("system", system), Message("user", user)]
        for last in (False, True):
            reply = ""
            async with asyncio.timeout(THINK_S):
                async for part in get_provider(spec, self.cfg).stream(messages, images=images, max_tokens=4000):
                    reply += part
            try:
                return wp.read_json(reply)
            except wp.PlanUnreadable:
                if last:
                    raise
                messages.append(Message("user", "That was not a JSON object. Reply with the JSON object only."))

    async def _complex(self, text):
        settled = wp.needs_plan(text)
        if settled is not None:
            return settled
        try:
            decider = get_decider(self.cfg.decider, self.cfg)
            if decider.name != "local":  # word overlap says nothing about size
                async with asyncio.timeout(TRIAGE_S):
                    answers = await decider.decide([COMPLEX], text=text[:1500])
                choice = next((a.choice for a in answers if a.name == COMPLEX.name), None)
                if choice in COMPLEX.options:
                    return choice == "work"
        except Exception:
            pass
        return wp.guess(text)

    # ------------------------------------------------------------ the job
    async def plan_work(self, b, t, force=False):
        """The job of a user's request: a plan when it is larger work, else
        the plain run it always was."""
        try:
            team = await self.for_team(t.title)
        except asyncio.CancelledError:
            await self._cancelled_job(t)
            raise
        if not force and not team:
            try:
                larger = await self._complex(t.title)
            except asyncio.CancelledError:
                await self._cancelled_job(t)
                raise
            if not larger:
                await self.plan(b, t)
                return
        w = self.work = wp.WorkPlan(t.title, t.id)
        self.work_replies = asyncio.Queue()
        self.work_go.set()
        plain = False
        try:
            await self.publish_tasks()
            await self._state("drafting", "Thinking")
            try:
                plain = not await self._propose(force or team, team)
            except (wp.PlanUnreadable, TimeoutError) as exc:
                if force or team:
                    raise ValueError("The model could not write a plan. Try again, or pick another model.") from exc
                plain = True
            if team:
                await self.hand_over(w)
                w.state = "done"
                self.tasks.note("The team works on it.", t.id)
            elif not plain:
                await self._run_work(t)
        except WorkStopped:
            w.state = "stopped"
            self.stopped.add(t.id)
            self.tasks.note("The plan was stopped.", t.id)
        except asyncio.CancelledError:
            w.state = "stopped"
            with suppress(Exception):
                await self.publish_work()
            self._drop_work()
            await self._cancelled_job(t)
            raise
        except AgentActing as exc:
            from .session import acting_code

            w.state = "stopped"
            self.stopped.add(t.id)
            self.tasks.note(str(exc), t.id)
            await self.emit("error", code=acting_code(exc), message=str(exc))
        except Exception as exc:
            w.state = "stopped"
            await self.task_crashed(t, exc)
        if plain:
            w.state = "stopped"  # takes an empty plan off the screen
            await self.publish_work()
            self._drop_work()
            await self.plan(b, t)
            return
        await self.publish_work()
        self._drop_work()
        self.tasks.done(t.id)
        self.current = None
        await self.end_run()
        await self.publish_tasks()
        await self.label("Listening")
        if self.queued:
            self._spawn(self.run_next(asyncio.current_task()))

    def _drop_work(self):
        for task in list(self.work_amending):
            task.cancel()
        self.work = self.work_replies = None

    # ------------------------------------------------------------ questions
    async def _choose(self, prompt, options, timeout):
        """The user's pick: (number, label), a free answer as (0, text), or None."""
        key = uuid.uuid4().hex
        await self.label("Waiting for you")
        self.asking = ("plan", key, options)
        try:
            return await self.request(
                key,
                "decision.request",
                timeout,
                decision_id=key,
                cmd_id=None,
                prompt=prompt,
                options=options,
                countdown_s=timeout,
            )
        finally:
            self.asking = None

    async def _ask_text(self, prompt, timeout=ANSWER_S):
        key = uuid.uuid4().hex
        await self.label("Waiting for you")
        self.asking = ("clarify", key, [])
        try:
            answer = await self.request(
                key, "clarify.request", timeout, clarify_id=key, cmd_id=None, prompt=prompt, countdown_s=timeout
            )
        finally:
            self.asking = None
        return answer.strip()[: wp.TEXT_CHARS] if isinstance(answer, str) and answer.strip() else None

    async def _ask(self, question, options):
        """One follow-up question: a choice, or the user's own words."""
        options = options[:3]
        if len(options) < 2:
            answer = await self._ask_text(question)
        else:
            picked = await self._choose(question, [*options, OTHER], ANSWER_S)
            if picked is None:
                answer = None
            elif picked[0] == len(options) + 1:
                answer = await self._ask_text(question)
            else:
                answer = options[picked[0] - 1] if picked[0] else picked[1]
        await self.label("Thinking")
        return answer

    # ------------------------------------------------------------ proposal
    async def _propose(self, force, team=False):
        """Ask, draft and review. False: the model says this needs no plan."""
        w = self.work
        await self.ring.wait_first(timeout=3.0)
        if team:
            await self._state("asking")
            place = await self.ask_project(w.request)
            if place is None:
                raise WorkStopped
            w.folder, w.project = place
            await copies.begin(w.folder)  # says why when it cannot be used
            await self._state("drafting", "Thinking")
        known = (
            f"\nIt is work on the code in the folder {Path(w.folder).name}, already chosen; colleagues who can read it do it."
            if team
            else ""
        )
        found = await self.think(wp.ASK, f"Task: {w.request}{known}", see=not team)
        if found.get("simple") is True and not force:
            return False
        raw = found.get("questions")
        questions = []
        for q in raw if isinstance(raw, list) else []:
            text = wp.line(q.get("question"), 200) if isinstance(q, dict) else ""
            opts = q.get("options") if isinstance(q, dict) else None
            if text:
                opts = [o for o in (wp.line(x, 110) for x in opts) if o] if isinstance(opts, list) else []
                questions.append((text, list(dict.fromkeys(opts))))
        questions = questions[: wp.MAX_QUESTIONS]
        if questions:
            await self._state("asking")
        for i, (text, opts) in enumerate(questions, 1):
            shown = f"{i} of {len(questions)}: {text}" if len(questions) > 1 else text
            answer = await self._ask(shown, opts)
            w.answers.append((text, answer or "no preference, choose sensibly"))
        await self._state("drafting", "Thinking")
        if team:
            await self.team_draft(w)
        else:
            w.propose(await self.think(wp.DRAFT, self._brief()))
        while True:
            await self._state("review", "Waiting for you")
            action, data = await self.work_replies.get()
            if action == "cancel":
                raise WorkStopped
            if action == "edit":
                w.edit(data["steps"], data["rev"])
            elif action == "start":
                if data["rev"] is not None and data["rev"] != w.rev:
                    continue  # an answer to a version that has changed since
                if data["steps"] is not None:
                    w.edit(data["steps"], data["rev"])
                if w.steps:
                    return True
            elif action == "revise":
                w.followups.append(data["text"])
                await self._state("drafting", "Thinking")
                before = w.outline()
                try:
                    if team:
                        await self.team_draft(
                            w, f"\nYour last proposal:\n{before}\nThe user wants it changed: {data['text']}"
                        )
                        w.note = ""
                        continue
                    w.propose(
                        await self.think(
                            wp.DRAFT,
                            f"{self._brief()}\nYour last proposal:\n{before}\n"
                            f"The user wants it changed: {data['text']}\nKeep everything else as it is.",
                        )
                    )
                    w.note = ""
                except (wp.PlanUnreadable, TimeoutError):
                    w.note = "I could not change the plan that way. Say it differently, or edit the steps."

    def _brief(self):
        w = self.work
        lines = [f"Task: {w.request}"]
        lines += [f"Asked: {q}\nAnswer: {a}" for q, a in w.answers]
        lines += [f"The user added: {f}" for f in w.followups]
        return "\n".join(lines)

    # ------------------------------------------------------------ running
    async def _run_work(self, t):
        w = self.work
        await self._state("running", "Thinking")
        while True:
            await self.work_go.wait()
            if self.guard_tripped() or self.stopping:
                raise WorkStopped
            step = next(iter(w.pending), None)
            if step is None:
                if self.work_amending:  # a follow-up is still being fitted in
                    await asyncio.wait(list(self.work_amending))
                    continue
                break
            step.status = wp.ACTIVE
            await self._state("running", "Thinking")
            result, b = await self._run_step(step)
            if result.status == "stopped":
                raise WorkStopped
            if self._finished(result):
                w.finish(step, wp.DONE, result.summary or " ".join(b.said[-1:]))
                await self.publish_work()
                continue
            await self._repair(step, result, b)
        done = [s for s in w.steps if s.status == wp.DONE]
        if not done:
            raise WorkStopped
        left = [s.title for s in w.steps if s.status == wp.SKIPPED]
        summary = done[-1].note or w.title
        if left:
            summary += f" (skipped: {'; '.join(left)})"
        w.state = "done"
        self.remember(t, summary)
        self.tasks.note(summary, t.id)

    def _finished(self, result):
        if result.status == "done":
            return True
        if result.status != "unverified":
            return False
        # A dry run never shows the effect; and a missing verdict is no reason
        # to do the work twice.
        return self.mode == "dry-run" or (result.verified_p is None and "changed nothing" not in (result.error or ""))

    def _step_task(self, step):
        w = self.work
        lines = [f"{step.title} (step {w.number(step)} of {len(w.steps)})"]
        lines += [f"  {i}. {'(done) ' if d.done else ''}{d.text}" for i, d in enumerate(step.details, 1)]
        if step.done_when:
            lines.append(f"This step is finished when: {step.done_when}")
        return "\n".join(lines)

    def _step_hint(self, step):
        w = self.work
        ran = [
            f"- {s.title}: {s.status}" + (f", {s.note}" if s.note else "")
            for s in w.steps
            if s.status in (wp.DONE, wp.FAILED, wp.SKIPPED)
        ]
        later = [f"- {s.title}" for s in w.pending]
        parts = [f"The task above is one step of a larger plan. The user's whole request:\n{w.words()}"]
        if ran:
            parts.append("Earlier steps and their results:\n" + "\n".join(ran[-12:]))
        if later:
            parts.append("Later steps, not yours to start now:\n" + "\n".join(later[:12]))
        parts.append(
            "Do only this step."
            + (" Right after you finish detail N, write `task done N`." if step.details else "")
            + ' If the plan is missing something the request needs, write `task add "..."` once and it becomes a step. '
            'When the step is finished write done "..." with the facts later steps need (names, places, numbers).'
        )
        return "\n".join(parts)

    async def _run_step(self, step):
        extra = []
        for _ in range(MAX_ASKED + 1):
            spec = self.first_helper()
            b = self.brain(spec, planning=True, model=self.no_model(spec))
            b.helper, b.for_user = spec, True
            limit = max(STEP_S, self.cfg.max_seconds) if self.cfg.max_seconds else None
            b.cfg.max_seconds = limit or 0.0
            # Never cut the last turn short: its `done` line carries the facts later steps need.
            b.cfg.early_done_threshold = None
            b.hints.append(self._step_hint(step))
            b.hints.extend(extra)
            # What the safety gate judges a line against: the user's words,
            # never only a step a model wrote after reading the screen.
            b.gate_task = f"{self.work.words()}\n(Now on this part of Colleo's own plan: {step.title})"
            b.step_line = lambda op, arg, s=step: self._step_line(s, op, arg)
            try:
                async with asyncio.timeout(limit) as self._budget:
                    await self.fresh(allow_held=True)
                    self.planning = b
                    if self.paused is not None:
                        b.pause()
                    b, result = await self.carry_out(b, self._step_task(step))
            except TimeoutError:
                result = RunResult("timeout", error="the step ran out of time")
            except AgentActing:
                raise
            except Exception as exc:  # no fresh screen, no model: the plan waits instead of ending
                self.last_error = str(exc)
                result = RunResult("error", error=redact(str(exc))[:200] or type(exc).__name__)
            finally:
                self.planning = None
                self._budget = None
            if result.status != "asked":
                return result, b
            answer = await self._ask_text(result.summary[:200] or "What should I do here?", STUCK_S)
            await self.label("Thinking")
            extra.append(
                f"You asked: {result.summary!r}. The user answered: {answer or 'nothing; choose a safe way'!r}."
            )
        return result, b

    def _step_line(self, step, op, arg):
        """`task done N` and `task add "..."` inside a step."""
        w = self.work
        if w is None or op not in ("done", "add"):
            return "only `task done N` and `task add` work inside a plan"
        if op == "add":
            if any(s.title == wp.line(arg, wp.TITLE_CHARS) for s in w.steps) or len(w.steps) >= wp.MAX_STEPS:
                return "the plan has that already" if len(w.steps) < wp.MAX_STEPS else "the plan is full"
            with suppress(wp.PlanUnreadable):
                w.rework({"remaining": [{"title": arg}, *[{"id": s.id} for s in w.pending]]}, "fix", step.root)
            w.note = f"Added a step: {wp.line(arg, wp.TITLE_CHARS)}"
            said = "added to the plan as the next step"
        elif 1 <= arg <= len(step.details):
            step.details[arg - 1].done = True
            said = f"detail {arg} is ticked off"
        else:
            return f"this step has no detail {arg}"
        self._spawn(self.publish_work())
        return said

    # ------------------------------------------------------------ repair
    async def _repair(self, step, result, b):
        w = self.work
        why = result.error or result.summary or result.status
        w.finish(step, wp.FAILED, why)
        if result.failed_model or result.status == "error":
            # The model or the screen is gone: another route cannot help.
            await self._stuck(step, why, b, ["Try again", "Stop here"])
            return
        w.fixes[step.root] = w.fixes.get(step.root, 0) + 1
        if w.fixes[step.root] > wp.MAX_FIXES:
            await self._stuck(step, why, b, ["Try again", "Skip this step", "Stop here"])
            return
        await self._fix(step, why, b)

    async def _fix(self, step, why, b, guidance=""):
        async with self.work_lock:  # a follow-up being fitted in goes first
            await self._fix_now(step, why, b, guidance)

    async def _fix_now(self, step, why, b, guidance):
        w = self.work
        await self._state("fixing", "Thinking")
        user = (
            f"{self._brief()}\nThe plan:\n{w.outline()}\nThe step that failed: {step.id} {step.title}\n"
            f"Why: {why}\nIts last actions: {'; '.join(b.confirmed[-12:]) or 'none'}"
            + (f"\nThe user says how to go on: {guidance}" if guidance else "")
        )
        try:
            value = await self.think(wp.FIX, user)
            question = wp.line(value.get("goal_change"), 200)
            if question and not guidance:
                picked = await self._choose(question, ["Yes, do that", "Skip this step", "Stop here"], STUCK_S)
                if picked is None:
                    await self._wait_paused()
                    self._again(step)
                    return
                if picked[0] == 3:
                    raise WorkStopped
                if picked[0] == 2:
                    step.status = wp.SKIPPED
                    return
                w.followups.append(f"{question} -> {picked[1] or 'yes'}")
            before = {s.id for s in w.steps}
            w.rework(value, "fix", step.root)
            if not any(s.id not in before for s in w.steps):
                raise wp.PlanUnreadable("the repair adds nothing")
            w.note = wp.line(value.get("note"), 160) or f"Trying another way for: {step.title}"
        except (WorkStopped, AgentActing):
            raise
        except Exception as exc:
            self.last_error = f"repair: {type(exc).__name__}"
            self._again(step)  # no better idea: the same step once more, still counted

    def _again(self, step):
        """The failed step once more, as a new step after it."""
        w = self.work
        w.retry(step)
        w.note = f"Trying again: {step.title}"

    async def _stuck(self, step, why, b, options):
        """Three repairs did not help: the user decides."""
        await self._state("waiting")
        prompt = f"I'm stuck on “{step.title}”: {wp.line(why, 140)}"
        if "Skip this step" in options:
            options = [*options, OTHER]
        picked = await self._choose(prompt, options, STUCK_S)
        choice = options[picked[0] - 1] if picked and picked[0] else None
        words = picked[1] if picked and not picked[0] else None
        if choice == OTHER:
            words = await self._ask_text("How should I go on?", STUCK_S)
        self.work.fixes[step.root] = 0
        await self.label("Thinking")
        if choice == "Stop here":
            raise WorkStopped
        if choice == "Skip this step":
            step.status = wp.SKIPPED
        elif words:
            self.work.followups.append(words)
            await self._fix(step, why, b, guidance=words)
        else:
            if choice is None:  # nobody there, or put aside: keep the work, wait for Resume
                await self._wait_paused()
            self._again(step)

    async def _wait_paused(self):
        self.work.state = "running"
        await self.pause("user")
        await self.publish_work()
        await self.work_go.wait()

    # ------------------------------------------------------------ the user's word
    async def plan_reply(self, d):
        """`plan.reply` from the client."""
        action, rev, steps, text = d.get("action"), d.get("rev"), d.get("steps"), d.get("text")
        if action not in ("start", "cancel", "edit", "revise"):
            raise ValueError("invalid plan action")
        if rev is not None and (isinstance(rev, bool) or not isinstance(rev, int)):
            raise ValueError("invalid plan revision")
        if steps is not None and (not isinstance(steps, list) or len(steps) > wp.MAX_STEPS):
            raise ValueError("invalid plan steps")
        if action == "edit" and steps is None:
            raise ValueError("a plan edit needs steps")
        text = wp.line(text, 2000)
        if action == "revise" and not text:
            raise ValueError("say what to change")
        w = self.work
        if w is None or d.get("plan_id") != w.id:
            return  # that plan is over
        if action == "cancel":
            if w.state == "review":
                self.work_replies.put_nowait(("cancel", {}))
            else:
                await self.stop()
        elif w.state in STATES_WAITING:
            self.work_replies.put_nowait((action, {"rev": rev, "steps": steps, "text": text}))
        elif action == "edit":
            w.edit(steps, rev)
            await self.publish_work()
        elif action == "revise":
            await self.work_words(text)

    async def work_words(self, text, spoken=False, meant=None):
        """Typed or spoken words while a plan is made or worked on."""
        w = self.work
        text = text.strip()
        if commander.is_stop(text):
            await self.stop()
            return "stop"
        if self.answer_prompt(text):
            return "answer"
        meant = meant or await intent.judge(self, text, task=w.title, review=w.state == "review", spoken=spoken)
        if meant == "stop":
            await self.stop()
            return "stop"
        if w.state in STATES_WAITING:
            if meant == "approve" and w.state == "review":
                self.work_replies.put_nowait(("start", {"rev": w.rev, "steps": None}))
                return "start"
            if meant == "ignore":
                return "ignore"
            if meant is None and w.state == "review" and _GO.match(text.strip(" .!。！,，")):
                self.work_replies.put_nowait(("start", {"rev": w.rev, "steps": None}))
                return "start"
            if spoken and meant is None and (await self._route(text, w)).kind == "ignore":
                return "ignore"
            if self.work is w:
                self.work_replies.put_nowait(("revise", {"text": text}))
                await self.emit("voice.routed", route="steer", text=text[:300])
            return "steer"
        known = meant in commander.ROUTES
        r = commander.judged(text, meant) if known else await self._route(text, w, spoken)
        if r.kind == "stop":
            await self.stop()
        elif r.kind == "question":
            self._spawn(self.answer(text, w.title))
        elif r.kind != "ignore":
            if self.work is not w or w.state in ("done", "stopped"):
                # The plan ended while the words were being sorted.
                await self.queue(text) if self.turn_busy() else await self.start(text, user=True)
                return "queue"
            w.followups.append(text)
            if r.kind == "steer":
                if self.planning is not None:
                    self.planning.steer(text, urgent=r.urgent)
                if self.paused is not None:
                    await self.resume()
            task = asyncio.create_task(self._amend(w, text, r.kind))
            self.work_amending.add(task)
            task.add_done_callback(self.work_amending.discard)
        if r.kind not in ("ignore", "stop"):
            await self.emit("voice.routed", route=r.kind, text=text[:300])
        return r.kind

    async def _route(self, text, w, spoken=True):
        try:
            decider = get_decider(self.cfg.decider, self.cfg)
        except Exception:
            decider = None
        step = w.active
        return await commander.route(text, f"{w.title}. Now: {step.title if step else ''}", decider, spoken=spoken)

    async def _amend(self, w, text, kind):
        """Fit a follow-up into the steps that have not started, while the
        current one goes on."""
        async with self.work_lock:
            changed, note = 0, ""
            try:
                running = w.active
                value = await self.think(
                    wp.AMEND,
                    f"{self._brief()}\nThe plan:\n{w.outline()}\n"
                    f"Running now: {running.title if running else 'nothing'}\nThe user just said: {text}",
                )
                changed = w.rework(value, "added")
                note = wp.line(value.get("note"), 160)
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                self.last_error = f"amend: {type(exc).__name__}"
            if not changed and kind == "queue":
                with suppress(ValueError):
                    w.append(text)  # never lost, even when the model could not place it
                    changed = 1
            if changed:
                w.note = note or f"Added: {wp.line(text, 100)}"
                await self.publish_work()

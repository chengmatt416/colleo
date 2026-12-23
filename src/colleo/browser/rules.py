"""What a browser step may do by itself, and what the user is asked.

Reading, searching and filling in run freely. A step that lasts (sends, posts,
buys, deletes, changes an account) asks first. The words on a page are only
ever judged here, they are never followed.
"""

from __future__ import annotations

import ipaddress
import re
from urllib.parse import urlsplit

from ..decide.local import BACKS_OUT, risky
from ..open_links import instant_link, link_error

# A form's button that only looks something up, moves on or keeps a filter.
HARMLESS = re.compile(
    r"^\W*(search|find|look ?up|go|filter|apply filters?|show( results| more)?|next|continue|back|previous|"
    r"calculate|compare|translate|convert|check availability|"
    r"搜尋|搜索|搜寻|查詢|查询|查找|篩選|筛选|下一步|下一頁|下一页|繼續|继续|検索|次へ|続ける|검색|다음|계속|"
    r"buscar|siguiente|continuar|suchen?|weiter|rechercher|chercher|suivant|continuer|cerca|avanti|continua|"
    r"pesquisar|próximo|zoeken|volgende|szukaj|dalej|поиск|найти|далее|продолжить|بحث|التالي|खोजें|आगे)\W*$",
    re.I,
)
CARD = re.compile(r"\bcc-(number|csc|exp)|card number|\bcvv\b|\bcvc\b|\biban\b|卡號|卡号", re.I)
WORDS_OF_A_BUTTON = 5  # a link longer than this is a headline, not a command


class Refused(ValueError):
    """Never done, whatever the user would answer."""


def own_computer(url: str) -> bool:
    host = (urlsplit(url).hostname or "").lower()
    if host == "localhost" or host.endswith(".localhost"):
        return True
    try:
        ip = ipaddress.ip_address(host)
        return ip.is_loopback or ip.is_unspecified
    except ValueError:
        return False


def address(text: str, closed_ports: frozenset[int] = frozenset()) -> str:
    """A web address to open, or Refused."""
    text = text.strip()
    if re.match(r"(localhost|127\.0\.0\.1)(:\d+)?(/|$)", text, re.I):
        text = "http://" + text
    url = instant_link(text) or text
    if urlsplit(url).scheme.lower() not in ("http", "https"):
        raise Refused(f"{text[:80]!r} is not a web address (http or https)")
    if why := link_error(url):
        raise Refused(why)
    if own_computer(url) and (urlsplit(url).port or 80) in closed_ports:
        raise Refused("that address belongs to Colleo itself")
    return url


def shown_name(facts: dict) -> str:
    for key in ("name", "label", "title", "placeholder"):
        if v := str(facts.get(key) or "").strip():
            return v[:80]
    return ""


def asks_click(facts: dict, url: str) -> str:
    """Why a click needs the user's yes, or ""."""
    if own_computer(url):
        return ""  # the user's own work in progress
    name = shown_name(facts)
    if dialog := str(facts.get("dialog") or ""):
        # "OK" says nothing; the question above it does.
        if risky(dialog) and facts.get("tag") in ("button", "a", "div", "span") and not BACKS_OUT.match(name):
            return f"it answers {dialog[:120]!r}"
    if not name:
        # A picture without words: its internal names are all there is.
        inside = re.sub(r"[-_]+", " ", f"{facts.get('id') or ''} {facts.get('class') or ''}")
        inside = re.sub(r"(?<=[a-z])(?=[A-Z])", " ", inside)
        if risky(inside):
            return f"a button without a name ({inside.strip()[:60]})"
    headline = facts.get("tag") == "a" and facts.get("href") and len(name.split()) > WORDS_OF_A_BUTTON
    if name and not headline and risky(name):
        return f"{name!r}"
    return asks_form(facts.get("form"), name) if (facts.get("form") or {}).get("submits") else ""


def asks_form(form: dict | None, name: str) -> str:
    """Why sending this form needs a yes, or ""."""
    if not form or HARMLESS.match(name or ""):
        return ""
    if form.get("search") and not form.get("password"):
        return ""
    if form.get("method") != "post" and form.get("fields", 0) <= 1 and not form.get("password") and not risky(name):
        return ""  # one box and a button: a search, whatever it is called
    return f"it sends the form with {name!r}" if name else "it sends the form"


def asks_key(keys: str, facts: dict, url: str) -> str:
    """Why a key press needs a yes, or "". Return sends, Space presses."""
    parts = {p.lower() for p in keys.split("+")}
    if own_computer(url) or not parts & {"enter", "return", "space", " "}:
        return ""
    if facts.get("inframe"):
        return "it presses a key in an embedded page"
    tag, kind = facts.get("tag"), facts.get("type")
    if (
        tag in ("button", "a", "summary")
        or facts.get("role") in ("button", "link", "menuitem")
        or kind in ("submit", "button")
    ):
        return asks_click(
            facts | {"form": (facts.get("form") or {}) and {**facts["form"], "submits": kind == "submit"}}, url
        )
    if not parts & {"enter", "return"} or "shift" in parts:
        return ""
    if tag == "textarea" or facts.get("editable"):
        return f"Return may send what is written in {shown_name(facts) or 'this field'!r}"
    form = facts.get("form")
    return asks_form(form, form.get("send", "")) if form else ""


def refuse_fill(facts: dict) -> None:
    if facts.get("type") == "password":
        raise Refused("passwords are typed only by the user: ask them to sign in with Settings > Browser > Sign in")
    if facts.get("type") == "file":
        raise Refused("choosing a file is left to the user")
    if CARD.search(" ".join(str(facts.get(k) or "") for k in ("autocomplete", "label", "placeholder", "title", "id"))):
        raise Refused("card and bank numbers are typed only by the user")

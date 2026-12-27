"""Reads prices and exchange rates out of public documents. Text in, figures out; no network here.

Nothing is guessed. A document that does not look as expected raises `Unreadable`, and a single row
that does not add up is left out and named in the notes. In both cases the last known price stays.
"""

import html
import json
import re
import xml.etree.ElementTree as ElementTree
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from decimal import Decimal


class Unreadable(Exception):
    """The document has changed, or is not the one expected."""


@dataclass
class Found:
    """What a page says about one model, in dollars per million tokens."""

    name: str
    rates: dict
    over: int | None = None  # longer prompts pay `long`
    long: dict | None = None
    modes: dict = field(default_factory=dict)
    calls: dict = field(default_factory=dict)
    next: tuple | None = None  # an announced price: (first day, rates); () where the page would name one


@dataclass
class Page:
    models: dict = field(default_factory=dict)
    notes: list = field(default_factory=list)


# Tables


@dataclass
class Table:
    titles: list  # the headings above it, outermost first, then the last short line before it
    head: list
    rows: list


def plain(cell):
    """The text of a cell without links, footnotes and markup."""
    cell = re.sub(r"<sup>.*?</sup>", "", cell)
    cell = re.sub(r"<br\s*/?>", " ; ", cell)
    cell = re.sub(r"</?[a-zA-Z][^>]*>", "", cell)
    cell = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", cell)
    return " ".join(re.sub(r"[`*\\]", "", html.unescape(cell)).split())


def cells(line):
    return [plain(c) for c in re.split(r"(?<!\\)\|", re.sub(r"^\||\|$", "", line.strip()))]


def tables(text):
    out, path, label, fenced = [], [], "", False
    lines = [line.strip() for line in text.splitlines()] + [""]
    i = 0
    while i < len(lines) - 1:
        line, i = lines[i], i + 1
        if line.startswith("```"):
            fenced = not fenced
        elif fenced or not line:
            continue
        elif heading := re.match(r"(#{1,6})\s+(.+)", line):
            path, label = [h for h in path if h[0] < len(heading[1])] + [(len(heading[1]), plain(heading[2]))], ""
        elif line.startswith("|") and re.fullmatch(r"\|[\s:|-]*-[\s:|-]*", lines[i]):
            rows, i = [], i + 1
            while lines[i].startswith("|"):
                rows.append(cells(lines[i]))
                i += 1
            head = cells(line)
            if any(len(row) != len(head) for row in rows):
                raise Unreadable(f"a table with rows of different length below {path and path[-1][1]!r}")
            out.append(Table([title for _, title in path] + [label], head, rows))
        elif len(line) < 60:
            label = plain(line)
    return out


def column(head, *words):
    """The one column whose title contains all words."""
    hits = [i for i, title in enumerate(head) if all(word in title.lower() for word in words)]
    if len(hits) != 1:
        raise Unreadable(f"no single column {' '.join(words)!r} among {head}")
    return hits[0]


def money(cell, unit=r"\s*/\s*MTok"):
    """The one price in a cell. Anything besides the amount and the expected unit is refused."""
    m = re.fullmatch(r"\$\s?(\d[\d,]*(?:\.\d+)?)(?:\s*USD)?" + unit, cell)
    if not m:
        raise Unreadable(f"not a price as expected: {cell!r}")
    return Decimal(m[1].replace(",", ""))


def mode(rates, of):
    """A service level as a factor on every rate, or as rates of its own where one factor will not do."""
    factors = {k: rates[k] / of[k] for k in rates if of.get(k)}
    if len(set(factors.values())) == 1:
        return {"factor": factors["input"]}
    own = {k: rates.get(k, v * factors["input"]) for k, v in of.items()}
    return {"rates": own}


# Anthropic


def claude_id(name):
    """"Claude Opus 5.6" is claude-opus-5-6; before version 4 the number came first."""
    _, family, version = name.split()
    parts = [family.lower(), version.replace(".", "-")]
    return "-".join(["claude"] + (parts if int(version.split(".")[0]) >= 4 else parts[::-1]))


def claude(text):
    page, every = Page(), tables(text)
    main = [t for t in every if "model" in t.head[0].lower() and any("cache" in h.lower() for h in t.head[1:]) and len(t.head) > 4]
    if len(main) != 1:
        raise Unreadable(f"{len(main)} tables of model prices")
    head = main[0].head
    at = dict(input=column(head, "base input"), output=column(head, "output"), cached=column(head, "cache", "hits"),
              shortWrite=column(head, "5m"), longWrite=column(head, "1h"))

    def model(cell):
        m = re.fullmatch(r"(Claude [A-Z]\w+ \d+(?:\.\d+)?)(?:\s*\((.*)\))?", cell)
        return m and (claude_id(m[1]), m[1], re.search(r"prompts (up to|over) ([\d,]+) tokens", m[2] or ""))

    for row in main[0].rows:
        if not (known := model(row[0])):
            page.notes.append(f"a model name of a new kind: {row[0]!r}")
            continue
        key, name, limit = known
        rates = {k: money(row[i]) for k, i in at.items()}
        over = int(limit[2].replace(",", "")) if limit else None
        found = page.models.get(key)
        if limit and limit[1] == "over":
            if not found or found.over != over:
                raise Unreadable(f"{name}: a long price without its short one")
            found.long = rates
        elif found:
            raise Unreadable(f"{name} is listed twice")
        else:
            page.models[key] = Found(name, rates, over)
    if any((f.over is None) != (f.long is None) for f in page.models.values()):
        raise Unreadable("a short price without its long one")

    for t in every:
        level = next((m for m, words in (("fast", "fast mode"), ("batch", "batch")) if words in t.titles[-2].lower()), None)
        if not level or "model" not in t.head[0].lower():
            continue
        i, o = column(t.head, "input"), column(t.head, "output")
        for row in t.rows:
            known = model(row[0])
            if known and known[0] in page.models and not (known[2] and known[2][1] == "over"):
                found = page.models[known[0]]
                found.modes[level] = mode(dict(input=money(row[i]), output=money(row[o])), found.rates)
    # The model an American data centre costs more for, and the price of a search, are only told in words.
    if us := re.search(r"For Claude (\d+)(?:\.(\d+))? and later models, specifying US-only inference.{0,120}?(\d\.\d+)x multiplier", plain(text)):
        for key, found in page.models.items():
            version = tuple(int(n) for n in found.name.split()[-1].split("."))
            if version >= (int(us[1]), int(us[2] or 0)):
                found.modes["us"] = {"factor": Decimal(us[3])}
    if search := re.search(r"web search costs \$(\d+(?:\.\d+)?) USD per 1,000 searches", plain(text)):
        for found in page.models.values():
            found.calls["webSearch"] = Decimal(search[1]) / 1000
    return page


# OpenAI

LEVELS = {"standard": "", "batch": "batch", "fast": "fast", "priority": "fast", "ultrafast": "ultrafast", "flex": "flex"}
#: Tables of other things than text tokens.
OTHER = re.compile(r"audio|image|video|embed|transcri|speech|moderation|tun|tool|realtime|deep research|computer use|container|storage", re.I)


def level(titles):
    """The service level a table belongs to: what the nearest title names, if any names one."""
    for title in reversed(titles):
        hits = {LEVELS[word] for word in LEVELS if re.search(rf"\b{word}\b", title.lower())}
        if len(hits) == 1:
            return hits.pop()
    return None


def openai(text):
    page = Page()
    if not re.search(r"per 1M tokens|per (?:1 )?million tokens|/ ?1M tokens", text, re.I):
        raise Unreadable("the unit is not stated")
    limit = re.search(r"up to ([\d,]+)(K?)\s+(?:total )?input tokens", plain(text), re.I)
    limit = int(limit[1].replace(",", "")) * (1000 if limit[2] else 1) if limit else None
    levels = {}
    for t in tables(text):
        if any(OTHER.search(title) for title in t.titles):
            continue
        head, rows = t.head, t.rows
        if rows and not any("input" in h.lower() for h in head) and any("input" in c.lower() for c in rows[0]):
            # A head of two lines: groups such as "Long context", and the columns below them.
            group, joined = "", []
            for title, below in zip(head, rows[0]):
                group = title or group
                joined.append(f"{group} {below}")
            head, rows = joined, rows[1:]
        if "model" not in head[0].lower() or not any("input" in h.lower() for h in head):
            continue
        at = {}
        for i, title in enumerate(head[1:], 1):
            title = title.lower()
            kind = ("write" if "write" in title else "cached" if "cache" in title else "output" if "output" in title
                    else "input" if "input" in title else None)
            if kind:
                if at.setdefault(("long" in title, kind), i) != i:
                    raise Unreadable(f"two columns for the same price: {head}")
        if not all((False, kind) in at for kind in ("input", "output")):
            raise Unreadable(f"no input and output price among {head}")
        name = level(t.titles)
        if name is None:
            raise Unreadable(f"a price table without a service level below {t.titles}")
        for row in rows:
            m = re.fullmatch(r"([a-z][\w.-]+)(?:\s*\(.*\))?", row[0])
            if not m:
                page.notes.append(f"a model name of a new kind: {row[0]!r}")
                continue

            def rates(long):
                found = {kind: money(row[i], "(?:\\s*/\\s*1M(?: tokens)?)?") for (l, kind), i in at.items() if l == long and row[i] not in ("", "-", "–", "—", "N/A")}
                return found if "input" in found and "output" in found else None

            if rates(False):
                new = (rates(False), rates(True))
                if levels.setdefault(name, {}).setdefault(m[1], new) != new:
                    raise Unreadable(f"{m[1]} is listed twice with different prices")
    if not levels.get(""):
        raise Unreadable("no table of standard prices")
    for model, (short, long) in levels[""].items():
        if long and not limit:
            raise Unreadable("long prices without the length they begin at")
        found = Found(model, short, limit if long else None, long)
        for name in ("fast", "ultrafast", "batch"):
            if other := levels.get(name, {}).get(model):
                found.modes[name] = mode(other[0], short)
        page.models[model] = found
    return page


# Google


def priced(cell):
    """The text prices in a cell: {(long prompt, "now" or "next"): amount}, the length limit, and the day a new price begins."""
    out, limit, begins = {}, None, None
    for amount, note in re.findall(r"\$\s?(\d[\d,]*(?:\.\d+)?)([^$]*)", cell):
        if re.search(r"per hour|storage|per image|per second|per video|1,000 ", note) or ("audio" in note and "text" not in note):
            continue
        size = re.search(r"prompts\s*(<=|≤|<|>)\s*([\d,]+)\s*(k?)\b", note)
        day = re.search(r"(through|until|starting|from)\s+([A-Z][a-z]+ \d{1,2}, \d{4})", note)
        when = "now"
        if size:
            limit = int(size[2].replace(",", "")) * (1000 if size[3] else 1)
        if day:
            date = datetime.strptime(day[2], "%B %d, %Y").date()
            if day[1] in ("starting", "from"):
                when = "next"
            else:
                date += timedelta(days=1)
            if begins not in (None, date):
                raise Unreadable(f"two different days in {cell!r}")
            begins = date
        key = (bool(size) and size[1] == ">", when)
        if key in out:
            raise Unreadable(f"two prices for the same thing in {cell!r}")
        out[key] = Decimal(amount.replace(",", ""))
    return out, limit, begins


def google(text):
    page = Page()
    for section in re.split(r"(?m)^##\s+", text)[1:]:
        ids = re.findall(r"`(gemini-[\w.-]+)`", section.split("\n|", 1)[0])
        for t in tables("## " + section) if ids else []:
            paid = [i for i, h in enumerate(t.head) if "paid tier" in h.lower()]
            if len(paid) != 1 or level(t.titles) not in (None, ""):
                continue
            if not re.search(r"1M tokens", t.head[paid[0]]):
                raise Unreadable("the unit is not stated")
            rows = {row[0].lower(): row[paid[0]] for row in t.rows}
            parts, limits, days = {}, set(), set()
            for kind, words in (("input", "input price"), ("output", "output price"), ("cached", "caching price")):
                cell = [value for title, value in rows.items() if words in title]
                parts[kind], limit, day = priced(cell[0]) if len(cell) == 1 else ({}, None, None)
                limits |= {limit} - {None}
                days |= {day} - {None}
            if (False, "now") not in parts["input"] or (False, "now") not in parts["output"]:
                break  # not sold by the token
            if len(limits) > 1 or len(days) > 1:
                raise Unreadable(f"{ids[0]}: different lengths or days for one model")

            def rates(long, when):
                chosen = {k: p.get((long, when), p.get((long, "now"))) for k, p in parts.items()}
                return {k: v for k, v in chosen.items() if v is not None}

            name = plain(section.split("\n", 1)[0])
            long = rates(True, "now") if (True, "now") in parts["input"] else None
            changes = any(when == "next" for p in parts.values() for _, when in p)
            for key in dict.fromkeys(ids):
                page.models[key] = Found(name, rates(False, "now"), min(limits) if long else None, long,
                                         next=(min(days).isoformat(), rates(False, "next")) if changes and days else ())
            break
    if not page.models:
        raise Unreadable("no model with a paid tier")
    return page


# Lists others keep, to compare with


def litellm(text):
    out = {}
    for name, m in json.loads(text, parse_float=Decimal).items():
        if isinstance(m, dict) and m.get("input_cost_per_token") and m.get("output_cost_per_token") and "/" not in name:
            read = m.get("cache_read_input_token_cost")
            out[name] = tuple(None if v is None else Decimal(str(v)) * 1_000_000 for v in (m["input_cost_per_token"], m["output_cost_per_token"], read))
    return out


def models_dev(text):
    out = {}
    for provider in ("anthropic", "openai", "google"):
        for name, m in json.loads(text, parse_float=Decimal).get(provider, {}).get("models", {}).items():
            cost = m.get("cost") or {}
            if cost.get("input") and cost.get("output"):
                out[name] = tuple(None if v is None else Decimal(str(v)) for v in (cost["input"], cost["output"], cost.get("cache_read")))
    return out


# Exchange rates: what one unit of each currency is worth in `base`


def ecb(text):
    """The European Central Bank's daily reference rates, given as units for one euro."""
    try:
        days = [cube for cube in ElementTree.fromstring(text).iter() if cube.tag.endswith("Cube") and cube.get("time")]
        day = max(days, key=lambda cube: cube.get("time"))
        values = {cube.get("currency"): Decimal(cube.get("rate")) for cube in day}
    except (ElementTree.ParseError, ValueError, TypeError, ArithmeticError) as e:
        raise Unreadable(f"exchange rates: {e}")
    if "USD" not in values or min(values.values()) <= 0:
        raise Unreadable("exchange rates without the dollar")
    return dict(date=day.get("time"), base="EUR", values={k: round(1 / v, 9) for k, v in values.items()})


def bank_of_canada(text):
    """Daily average rates of the Bank of Canada: Canadian dollars for one unit."""
    try:
        last = max(json.loads(text, parse_float=Decimal)["observations"], key=lambda o: o["d"])
        values = {m[1]: Decimal(str(v["v"])) for k, v in last.items() if (m := re.fullmatch(r"FX([A-Z]{3})CAD", k))}
    except (KeyError, ValueError, TypeError, ArithmeticError) as e:
        raise Unreadable(f"exchange rates: {e}")
    if "USD" not in values or min(values.values()) <= 0:
        raise Unreadable("exchange rates without the dollar")
    return dict(date=last["d"], base="CAD", values=values)

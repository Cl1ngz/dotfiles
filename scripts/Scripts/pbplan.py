#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["pdfplumber>=0.11"]
# ///
"""
pbplan - Politechnika Białostocka (WI) timetable: terminal view + iCal.

Downloads the timetable PDF linked from the faculty page, reads the grid by
coordinates (colored cells, diagonal "triangle" cells, time rows), filters
it for your Ps group and turns it into dated events using the semester
calendar (odd/even weeks, days off, I/II days).

Commands (default: show):
    pbplan.py                         weekly template for your group
    pbplan.py week [DATE|next]        what you actually have this/next week
    pbplan.py ics [--out FILE]        write the .ics
    pbplan.py sync                    download, diff, rebuild .ics, notify, publish
    pbplan.py drop REGEX [--from D] [--until D] [--on D ...] [--kind W]
                                      remember that a class ended / is cancelled
    pbplan.py init                    write a starter config

Settings live in ~/.config/pbplan/config.toml (see `init`); flags override them.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import time
import tomllib
import urllib.request
from dataclasses import asdict, dataclass, field, replace
from html import unescape
from pathlib import Path
from urllib.parse import urljoin

import pdfplumber

# ------------------------------------------------------------------ paths --
CONFIG_DIR = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "pbplan"
DATA_DIR = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "pbplan"

DEFAULTS = {
    "index_url": "https://degra.wi.pb.edu.pl/rozklady/rozklad.php?page=st",
    "pdf_name": "isi5",          # informatyka, I stopień, sem. 5 -> doc/isi5.pdf
    "ps": None,                  # your Ps group
    "lang": None,                # regex for your language group(s)
    "hide": [],                  # regexes, hidden everywhere
    "drop": [],                  # [[drop]] rules, see `init`
    "upper_is": "I",             # subject above the diagonal = odd week (I)
    "calendar": "semestr.toml",  # relative to the config dir
    "ics": str(DATA_DIR / "plan.ics"),
    "calendar_name": "Plan PB",
    "publish": "",               # shell command run after the .ics changes
    "notify": True,              # notify-send on changes (sync)
}

DAYS_PL = ["PONIEDZIAŁEK", "WTOREK", "ŚRODA", "CZWARTEK", "PIĄTEK", "SOBOTA", "NIEDZIELA"]
_ASCII = str.maketrans("ĄĆĘŁŃÓŚŹŻ", "ACELNOSZZ")
DAY_ALIASES = {d.translate(_ASCII): i for i, d in enumerate(DAYS_PL)}

TYPE_TOKENS = {"Wykład": "W", "W": "W", "Ps": "Ps", "P": "P", "Ćw": "Ćw", "L": "L", "Lab": "L"}
KIND_LABEL = {"W": "wykład", "Ps": "pracownia", "P": "projekt", "Ćw": "ćwiczenia", "L": "laboratorium"}

HEADER_COLORS = {(1.0, 1.0, 1.0), (0.878431, 0.878431, 0.878431)}
COLOR_TYPES = {                                # fallback when the text has no type token
    (0.709804, 0.956863, 0.721569): "W",       # green   - lectures
    (0.607843, 0.768627, 1.0): "Ps",           # blue    - Ps
    (0.807843, 0.807843, 1.0): "P",            # violet  - project
    (0.788235, 0.988235, 0.854902): "Ćw",      # mint    - English
    (1.0, 1.0, 0.682353): "Ćw",                # yellow  - other languages
}


# ------------------------------------------------------------------ model --
@dataclass
class Event:
    day: str
    day_index: int                 # 0 = Monday
    start: str                     # "08:30"
    end: str                       # "10:00"
    subject: str
    kind: str                      # W / Ps / P / Ćw / L
    room: str
    teacher: str
    slots: list = field(default_factory=list)   # [["08:30","09:15"], ["09:15","10:00"]]
    cw: list = field(default_factory=list)      # Ćw columns covered
    ps: list = field(default_factory=list)      # Ps groups covered
    split: str | None = None       # "upper" / "lower" half of a diagonal cell (biweekly)
    aligned: bool = True           # False for cells off the column grid (English groups)
    raw: str = ""


@dataclass
class Occurrence:
    date: dt.date
    start: str
    end: str
    ev: Event
    week: str                      # parity of that day: I / II / I/II
    partial: bool = False          # shortened (1 h) on an I/II day
    as_day: int | None = None      # schedule of another weekday


# ---------------------------------------------------------------- helpers --
def to_date(v) -> dt.date:
    if isinstance(v, dt.datetime):
        return v.date()
    if isinstance(v, dt.date):
        return v
    s = str(v).strip()
    for fmt in ("%Y-%m-%d", "%d.%m.%Y", "%d.%m.%y"):
        try:
            return dt.datetime.strptime(s, fmt).date()
        except ValueError:
            pass
    raise ValueError(f"bad date: {v!r} (use YYYY-MM-DD)")


def day_index(name: str) -> int | None:
    return DAY_ALIASES.get(name.strip().upper().translate(_ASCII))


def other_parity(p: str) -> str:
    return "II" if p == "I" else "I"


def event_parity(e: Event, upper_is: str) -> str | None:
    if e.split == "upper":
        return upper_is
    if e.split == "lower":
        return other_parity(upper_is)
    return None


# --------------------------------------------------------------- fetching --
def _get(url: str, tries: int = 3) -> bytes:
    last = None
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (pbplan)"})
            with urllib.request.urlopen(req, timeout=30) as r:
                return r.read()
        except Exception as ex:          # network hiccup / laptop just woke up
            last = ex
            if i + 1 < tries:
                time.sleep(10 * (i + 1))
    raise SystemExit(f"download failed: {url}: {last}")


def find_pdf_url(index_url: str, name: str) -> str:
    html = _get(index_url).decode("utf-8", "replace")
    pat = re.compile(r'href\s*=\s*["\']([^"\']*?\b' + re.escape(name) + r'\.pdf[^"\']*)["\']', re.I)
    m = pat.search(html)
    if not m:
        raise SystemExit(f"no link to {name}.pdf found on {index_url}")
    return urljoin(index_url, unescape(m.group(1)))


def load_pdf(args, cfg) -> tuple[bytes, str]:
    cache = DATA_DIR / "plan.pdf"
    if args.pdf:
        return Path(args.pdf).expanduser().read_bytes(), args.pdf
    if args.offline:
        if not cache.exists():
            raise SystemExit("no cached PDF yet - run once without --offline")
        return cache.read_bytes(), str(cache)
    url = args.url or find_pdf_url(cfg["index_url"], cfg["pdf_name"])
    data = _get(url)
    if not data.startswith(b"%PDF"):
        raise SystemExit(f"{url} did not return a PDF")
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    cache.write_bytes(data)
    return data, url


# ---------------------------------------------------------------- parsing --
def _norm_color(c):
    if isinstance(c, (list, tuple)) and len(c) == 3:
        return tuple(round(float(v), 6) for v in c)
    return None


def _time(s: str) -> str:
    h, m = re.split(r"[.:]", s)
    return f"{int(h):02d}:{m}"


def _lines(chars):
    """Chars (content-stream order) -> text lines. Each cell's text is its own
    run in the stream, so neighbouring cells that overlap stay apart."""
    lines, cur = [], []
    for ch in chars:
        if cur:
            prev = cur[-1]
            jump = ch["x0"] < prev["x0"] - 0.5 or ch["x0"] - prev["x1"] > 3 * ch["size"]
            if abs(ch["top"] - prev["top"]) > 1.0 or jump:
                lines.append(cur)
                cur = []
        cur.append(ch)
    if cur:
        lines.append(cur)
    out = []
    for ln in lines:
        text = "".join(c["text"] for c in ln)
        if not text.strip():
            continue
        vis = [c for c in ln if c["text"].strip()]
        out.append({"text": text.strip(),
                    "x0": min(c["x0"] for c in vis), "x1": max(c["x1"] for c in vis),
                    "top": min(c["top"] for c in vis), "bottom": max(c["bottom"] for c in vis)})
    return out


def _cols(page, top, bottom, label):
    cells = [r for r in page.rects
             if abs(r["top"] - top) < 0.5 and abs(r["bottom"] - bottom) < 0.5
             and _norm_color(r["non_stroking_color"]) in HEADER_COLORS]
    words = page.crop((0, top, page.width, bottom)).extract_text() or ""
    nums = [int(n) for n in re.findall(label + r"\s*(\d+)", words)]
    cells.sort(key=lambda r: r["x0"])
    if len(nums) != len(cells):
        nums = list(range(1, len(cells) + 1))
    return [(n, r["x0"], r["x1"]) for n, r in zip(nums, cells)]


def _split_cell_text(lines, kind_hint):
    texts = [ln["text"] for ln in lines]
    head_i = 0
    for i, t in enumerate(texts):
        if re.search(r"\s(Wykład|Ps|P|Ćw|W|L|Lab)\s+\S", t) or "CNK" in t:
            head_i = i
            break
    head = texts[head_i]
    teacher = " ".join(t for i, t in enumerate(texts) if i != head_i)
    parts = [p.strip() for p in re.split(r"\s{2,}", head) if p.strip()]
    kind, subject, room = None, head, ""
    for i in range(len(parts) - 1, 0, -1):
        if parts[i] in TYPE_TOKENS:
            kind = TYPE_TOKENS[parts[i]]
            subject, room = " ".join(parts[:i]), " ".join(parts[i + 1:])
            break
    else:
        m = re.match(r"(.*?)\s+((?:CNK\s+)?[A-Z]\d[\w/]*)$", head)
        if m:
            subject, room = m.group(1), m.group(2)
    norm = lambda s: re.sub(r"\s+", " ", s).strip()
    return norm(subject), kind or kind_hint or "?", norm(room), norm(teacher)


def merge_halves(events: list[Event]) -> list[Event]:
    """Both triangles of one cell with the same class -> one weekly event,
    teachers joined 'A / B' (they split the course between them)."""
    out, used = [], set()
    for i, e in enumerate(events):
        if i in used:
            continue
        if e.split:
            for j in range(i + 1, len(events)):
                f = events[j]
                if (j not in used and f.split and f.split != e.split and f.day_index == e.day_index
                        and f.start == e.start and f.end == e.end and f.cw == e.cw
                        and f.subject == e.subject and f.kind == e.kind):
                    up, lo = (e, f) if e.split == "upper" else (f, e)
                    join = lambda a, b: a if a == b else f"{a} / {b}"
                    e = replace(e, teacher=join(up.teacher, lo.teacher), room=join(up.room, lo.room),
                                split=None, raw=f"{up.raw} ‖ {lo.raw}")
                    used.add(j)
                    break
        out.append(e)
    return out


def parse(pdf_bytes: bytes):
    page = pdfplumber.open(io.BytesIO(pdf_bytes)).pages[0]
    full_text = page.extract_text() or ""

    meta = {}
    m = re.search(r"Aktualizacja.*?(\d{2}\.\d{2}\.\d{4})", full_text, re.S)
    meta["updated"] = m.group(1) if m else None
    m = re.search(r"(Studia [^\n]*)", full_text)
    meta["title"] = re.sub(r"\s+\d{2}\.\d{2}\.\d{4}\s*$", "", m.group(1)).strip() if m else None

    # header rows: W / Ćw / Ps
    hdr = sorted({(round(r["top"], 1), round(r["bottom"], 1)) for r in page.rects
                  if _norm_color(r["non_stroking_color"]) in HEADER_COLORS})
    w_cols, cw_cols, ps_cols = (_cols(page, t, b, lab) for (t, b), lab in zip(hdr[:3], ["W", "Ćw", "Ps"]))
    grid_x0, grid_x1 = cw_cols[0][1], cw_cols[-1][2]
    header_bottom = hdr[2][1]

    def cols_in(x0, x1):
        return [n for n, a, b in cw_cols if min(x1, b) - max(x0, a) > 0.5 * (b - a)]

    ps_of_cw = {n: p for p, a, b in ps_cols for n in cols_in(a, b)}
    edges = sorted({round(a) for _, a, _ in cw_cols} | {round(b) for *_, b in cw_cols})

    def aligned(x0, x1):
        return any(abs(x0 - e) <= 1.5 for e in edges) and any(abs(x1 - e) <= 1.5 for e in edges)

    # rows: unfilled full-width stripes = time slots, grouped into day blocks
    stripes = sorted((r for r in page.rects if not r["fill"] and r["x1"] - r["x0"] > 0.8 * page.width),
                     key=lambda r: r["top"])
    rows = []
    for r in stripes:
        label = page.crop((r["x0"], r["top"], grid_x0, r["bottom"])).extract_text() or ""
        tm = re.findall(r"\d{1,2}[.:]\d{2}", label)
        if len(tm) >= 2:
            rows.append({"top": r["top"], "bottom": r["bottom"], "start": _time(tm[0]), "end": _time(tm[1])})
    days, block = [], []
    for row in rows:
        if block and row["top"] - block[-1]["bottom"] > 2:
            days.append(block)
            block = []
        block.append(row)
    if block:
        days.append(block)

    day_names = []
    for i, blk in enumerate(days):
        t, b = blk[0]["top"], blk[-1]["bottom"]
        rot = [c for c in page.chars if not c["upright"] and c["x1"] <= grid_x0 and t <= c["top"] <= b]
        name = "".join(c["text"] for c in sorted(rot, key=lambda c: -c["top"])).strip()
        day_names.append(name if name in DAYS_PL else DAYS_PL[i])

    def locate(top, bottom):
        hit = [(di, row) for di, blk in enumerate(days) for row in blk
               if top - 0.5 <= (row["top"] + row["bottom"]) / 2 <= bottom + 0.5]
        if not hit:
            return None
        return hit[0][0], [[row["start"], row["end"]] for _, row in hit]

    # cells: filled rects + filled triangles
    cells = []
    for r in page.rects:
        col = _norm_color(r["non_stroking_color"])
        if r["fill"] and col not in HEADER_COLORS and r["top"] >= header_bottom - 0.5:
            cells.append({"x0": r["x0"], "x1": r["x1"], "top": r["top"], "bottom": r["bottom"],
                          "color": col, "split": None})
    for c in page.curves:
        if not c["fill"]:
            continue
        pts = c.get("pts") or []
        x0, x1, top, bottom = c["x0"], c["x1"], c["top"], c["bottom"]
        has_tl = any(abs(px - x0) < 0.5 and abs(py - top) < 0.5 for px, py in pts)
        has_br = any(abs(px - x1) < 0.5 and abs(py - bottom) < 0.5 for px, py in pts)
        split = "upper" if has_tl and not has_br else "lower" if has_br and not has_tl else None
        cells.append({"x0": x0, "x1": x1, "top": top, "bottom": bottom,
                      "color": _norm_color(c["non_stroking_color"]), "split": split})

    lines = _lines([c for c in page.chars if c["upright"]])

    def in_cell(ln, cell):
        cx, cy = (ln["x0"] + ln["x1"]) / 2, (ln["top"] + ln["bottom"]) / 2
        if not (cell["x0"] - 0.5 <= cx <= cell["x1"] + 0.5 and cell["top"] - 0.5 <= cy <= cell["bottom"] + 0.5):
            return False
        if cell["split"]:   # diagonal from (x0, bottom) to (x1, top)
            frac = (cx - cell["x0"]) / (cell["x1"] - cell["x0"])
            diag_y = cell["bottom"] - frac * (cell["bottom"] - cell["top"])
            return cy < diag_y if cell["split"] == "upper" else cy > diag_y
        return True

    events = []
    for cell in cells:
        lns = sorted((ln for ln in lines if in_cell(ln, cell)), key=lambda l: (l["top"], l["x0"]))
        loc = locate(cell["top"], cell["bottom"]) if lns else None
        if not loc:
            continue
        di, slots = loc
        subject, kind, room, teacher = _split_cell_text(lns, COLOR_TYPES.get(cell["color"]))
        cw = cols_in(max(cell["x0"], grid_x0), min(cell["x1"], grid_x1))
        events.append(Event(
            day=day_names[di], day_index=DAYS_PL.index(day_names[di]),
            start=slots[0][0], end=slots[-1][1], subject=subject, kind=kind, room=room,
            teacher=teacher, slots=slots, cw=cw,
            ps=sorted({ps_of_cw[n] for n in cw if n in ps_of_cw}),
            split=cell["split"], aligned=aligned(cell["x0"], cell["x1"]),
            raw=" | ".join(l["text"] for l in lns)))
    order = {None: 0, "upper": 1, "lower": 2}
    events.sort(key=lambda e: (e.day_index, e.start, e.cw[:1] or [0], order[e.split]))
    events = merge_halves(events)
    meta["ps_groups"] = {p: [n for n, q in ps_of_cw.items() if q == p] for p, *_ in ps_cols}
    return meta, events


# -------------------------------------------------------------- filtering --
LANG_RE = re.compile(r"^J(ęzyk|\.)", re.I)


def is_language(e: Event) -> bool:
    return bool(LANG_RE.match(e.subject))


def hay(e: Event) -> str:
    return f"{e.subject} {e.kind} {e.room} {e.teacher}"


def select(events, ps=None, lang=None, hide=()):
    """ps: cells covering that Ps column. lang: regex for your language groups -
    they don't follow Ps columns, so with lang they are picked by it alone."""
    hide_re = [re.compile(h, re.I) for h in hide]
    lang_re = re.compile(lang, re.I) if lang else None
    out = []
    for e in events:
        if lang_re and is_language(e):
            if not lang_re.search(hay(e)):
                continue
        elif ps is not None and ps not in e.ps:
            continue
        if any(r.search(hay(e)) for r in hide_re):
            continue
        out.append(e)
    return out


def rule_hits(rule: dict, e: Event, d: dt.date | None) -> bool:
    """[[drop]] rule: match (regex), optional kind, and when:
    nothing = always, dates = those days, from/until = date range (inclusive)."""
    if not re.search(rule.get("match", ""), hay(e), re.I):
        return False
    if rule.get("kind") and rule["kind"] != e.kind:
        return False
    dates = [to_date(x) for x in rule.get("dates", [])]
    f = to_date(rule["from"]) if rule.get("from") else None
    u = to_date(rule["until"]) if rule.get("until") else None
    if not dates and f is None and u is None:
        return True
    if d is None:
        return False
    if d in dates:
        return True
    if f is not None or u is not None:
        return (f is None or d >= f) and (u is None or d <= u)
    return False


# --------------------------------------------------------------- calendar --
@dataclass
class Calendar:
    name: str
    first: dt.date
    last: dt.date
    weeks: dict
    days: dict
    path: str = ""


def load_calendar(path: Path) -> Calendar:
    t = tomllib.loads(path.read_text(encoding="utf-8"))
    return Calendar(name=t.get("name", path.stem), first=to_date(t["first_day"]), last=to_date(t["last_day"]),
                    weeks={to_date(k): str(v).upper() for k, v in t.get("weeks", {}).items()},
                    days={to_date(k): str(v) for k, v in t.get("days", {}).items()}, path=str(path))


def day_rule(cal: Calendar, d: dt.date):
    """-> (schedule weekday, parity, substituted?) or None when there are no classes."""
    if not (cal.first <= d <= cal.last):
        return None
    wd, parity, subst = d.weekday(), cal.weeks.get(d - dt.timedelta(days=d.weekday())), False
    spec = cal.days.get(d)
    if spec:
        for tok in spec.split():
            up = tok.upper()
            if up in ("FREE", "WOLNE", "X"):
                return None
            if up in ("I", "II", "I/II"):
                parity = up
            elif day_index(tok) is not None:
                wd, subst = day_index(tok), True
            else:
                raise SystemExit(f"{cal.path}: can't read {d}: {spec!r}")
    if parity in (None, "X") or (wd >= 5 and not subst):
        return None
    return wd, parity, subst


def expand(events, cal: Calendar, upper_is="I", drop=()):
    """Weekly events -> dated occurrences. On I/II days every class takes 1 hour:
    the first half of the block follows week I, the second half week II
    (weekly classes keep the whole block)."""
    out, d = [], cal.first
    while d <= cal.last:
        rule = day_rule(cal, d)
        if rule:
            wd, parity, subst = rule
            for e in events:
                if e.day_index != wd:
                    continue
                ep = event_parity(e, upper_is)
                slots = e.slots
                if parity in ("I", "II"):
                    if ep and ep != parity:
                        continue
                elif ep:                                   # I/II day, biweekly class
                    half = max(1, len(slots) // 2)
                    slots = slots[:half] if ep == "I" else (slots[half:] or slots[-1:])
                if any(rule_hits(r, e, d) for r in drop):
                    continue
                out.append(Occurrence(d, slots[0][0], slots[-1][1], e, parity,
                                      partial=slots != e.slots, as_day=wd if subst else None))
        d += dt.timedelta(days=1)
    return out


# -------------------------------------------------------------------- ics --
VTIMEZONE = """BEGIN:VTIMEZONE
TZID:Europe/Warsaw
BEGIN:DAYLIGHT
TZOFFSETFROM:+0100
TZOFFSETTO:+0200
TZNAME:CEST
DTSTART:19700329T020000
RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU
END:DAYLIGHT
BEGIN:STANDARD
TZOFFSETFROM:+0200
TZOFFSETTO:+0100
TZNAME:CET
DTSTART:19701025T030000
RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU
END:STANDARD
END:VTIMEZONE""".splitlines()


def _esc(s: str) -> str:
    return s.replace("\\", "\\\\").replace(";", "\\;").replace(",", "\\,").replace("\n", "\\n")


def _fold(line: str) -> list[str]:
    """RFC 5545: max 75 octets per line, continuation lines start with a space."""
    out, cur, size = [], "", 0
    for ch in line:
        n = len(ch.encode())
        if size + n > (75 if not out else 74):
            out.append(cur)
            cur, size = "", 0
        cur += ch
        size += n
    out.append(cur)
    return [out[0]] + [" " + x for x in out[1:]]


def names_map(events):
    """'GRAFIKA KOMPUTEROWA (Graf.)' -> abbreviation 'Graf.' and full name, so the
    Ps cells ('Graf.', 'Systemy mobilne') get the same names as the lectures."""
    m = {}
    for e in events:
        mm = re.match(r"^(.*\S)\s*\(([^()]+)\)$", e.subject)
        if mm:
            full, ab = mm.group(1), mm.group(2)
            m[ab.lower()] = m[full.lower()] = (ab, full)
    return m


def short_full(e: Event, nm) -> tuple[str, str]:
    mm = re.match(r"^(.*\S)\s*\(([^()]+)\)$", e.subject)
    if mm:
        return mm.group(2), mm.group(1)
    return nm.get(e.subject.lower(), (e.subject, e.subject))


def build_ics(occs, all_events, meta, cfg) -> str:
    nm = names_map(all_events)
    upd = meta.get("updated")
    stamp = (dt.datetime.strptime(upd, "%d.%m.%Y").strftime("%Y%m%dT000000Z") if upd
             else dt.datetime.now(dt.UTC).strftime("%Y%m%dT%H%M%SZ"))
    lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//pbplan//PB WI timetable//PL",
             "CALSCALE:GREGORIAN", "METHOD:PUBLISH", f"X-WR-CALNAME:{_esc(cfg['calendar_name'])}",
             "X-WR-TIMEZONE:Europe/Warsaw", "REFRESH-INTERVAL;VALUE=DURATION:PT12H",
             "X-PUBLISHED-TTL:PT12H", *VTIMEZONE]
    seen = set()
    for o in occs:
        e = o.ev
        ab, full = short_full(e, nm)
        key = f"{o.date}|{o.start}|{e.subject}|{e.kind}"
        uid = hashlib.sha1(key.encode()).hexdigest()[:20]
        while uid in seen:
            uid = hashlib.sha1((uid + "+").encode()).hexdigest()[:20]
        seen.add(uid)
        ep = event_parity(e, cfg["upper_is"])
        desc = [full if full != ab else e.subject, KIND_LABEL.get(e.kind, e.kind), e.teacher, f"sala {e.room}"]
        if ep:
            desc.append(f"co 2 tygodnie (tydz. {ep})")
        if o.partial:
            desc.append(f"dzień I/II - zajęcia skrócone do 1 godz. (normalnie {e.start}-{e.end})")
        if o.as_day is not None:
            desc.append(f"zajęcia wg rozkładu na {DAYS_PL[o.as_day].lower()}")
        desc.append(f"rozkład z {upd}" if upd else "")
        ymd = o.date.strftime("%Y%m%d")
        lines += ["BEGIN:VEVENT", f"UID:{uid}@pbplan", f"DTSTAMP:{stamp}",
                  f"DTSTART;TZID=Europe/Warsaw:{ymd}T{o.start.replace(':', '')}00",
                  f"DTEND;TZID=Europe/Warsaw:{ymd}T{o.end.replace(':', '')}00",
                  f"SUMMARY:{_esc(f'{ab} – {KIND_LABEL.get(e.kind, e.kind)}')}",
                  f"LOCATION:{_esc(e.room)}",
                  f"DESCRIPTION:{_esc(chr(10).join(x for x in desc if x))}",
                  f"CATEGORIES:{_esc(KIND_LABEL.get(e.kind, e.kind))}",
                  "TRANSP:OPAQUE", "END:VEVENT"]
    lines.append("END:VCALENDAR")
    return "".join(f + "\r\n" for ln in lines for f in _fold(ln))


# ---------------------------------------------------------------- display --
class C:
    on = sys.stdout.isatty() and not os.environ.get("NO_COLOR")

    @staticmethod
    def w(code, s):
        return f"\033[{code}m{s}\033[0m" if C.on else s


KIND_COLOR = {"W": "32", "Ps": "34", "P": "35", "Ćw": "33", "L": "36"}


def _row(e: Event, start, end, width, extra_flags=(), show_groups=False, upper_is="I", lang_hint=False):
    kind = C.w(KIND_COLOR.get(e.kind, "0"), f"{e.kind:<3}")
    subj = e.subject if len(e.subject) <= width else e.subject[: width - 1] + "…"
    flags = list(extra_flags)
    ep = event_parity(e, upper_is)
    if ep:
        flags.append(f"tydz. {ep}")
    if lang_hint and is_language(e) and not e.aligned:
        flags.append("language group, pick yours with --lang")
    groups = f"Ps {','.join(map(str, e.ps))}" if e.ps and show_groups else ""
    tail = "  ".join(x for x in (e.teacher, C.w("2", groups) if groups else "") if x)
    flag = C.w("33", "  [" + ", ".join(flags) + "]") if flags else ""
    return (f"  {start}–{end}  {kind} {C.w('1', f'{subj:<{width}}')}  "
            f"{C.w('36', f'{e.room:<10}')} {tail}{flag}")


def _width(events):
    cols = shutil.get_terminal_size((140, 40)).columns
    return max(12, min(max((len(e.subject) for e in events), default=12), cols - 80))


def show_template(meta, events, extra="", show_groups=False, upper_is="I", lang_hint=True):
    print(C.w("1", meta.get("title") or "Rozkład zajęć") + (f"  {extra}" if extra else ""))
    if meta.get("updated"):
        print(C.w("2", f"aktualizacja: {meta['updated']}"))
    if not events:
        print("\n(nothing found)")
        return
    width, day = _width(events), None
    for e in events:
        if e.day != day:
            day = e.day
            print("\n" + C.w("1;4", day))
        print(_row(e, e.start, e.end, width, show_groups=show_groups, upper_is=upper_is, lang_hint=lang_hint))
    if any(e.split for e in events):
        print(C.w("2", f"\n[tydz. I] = only in odd weeks, [tydz. II] = only in even weeks"
                     f" (subject above the diagonal = {upper_is})"))


def show_week(meta, occs, cal: Calendar, monday: dt.date, upper_is="I"):
    sunday = monday + dt.timedelta(days=6)
    wk = cal.weeks.get(monday, "?")
    label = {"I": "I (nieparzysty)", "II": "II (parzysty)", "I/II": "I/II", "X": "bez zajęć"}.get(wk, wk)
    print(C.w("1", f"Tydzień {monday:%d.%m}–{sunday:%d.%m.%Y}") + "  ·  " + C.w("33", label))
    if meta.get("updated"):
        print(C.w("2", f"rozkład z {meta['updated']}"))
    mine = [o for o in occs if monday <= o.date <= sunday]
    width = _width([o.ev for o in mine])
    for i in range(7):
        d = monday + dt.timedelta(days=i)
        todays = [o for o in mine if o.date == d]
        rule = day_rule(cal, d)
        if not todays and (i >= 5 or not rule):
            if i < 5:
                print("\n" + C.w("1;4", f"{DAYS_PL[i]} {d:%d.%m}") + C.w("2", "  — wolne / brak zajęć"))
            continue
        head = f"{DAYS_PL[i]} {d:%d.%m}"
        if rule and rule[2]:
            head += f"  (wg rozkładu: {DAYS_PL[rule[0]]})"
        if rule and rule[1] == "I/II":
            head += "  (dzień I/II: 1. godz. bloku wg tyg. I, 2. wg tyg. II)"
        print("\n" + C.w("1;4", head))
        if not todays:
            print(C.w("2", "  (nic)"))
        for o in todays:
            print(_row(o.ev, o.start, o.end, width, ["1 godz."] if o.partial else [], upper_is=upper_is))


def line_of(e: Event) -> str:
    par = f" [{e.split}]" if e.split else ""
    return f"{e.day[:3]} {e.start}–{e.end} {e.kind} {e.subject} {e.room} {e.teacher}{par}"


# ----------------------------------------------------------------- config --
def load_config(path: Path | None):
    cfg = dict(DEFAULTS)
    path = path or CONFIG_DIR / "config.toml"
    if path.exists():
        cfg.update(tomllib.loads(path.read_text(encoding="utf-8")))
    return cfg, path


def calendar_path(cfg, cfg_path: Path, override=None) -> Path:
    p = Path(override or cfg["calendar"]).expanduser()
    return p if p.is_absolute() else cfg_path.parent / p


STARTER = """\
# pbplan config - ~/.config/pbplan/config.toml

pdf_name = "isi5"            # informatyka I st. sem. 5 (name of the PDF on the rozkład page)
ps = 3                       # your Ps group
lang = "Smolarczyk"          # regex for your language group(s): teacher / room / language
hide = []                    # regexes for classes you never attend, e.g. ["J\\\\. ros"]

upper_is = "I"               # subject ABOVE the diagonal = odd week (I). Flip to "II" if wrong.
calendar = "semestr.toml"    # semester calendar (odd/even weeks, days off), next to this file
calendar_name = "Plan PB"
# ics = "~/.local/share/pbplan/plan.ics"   # default

# Shell command run by `sync` after the .ics changed ($PBPLAN_ICS = path of the file).
# Example - secret gist that Google Calendar subscribes to:
# publish = 'gh gist edit YOUR_GIST_ID --filename plan.ics "$PBPLAN_ICS"'
publish = ""
notify = true                # notify-send when your classes change

# Classes that ended early / are cancelled. `pbplan.py drop ...` appends these for you.
#   match = regex on "SUBJECT KIND ROOM TEACHER"   kind = "W" | "Ps" | "P" | "Ćw"
#   no dates -> gone for good;  from/until -> date range (inclusive);  dates = [..] -> single days
#
# [[drop]]
# match = "OCHRONA WŁASNOŚCI"
# kind = "W"
# from = 2027-01-14           # last lecture was 07.01, teacher finished early
"""


def toml_str(s: str) -> str:
    return json.dumps(s, ensure_ascii=False)


def append_drop(cfg_path: Path, regex, kind, f, u, dates, note):
    block = ["", "[[drop]]"]
    if note:
        block.append(f"# {note}")
    block.append(f"match = {toml_str(regex)}")
    if kind:
        block.append(f"kind = {toml_str(kind)}")
    if f:
        block.append(f"from = {to_date(f).isoformat()}")
    if u:
        block.append(f"until = {to_date(u).isoformat()}")
    if dates:
        block.append("dates = [" + ", ".join(to_date(x).isoformat() for x in dates) + "]")
    cfg_path.parent.mkdir(parents=True, exist_ok=True)
    with cfg_path.open("a", encoding="utf-8") as fh:
        fh.write("\n".join(block) + "\n")
    return "\n".join(block[1:])


# ------------------------------------------------------------------- sync --
def notify(title, body, cfg):
    if cfg.get("notify") and shutil.which("notify-send"):
        subprocess.run(["notify-send", "-a", "pbplan", "-i", "x-office-calendar", title, body], check=False)


def do_sync(args, cfg, cfg_path):
    data, src = load_pdf(args, cfg)
    meta, events = parse(data)
    mine = select(events, ps=cfg["ps"], lang=cfg["lang"], hide=cfg["hide"])
    now = [line_of(e) for e in mine]

    state = DATA_DIR / "mine.json"
    prev = json.loads(state.read_text(encoding="utf-8")) if state.exists() else None
    stamp = dt.datetime.now().strftime("%Y-%m-%d %H:%M")
    print(f"[{stamp}] {src}  (aktualizacja {meta.get('updated')})")

    if prev is not None:
        added = [x for x in now if x not in prev["lines"]]
        removed = [x for x in prev["lines"] if x not in now]
        if added or removed:
            body = "\n".join([f"+ {x}" for x in added] + [f"− {x}" for x in removed])
            print("your classes changed:\n" + body)
            notify(f"Plan zmieniony ({meta.get('updated')})", body[:900], cfg)
            with (DATA_DIR / "changes.log").open("a", encoding="utf-8") as fh:
                fh.write(f"## {stamp} - aktualizacja {meta.get('updated')}\n{body}\n\n")
        elif prev.get("updated") != meta.get("updated"):
            print("PDF updated, your classes are the same")
        else:
            print("no changes")
    else:
        print(f"first run: remembering {len(now)} classes")
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    state.write_text(json.dumps({"updated": meta.get("updated"), "lines": now}, ensure_ascii=False, indent=1),
                     encoding="utf-8")

    cal_file = calendar_path(cfg, cfg_path, args.calendar)
    if not cal_file.exists():
        print(f"no calendar file {cal_file} - skipping .ics")
        return
    cal = load_calendar(cal_file)
    ics = build_ics(expand(mine, cal, cfg["upper_is"], cfg["drop"]), events, meta, cfg)
    out = Path(args.out or cfg["ics"]).expanduser()
    if out.exists() and out.read_text(encoding="utf-8", newline="") == ics:
        print(f".ics unchanged: {out}")
        return
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(ics, encoding="utf-8", newline="")
    print(f".ics written: {out}")
    if cfg.get("publish"):
        r = subprocess.run(cfg["publish"], shell=True, env={**os.environ, "PBPLAN_ICS": str(out)})
        print(f"publish: exit {r.returncode}")
        if r.returncode:
            notify("pbplan: publish failed", cfg["publish"], cfg)
            sys.exit(r.returncode)


# ------------------------------------------------------------------- main --
COMMANDS = ("show", "week", "ics", "sync", "drop", "init")


def main(argv=None):
    sys.stdout.reconfigure(line_buffering=True)      # keep order with the publish hook in the journal
    argv = list(sys.argv[1:] if argv is None else argv)
    cmd = argv.pop(0) if argv and argv[0] in COMMANDS else "show"

    ap = argparse.ArgumentParser(prog="pbplan.py", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("target", nargs="?", help="week: DATE or 'next'; drop: regex")
    ap.add_argument("--config", type=Path, help="config file (default ~/.config/pbplan/config.toml)")
    ap.add_argument("--ps", type=int, help="your Ps group (1-9)")
    ap.add_argument("--lang", help="regex for your language group(s), e.g. Smolarczyk")
    ap.add_argument("--hide", action="append", default=[], help="regex of classes to hide (repeatable)")
    ap.add_argument("--all", action="store_true", help="show: every class in the PDF")
    ap.add_argument("--json", action="store_true", help="show: print JSON")
    ap.add_argument("--calendar", help="semester calendar file")
    ap.add_argument("--out", help="ics/sync: output .ics path")
    ap.add_argument("--pdf", help="use a local PDF")
    ap.add_argument("--url", help="direct PDF URL (skip the index page)")
    ap.add_argument("--offline", action="store_true", help="use the last downloaded PDF")
    ap.add_argument("--from", dest="from_", help="drop: from this date on (YYYY-MM-DD)")
    ap.add_argument("--until", help="drop: up to this date")
    ap.add_argument("--on", action="append", default=[], help="drop: single date (repeatable)")
    ap.add_argument("--kind", help="drop: only W / Ps / P / Ćw")
    ap.add_argument("--note", help="drop: comment stored with the rule")
    args = ap.parse_args(argv)

    cfg, cfg_path = load_config(args.config)
    for k in ("ps", "lang"):
        if getattr(args, k) is not None:
            cfg[k] = getattr(args, k)
    cfg["hide"] = list(cfg["hide"]) + args.hide

    if cmd == "init":
        if cfg_path.exists():
            raise SystemExit(f"{cfg_path} already exists")
        cfg_path.parent.mkdir(parents=True, exist_ok=True)
        cfg_path.write_text(STARTER, encoding="utf-8")
        print(f"wrote {cfg_path}\nput the semester calendar next to it: {cfg_path.parent / 'semestr.toml'}")
        return

    if cmd == "drop":
        if not args.target:
            raise SystemExit("usage: pbplan.py drop REGEX [--from D] [--until D] [--on D] [--kind W]")
        re.compile(args.target)
        rule = {"match": args.target, "kind": args.kind, "from": args.from_, "until": args.until, "dates": args.on}
        cache = DATA_DIR / "plan.pdf"
        if cache.exists():
            _, events = parse(cache.read_bytes())
            hits = [e for e in select(events, ps=cfg["ps"], lang=cfg["lang"]) if rule_hits({**rule, "dates": [], "from": None, "until": None}, e, None)]
            if not hits:
                raise SystemExit(f"'{args.target}' matches none of your classes - nothing added")
            print("matches:\n" + "\n".join("  " + line_of(e) for e in hits))
        print(f"\nadded to {cfg_path}:\n" + append_drop(cfg_path, args.target, args.kind, args.from_,
                                                         args.until, args.on, args.note))
        return

    if cmd == "sync":
        do_sync(args, cfg, cfg_path)
        return

    data, _src = load_pdf(args, cfg)
    meta, events = parse(data)
    everything = args.all or cfg["ps"] is None
    today = dt.date.today()

    if cmd == "show":
        if everything:
            chosen, extra = select(events, hide=cfg["hide"]), "(all groups)"
        else:
            chosen = select(events, ps=cfg["ps"], lang=cfg["lang"], hide=cfg["hide"])
            chosen = [e for e in chosen if not any(rule_hits(r, e, today) for r in cfg["drop"])]
            extra = f"(Ps {cfg['ps']})"
        if args.json:
            json.dump({"meta": meta, "events": [asdict(e) for e in chosen]}, sys.stdout, ensure_ascii=False, indent=2)
            print()
        else:
            show_template(meta, chosen, extra, show_groups=everything, upper_is=cfg["upper_is"],
                          lang_hint=not cfg["lang"])
        return

    if cfg["ps"] is None:
        raise SystemExit("set ps in the config or pass --ps")
    cal = load_calendar(calendar_path(cfg, cfg_path, args.calendar))
    mine = select(events, ps=cfg["ps"], lang=cfg["lang"], hide=cfg["hide"])
    occs = expand(mine, cal, cfg["upper_is"], cfg["drop"])

    if cmd == "week":
        t = args.target
        d = today + dt.timedelta(days=7) if t == "next" else to_date(t) if t else today
        show_week(meta, occs, cal, d - dt.timedelta(days=d.weekday()), cfg["upper_is"])
    elif cmd == "ics":
        out = Path(args.out or cfg["ics"]).expanduser()
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(build_ics(occs, events, meta, cfg), encoding="utf-8", newline="")
        print(f"{len(occs)} events ({cal.first:%d.%m.%Y}–{cal.last:%d.%m.%Y}) -> {out}")


if __name__ == "__main__":
    main()

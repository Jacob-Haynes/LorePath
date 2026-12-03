#!/usr/bin/env python3
"""Zone, NPC and class lore from the Warcraft Wiki (issue #5).

The summaries LorePath shows at the top of a zone's page are written by hand in
tools/lore/zones.txt, those for notable NPCs in tools/lore/npcs.txt, and those
for each class (the Class page) in tools/lore/classes.txt, from one or more
wiki articles each. Around that:

  python3 tools/wiki_lore.py fetch [--report FILE]
      Refreshes tools/lore/wiki/: a snapshot of the text of every article a
      summary uses, and the list of WoW Forever's own articles (its zones,
      instances, subzones and lore). A snapshot only changes when the article's
      text does, so its diff is what changed on the wiki. Then prints (or
      writes to FILE, as Markdown) what needs a look: summaries whose articles
      have changed, and Forever articles that are new or that no summary uses.
      The weekly workflow (.github/workflows/sync-wiki-lore.yml) runs this and
      opens a PR with the snapshots and that report.

  python3 tools/wiki_lore.py status
      The same report from the committed snapshots, without fetching.

  python3 tools/wiki_lore.py snapshot <title>...
      Fetches just these articles' snapshots, to write a new summary from (a
      full fetch reads every source). Prints each one's revision, for its
      "source:" line, and its quest or NPC ID.

  python3 tools/wiki_lore.py build
      Writes Data/Lore.lua from tools/lore/zones.txt, Data/NPCLore.lua from
      tools/lore/npcs.txt and Data/ClassLore.lua from tools/lore/classes.txt.
      Entries with no text yet are left out. The text records the NPCs with
      lore it mentions (people), for links in game.

The Warcraft Wiki's text is CC BY-SA 4.0, and so are summaries made from it:
Data/Lore.lua, Data/NPCLore.lua and Data/ClassLore.lua say so in their headers, and
Data/WarcraftWiki-LICENSE.txt has the notice. LorePath's code stays MIT.

zones.txt format: an entry starts with "== <map ID> <name>" (the name is for
people), then one "source: <article title> @ <revision>" line for each article
the summary was written from (the revision it was written from; leave it empty
until there's text), then a blank line and the summary. Paragraphs are
separated by blank lines. Lines starting with "#" are comments.

Chapters: after the premise (which is setting only, so it spoils nothing), an
entry can have chapters, each shown in game only once the character has
finished its quest. A chapter starts with "after <quest ID> <quest name>" (the
name is for people), then its own "source:" lines and its text, as for an
entry. Every chapter's quest must be in Data/Quests.lua; when one of its
sources is the quest's own wiki article, fetch and status check that the
article's quest ID is the chapter's.

npcs.txt format: the same, but an entry starts with "== <NPC ID>[,<NPC ID>...]
<name>" (one person can have several IDs, such as a version for each faction),
and its header can also have a "title: <title>" line ("Warchief of the Horde")
and "alias: <name>" lines, for other names the lore calls them by ("Bolvar").
The name and aliases are how zone and NPC text is matched to them. When an
entry's source is the NPC's own article, fetch and status check that the
article's NPC ID is one of the entry's. A figure players never meet (Gul'dan,
Anduin Lothar) has a negative ID of its own, so the people who talk about them
can link to them. An NPC entry's articles keep more than their opening: their
story sections up to the end of vanilla (part: story), to write from.

classes.txt format: zones.txt's, with the class ID in place of the map ID
("== 2 Paladin": 1 Warrior, 2 Paladin, 3 Hunter, 4 Rogue, 5 Priest, 7 Shaman,
8 Mage, 9 Warlock, 11 Druid). The Class page shows the player's own class's
entry, and its chapters follow the class's quest chains. Its summary's
articles keep their story too, like an NPC's.
"""

import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ZONES = os.path.join(ROOT, "tools", "lore", "zones.txt")
NPCS = os.path.join(ROOT, "tools", "lore", "npcs.txt")
CLASSES = os.path.join(ROOT, "tools", "lore", "classes.txt")
SNAPSHOTS = os.path.join(ROOT, "tools", "lore", "wiki")
FOREVER_LIST = os.path.join(SNAPSHOTS, "_forever-articles.txt")
OUT = os.path.join(ROOT, "Data", "Lore.lua")
NPC_OUT = os.path.join(ROOT, "Data", "NPCLore.lua")
CLASS_OUT = os.path.join(ROOT, "Data", "ClassLore.lua")
# The classes of the time, by class ID, for classes.txt.
CLASS_NAMES = {1: "Warrior", 2: "Paladin", 3: "Hunter", 4: "Rogue", 5: "Priest", 7: "Shaman",
               8: "Mage", 9: "Warlock", 11: "Druid"}
QUESTS = os.path.join(ROOT, "Data", "Quests.lua")

WIKI = "https://warcraft.wiki.gg"
API = WIKI + "/api.php"
# The wiki asks scripts to say who they are; requests are batched and spaced out.
USER_AGENT = "LorePath-lore-fetch/1.0 (+https://github.com/Jacob-Haynes/LorePath)"
BATCH = 20  # the most titles TextExtracts and categories take per request
PAUSE = 2.0  # seconds between requests

# WoW Forever's own articles, watched for new ones. (Not "Forever quests":
# there are over a thousand; a quest article is used when a summary needs it.)
FOREVER_CATEGORIES = ["Forever zones", "Forever instances", "Forever subzones", "Forever lore articles"]


# ---------------------------------------------------------------------------
# zones.txt
# ---------------------------------------------------------------------------

AFTER = re.compile(r"^after (\d+)(?: (.*))?$")


def _paragraphs(body):
    paragraphs, current = [], []
    for line in body:
        if line.strip():
            current.append(line.strip())
        elif current:
            paragraphs.append(" ".join(current))
            current = []
    if current:
        paragraphs.append(" ".join(current))
    return "\n\n".join(paragraphs)


def _check_sources(part, label, where="zones.txt"):
    if not part["sources"]:
        raise SystemExit(f"{where}: {label} has no source")
    if part["text"] and any(rev is None for _, rev in part["sources"]):
        raise SystemExit(f"{where}: {label} has text but a source with no revision")


def parse_zones(text):
    """Entries in file order: {id, name, sources: [(title, revision or None)], text,
    chapters: [{after, name, sources, text}]}."""
    return _parse(text, "zones.txt")


def parse_npcs(text):
    """npcs.txt entries, as parse_zones's plus ids (every NPC ID the person has;
    id is the first), title (or "") and aliases (other names the lore uses)."""
    return _parse(text, "npcs.txt")


def _parse(text, where):
    npc = where == "npcs.txt"
    what = "NPC ID" if npc else "class ID" if where == "classes.txt" else "map ID"
    entries, entry, part, body = [], None, None, []
    in_header = False

    def finish_part():
        if part is not None:
            part["text"] = _paragraphs(body)

    for number, line in enumerate(text.splitlines(), 1):
        if line.startswith("#"):
            continue
        if line.startswith("== "):
            finish_part()
            parts = line[3:].split(None, 1)
            try:
                # npcs.txt: one person can have several NPC IDs ("== 4949,23456 Thrall").
                ids = [int(i) for i in parts[0].split(",")] if npc else [int(parts[0])]
            except (IndexError, ValueError):
                raise SystemExit(f"{where} line {number}: expected '== <{what}> <name>'")
            entry = {"id": ids[0], "name": parts[1].strip() if len(parts) > 1 else "", "sources": [], "chapters": []}
            if npc:
                entry.update(ids=ids, title="", aliases=[])
            entries.append(entry)
            part, body, in_header = entry, [], True
            continue
        if entry is None:
            if line.strip():
                raise SystemExit(f"{where} line {number}: text before the first entry")
            continue
        after = AFTER.match(line)
        if after:
            finish_part()
            part = {"after": int(after.group(1)), "name": (after.group(2) or "").strip(), "sources": []}
            entry["chapters"].append(part)
            body, in_header = [], True
            continue
        if in_header and npc and part is entry and (line.startswith("title:") or line.startswith("alias:")):
            key, value = line.split(":", 1)
            value = value.strip()
            if not value:
                raise SystemExit(f"{where} line {number}: '{key}:' needs a value")
            if key == "title":
                entry["title"] = value
            else:
                entry["aliases"].append(value)
        elif in_header and line.startswith("source:"):
            value = line.split(":", 1)[1]
            title, _, revision = value.partition("@")
            title, revision = title.strip(), revision.strip()
            if not title:
                raise SystemExit(f"{where} line {number}: a source needs an article title")
            if revision and not revision.isdigit():
                raise SystemExit(f"{where} line {number}: '{revision}' isn't a revision number")
            part["sources"].append((title, int(revision) if revision else None))
        else:
            in_header = False
            body.append(line)
    finish_part()

    noun = "NPC" if npc else "class" if where == "classes.txt" else "map"
    seen = set()
    for e in entries:
        for i in e.get("ids", [e["id"]]):
            if i in seen:
                raise SystemExit(f"{where}: {noun} {i} has two entries")
            seen.add(i)
        if npc and not e["name"]:
            raise SystemExit(f"{where}: NPC {e['id']} needs a name")
        _check_sources(e, f"{noun} {e['id']} ({e['name']})", where)
        quests = set()
        for c in e["chapters"]:
            label = f"{noun} {e['id']} ({e['name']}), the chapter after quest {c['after']}"
            _check_sources(c, label, where)
            if c["after"] in quests:
                raise SystemExit(f"{where}: {noun} {e['id']} ({e['name']}) has two chapters after quest {c['after']}")
            quests.add(c["after"])
            if c["text"] and not e["text"]:
                raise SystemExit(f"{where}: {label} has text but the {'NPC' if npc else 'zone'} has no summary to go under")
    return entries


def all_sources(entries):
    """Every (title, revision, entry, chapter or None) a summary or chapter names."""
    for e in entries:
        for title, revision in e["sources"]:
            yield title, revision, e, None
        for c in e["chapters"]:
            for title, revision in c["sources"]:
                yield title, revision, e, c


def quest_ids():
    """The quest IDs in LorePath's data (Data/Quests.lua's ns.Quests)."""
    with open(QUESTS, encoding="utf-8") as f:
        text = f.read()
    start = text.index("ns.Quests = {")
    end = text.index("\n}", start)
    return {int(q) for q in re.findall(r"^\[(\d+)\]=\{", text[start:end], re.M)}


def unknown_chapters(entries, quests):
    """(entry, chapter) for each chapter whose quest isn't in LorePath's data."""
    return [(e, c) for e in entries for c in e["chapters"] if c["after"] not in quests]


def read_zones():
    with open(ZONES, encoding="utf-8") as f:
        return parse_zones(f.read())


def read_npcs():
    try:
        with open(NPCS, encoding="utf-8") as f:
            return parse_npcs(f.read())
    except FileNotFoundError:
        return []


def read_classes():
    """classes.txt's entries, each marked "class" (they have sources and chapters
    like a zone's, but are no map)."""
    try:
        with open(CLASSES, encoding="utf-8") as f:
            entries = _parse(f.read(), "classes.txt")
    except FileNotFoundError:
        return []
    for e in entries:
        if e["id"] not in CLASS_NAMES:
            raise SystemExit(f"classes.txt: {e['id']} isn't a class ID ({', '.join(map(str, CLASS_NAMES))})")
        e["class"] = True
    return entries


def read_all():
    """zones.txt's entries, npcs.txt's, then classes.txt's: everything with sources."""
    return read_zones() + read_npcs() + read_classes()


def find_people(text, npcs, skip=()):
    """[(NPC ID, the words matched)] for each NPC entry the text mentions, by its
    name or an alias as whole words, in order of first mention. A longer name
    wins where two overlap ("Warchief Thrall" over "Thrall"), and an entry in
    `skip` (an NPC's own text) isn't matched. A possessive counts ("Thrall's")."""
    found = []
    for e in npcs:
        if e["id"] in skip or not e["text"]:
            continue
        for name in [e["name"]] + e["aliases"]:
            for m in re.finditer(r"(?<![\w'])" + re.escape(name) + r"(?=$|[^\w']|'s\b)", text):
                found.append((m.start(), m.end(), e["id"], m.group(0)))
    found.sort(key=lambda f: (f[0], -(f[1] - f[0])))
    taken, people, seen = [], [], set()
    for start, end, npc_id, words in found:
        if any(start < t_end and end > t_start for t_start, t_end in taken):
            continue
        taken.append((start, end))
        if npc_id not in seen:
            seen.add(npc_id)
            people.append((npc_id, words))
    return people


def lua_string(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def _people_lua(text, npcs, skip=()):
    people = find_people(text, npcs, skip)
    return ",people={" + ",".join(f"{{{i},{lua_string(w)}}}" for i, w in people) + "}" if people else ""


def render_lua(entries, npcs=(), table="ZoneLore", source="zones.txt", what="Zone"):
    lines = [
        f"-- Generated by tools/wiki_lore.py from tools/lore/{source}. Do not edit by hand.",
        f"-- {what} lore summarised from the Warcraft Wiki (https://warcraft.wiki.gg), whose text is",
        "-- CC BY-SA 4.0; these summaries are under the same licence (see Data/WarcraftWiki-LICENSE.txt).",
        "-- Each entry names the articles it was summarised from; a chapter is shown once its quest",
        "-- (after) is done.",
        "local _, ns = ...",
        f"ns.{table} = {{",
    ]
    def articles(part):
        return "{" + ",".join(lua_string(title) for title, _ in part["sources"]) + "}"

    for e in sorted((e for e in entries if e["text"]), key=lambda e: e["id"]):
        chapters = [c for c in e["chapters"] if c["text"]]
        line = f"[{e['id']}]={{articles={articles(e)},text={lua_string(e['text'])}" + _people_lua(e["text"], npcs)
        if chapters:
            line += ",chapters={" + ",".join(
                f"{{after={c['after']},articles={articles(c)},text={lua_string(c['text'])}"
                + _people_lua(c["text"], npcs) + "}" for c in chapters) + "}"
        lines.append(line + "},")
    lines.append("}")
    return "\n".join(lines) + "\n"


def render_npc_lua(npcs):
    """Data/NPCLore.lua: each NPC with text, keyed by its first ID (ids lists the
    rest), with the people its own text mentions."""
    lines = [
        "-- Generated by tools/wiki_lore.py from tools/lore/npcs.txt. Do not edit by hand.",
        "-- NPC lore summarised from the Warcraft Wiki (https://warcraft.wiki.gg), whose text is",
        "-- CC BY-SA 4.0; these summaries are under the same licence (see Data/WarcraftWiki-LICENSE.txt).",
        "-- Each entry names the articles it was summarised from; a chapter is shown once its quest",
        "-- (after) is done.",
        "local _, ns = ...",
        "ns.NPCLore = {",
    ]

    def articles(part):
        return "{" + ",".join(lua_string(title) for title, _ in part["sources"]) + "}"

    for e in sorted((e for e in npcs if e["text"]), key=lambda e: e["id"]):
        chapters = [c for c in e["chapters"] if c["text"]]
        line = (f"[{e['id']}]={{name={lua_string(e['name'])}"
                + (f",title={lua_string(e['title'])}" if e["title"] else "")
                + (",ids={" + ",".join(str(i) for i in e["ids"]) + "}" if len(e["ids"]) > 1 else "")
                + f",articles={articles(e)},text={lua_string(e['text'])}" + _people_lua(e["text"], npcs, {e["id"]}))
        if chapters:
            line += ",chapters={" + ",".join(
                f"{{after={c['after']},articles={articles(c)},text={lua_string(c['text'])}"
                + _people_lua(c["text"], npcs, {e["id"]}) + "}" for c in chapters) + "}"
        lines.append(line + "},")
    lines.append("}")
    return "\n".join(lines) + "\n"


def build():
    entries, npcs, classes = read_zones(), read_npcs(), read_classes()
    unknown = unknown_chapters(entries + npcs + classes, quest_ids())
    if unknown:
        raise SystemExit("These chapters' quests aren't in Data/Quests.lua: " + ", ".join(
            f"{c['after']} {c['name']} ({e['name']})" for e, c in unknown))
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(render_lua(entries, npcs))
    written = sum(1 for e in entries if e["text"])
    chapters = sum(1 for e in entries if e["text"] for c in e["chapters"] if c["text"])
    print(f"Wrote {OUT}: {written} of {len(entries)} zones have lore, with {chapters} chapters.")
    with open(NPC_OUT, "w", encoding="utf-8") as f:
        f.write(render_npc_lua(npcs))
    written = sum(1 for e in npcs if e["text"])
    chapters = sum(1 for e in npcs if e["text"] for c in e["chapters"] if c["text"])
    print(f"Wrote {NPC_OUT}: {written} of {len(npcs)} NPCs have lore, with {chapters} chapters.")
    with open(CLASS_OUT, "w", encoding="utf-8") as f:
        f.write(render_lua(classes, npcs, "ClassLore", "classes.txt", "Class"))
    written = sum(1 for e in classes if e["text"])
    chapters = sum(1 for e in classes if e["text"] for c in e["chapters"] if c["text"])
    print(f"Wrote {CLASS_OUT}: {written} of {len(CLASS_NAMES)} classes have lore, with {chapters} chapters.")


# ---------------------------------------------------------------------------
# Snapshots (tools/lore/wiki/)
# ---------------------------------------------------------------------------

def snapshot_path(title):
    return os.path.join(SNAPSHOTS, re.sub(r"[^A-Za-z0-9]+", "_", title).strip("_") + ".txt")


def article_url(title):
    return f"{WIKI}/wiki/{urllib.parse.quote(title.replace(' ', '_'))}"


def render_snapshot(title, revision, part, text, quest=None, npc=None):
    box_lines = (f"quest: {quest}\n" if quest else "") + (f"npc: {npc}\n" if npc else "")
    return (f"title: {title}\nrevision: {revision}\npart: {part}\n{box_lines}url: {article_url(title)}\n\n"
            f"{text.strip()}\n")


def read_snapshot(title):
    """{title, revision, part, quest, npc, text}, or None if there's no snapshot.
    quest is the quest ID in a quest article's Questbox, npc the NPC ID in an NPC
    article's Npcbox (None for other articles)."""
    try:
        with open(snapshot_path(title), encoding="utf-8") as f:
            content = f.read()
    except FileNotFoundError:
        return None
    head, _, text = content.partition("\n\n")
    fields = dict(line.split(": ", 1) for line in head.splitlines() if ": " in line)
    return {"title": fields.get("title", title), "revision": int(fields.get("revision", 0)),
            "part": fields.get("part", ""), "quest": int(fields["quest"]) if fields.get("quest") else None,
            "npc": int(fields["npc"]) if fields.get("npc") else None, "text": text.strip()}


def read_forever_list():
    """{category: [titles]} from the committed list."""
    lists = {}
    try:
        with open(FOREVER_LIST, encoding="utf-8") as f:
            for line in f:
                if line.startswith("#") or ": " not in line:
                    continue
                category, title = line.rstrip("\n").split(": ", 1)
                lists.setdefault(category, []).append(title)
    except FileNotFoundError:
        pass
    return lists


def render_forever_list(lists):
    lines = ["# WoW Forever's own articles on the Warcraft Wiki, by category. Written by",
             "# tools/wiki_lore.py fetch; a new line here is a new Forever article."]
    for category in FOREVER_CATEGORIES:
        for title in sorted(lists.get(category, [])):
            lines.append(f"{category}: {title}")
    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------------------
# The wiki
# ---------------------------------------------------------------------------

_last_request = [0.0]


def api_get(params):
    wait = _last_request[0] + PAUSE - time.time()
    if wait > 0:
        time.sleep(wait)
    params = dict(params, format="json", formatversion="2")
    url = API + "?" + urllib.parse.urlencode(params)
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                _last_request[0] = time.time()
                return json.load(response)
        except urllib.error.HTTPError as err:
            if err.code not in (429, 503) or attempt == 3:
                raise
            delay = int(err.headers.get("Retry-After") or 30)
            print(f"  the wiki asked us to wait {delay}s", file=sys.stderr)
            time.sleep(delay)


def fetch_category(category):
    titles, params = [], {"action": "query", "list": "categorymembers", "cmtitle": "Category:" + category,
                          "cmnamespace": 0, "cmlimit": 500}
    while True:
        data = api_get(params)
        titles += [m["title"] for m in data["query"]["categorymembers"]]
        if "continue" not in data:
            return titles
        params.update(data["continue"])


# An NPC article's story sections (its intro is always kept), and the headings
# that start what came after vanilla: a biography runs in order, so the rest of
# a section from one of those on is left out.
STORY_SECTIONS = {"history", "biography", "background", "lore", "personality", "appearance",
                  "description", "adventure guide", "dungeon journal",
                  # WoW Forever's own telling, which LorePath follows.
                  "forever", "in forever", "world of warcraft: forever"}
LATER = re.compile(r"Burning Crusade|Wrath of the Lich King|Cataclysm|Shattering|Mists of Pandaria|"
                   r"Warlords of Draenor|Legion|Battle for Azeroth|Shadowlands|Dragonflight|War Within|"
                   r"Midnight|Classic", re.I)
STORY_LIMIT = 40000
HEADING = re.compile(r"^(=+) (.*?) =+$")


def story_part(text):
    """An NPC article's opening and its story up to the end of vanilla: the
    sections in STORY_SECTIONS, each up to its first subsection about a later
    expansion. A big figure's whole article runs through every expansion."""
    blocks, keep, later = [], True, False  # blocks: [heading level or 0, lines]
    for line in text.splitlines():
        heading = HEADING.match(line)
        if heading:
            level, name = len(heading.group(1)), heading.group(2).strip()
            if level == 2:
                keep, later = name.lower() in STORY_SECTIONS, False
            elif LATER.search(name):
                later = True
            if keep and not later:
                blocks.append([level, [line]])
            continue
        if keep and not later:
            if not blocks:
                blocks.append([0, []])
            blocks[-1][1].append(line)
    # Leave out headings with nothing under them, their own text or a subsection's.
    out = []
    for i, (level, lines) in enumerate(blocks):
        has_text = any(l.strip() for l in lines[1 if level else 0:])
        has_sub = i + 1 < len(blocks) and blocks[i + 1][0] > level
        if not level or has_text or has_sub:
            out.append("\n".join(lines).strip())
    text = "\n\n".join(t for t in out if t)
    text = re.sub(r"\n{3,}", "\n\n", text)
    if len(text) > STORY_LIMIT:
        text = text[:text.rfind("\n\n", 0, STORY_LIMIT)]
    return text


def fetch_pages(titles, whole, story=frozenset()):
    """{asked title: {title, revision, part, text}} for the titles that exist. An
    article in `whole` (WoW Forever's own, which are short, and quest articles,
    whose story is past their first heading) is kept whole, and so is one with no
    opening section; one in `story` (an NPC's) keeps its Classic-era story
    (story_part); for the rest, the opening section."""
    pages = {}
    for start in range(0, len(titles), BATCH):
        batch = titles[start:start + BATCH]
        data = api_get({"action": "query", "prop": "revisions|extracts", "rvprop": "ids", "redirects": 1,
                        "exintro": 1, "explaintext": 1, "exlimit": BATCH, "titles": "|".join(batch)})
        query = data.get("query", {})
        renamed = {}
        for step in query.get("normalized", []) + query.get("redirects", []):
            renamed[step["from"]] = step["to"]
        found = {p["title"]: p for p in query.get("pages", []) if not p.get("missing")}
        for asked in batch:
            title = asked
            while title in renamed:
                title = renamed[title]
            page = found.get(title)
            if page:
                pages[asked] = {"title": title, "revision": page["revisions"][0]["revid"],
                                "part": "intro", "text": page.get("extract", "")}
    for asked, page in pages.items():
        is_whole = page["title"] in whole or asked in whole or not page["text"].strip()
        is_story = not is_whole and (page["title"] in story or asked in story)
        if is_whole or is_story:
            # TextExtracts gives a whole article only one at a time.
            data = api_get({"action": "query", "prop": "extracts", "explaintext": 1, "titles": page["title"]})
            text = data["query"]["pages"][0].get("extract", "")
            if is_story:
                page["text"], page["part"] = story_part(text) or page["text"], "story"
            else:
                page["text"], page["part"] = text, "whole"
    return pages


def questbox_id(wikitext):
    """The quest ID in an article's Questbox (its "| id =" field), or None. The
    box may hold nested templates and multi-line lists ({{level|...}},
    {{plainlist|...}}), so it's found by matching braces, not by a pattern."""
    return _infobox_id(wikitext, "Questbox")


def npcbox_id(wikitext):
    """The NPC ID in an article's Npcbox (its "| id =" field), or None."""
    return _infobox_id(wikitext, "Npcbox")


def _infobox_id(wikitext, box_name):
    start = re.search(r"\{\{\s*" + box_name + r"\b", wikitext, re.I)
    if not start:
        return None
    depth, i = 0, start.start()
    while i < len(wikitext) - 1:
        pair = wikitext[i:i + 2]
        if pair == "{{":
            depth += 1
            i += 2
        elif pair == "}}":
            depth -= 1
            i += 2
            if depth == 0:
                break
        else:
            i += 1
    box = wikitext[start.start():i]
    # Only the box's own fields: drop nested templates first.
    while True:
        flat = re.sub(r"\{\{(?:(?!\{\{)[\s\S])*?\}\}", "", box[2:-2])
        if flat == box[2:-2]:
            break
        box = "{{" + flat + "}}"
    match = re.search(r"\|\s*id\s*=\s*(\d+)", box)
    return int(match.group(1)) if match else None


def fetch_quest_ids(titles):
    """{asked title: quest ID} for the titles that are quest articles (a Questbox
    with an id). TextExtracts drops the infobox, so this reads the wikitext."""
    return {t: ids["quest"] for t, ids in fetch_box_ids(titles).items() if ids["quest"]}


def fetch_box_ids(titles):
    """{asked title: {"quest": ID or None, "npc": ID or None}} from each article's
    Questbox and Npcbox, for the titles that have either."""
    ids = {}
    for start in range(0, len(titles), BATCH):
        batch = titles[start:start + BATCH]
        data = api_get({"action": "query", "prop": "revisions", "rvprop": "content", "rvslots": "main",
                        "redirects": 1, "titles": "|".join(batch)})
        query = data.get("query", {})
        renamed = {}
        for step in query.get("normalized", []) + query.get("redirects", []):
            renamed[step["from"]] = step["to"]
        found = {p["title"]: p for p in query.get("pages", []) if not p.get("missing")}
        for asked in batch:
            title = asked
            while title in renamed:
                title = renamed[title]
            page = found.get(title)
            if not page or not page.get("revisions"):
                continue
            wikitext = page["revisions"][0]["slots"]["main"].get("content", "")
            quest, npc = questbox_id(wikitext), npcbox_id(wikitext)
            if quest or npc:
                ids[asked] = {"quest": quest, "npc": npc}
    return ids


# ---------------------------------------------------------------------------
# The report
# ---------------------------------------------------------------------------

def lore_pages():
    """LorePath's zone, dungeon and raid pages (map IDs) from its quest data."""
    with open(QUESTS, encoding="utf-8") as f:
        return {int(z) for z in re.findall(r"\bz=(-?\d+)", f.read())}


def chapter_problems(entries, quests):
    """(entry, chapter, what's wrong) for chapters whose quest isn't in LorePath's
    data, or whose quest-article sources are all about another quest (an article
    named after the chapter's quest counts as its own, renumbered by the wiki)."""
    problems = []
    for e, c in unknown_chapters(entries, quests):
        problems.append((e, c, "isn't in LorePath's quest data"))
    for e in entries:
        for c in e["chapters"]:
            ids = {}
            for title, _ in c["sources"]:
                snap = read_snapshot(title)
                if snap and snap["quest"]:
                    ids[title] = snap["quest"]
            # The wiki often has only the Cataclysm page for an original quest,
            # renumbered: an article with the quest's own name counts as its own.
            named = {re.sub(r"\s*\([^)]*\)$", "", t).lower() for t in ids} & {c["name"].lower()}
            if ids and c["after"] not in ids.values() and not named:
                articles = ", ".join(f"[{t}]({article_url(t)}) is quest {q}" for t, q in ids.items())
                problems.append((e, c, f"doesn't match its quest article: {articles}"))
    return problems


def npc_problems(entries):
    """(entry, what's wrong) for NPC entries whose NPC-article sources are all
    about someone else (an article named after the NPC counts as theirs). Only
    an Npcbox with its own id field says whose it is: a major figure's box has
    none, their IDs being listed per expansion further down."""
    problems = []
    for e in entries:
        if "ids" not in e:
            continue
        ids = {}
        for title, _ in e["sources"]:
            snap = read_snapshot(title)
            if snap and snap["npc"]:
                ids[title] = snap["npc"]
        names = {n.lower() for n in [e["name"]] + e["aliases"]}
        named = {re.sub(r"\s*\([^)]*\)$", "", t).lower() for t in ids} & names
        if ids and not set(e["ids"]) & set(ids.values()) and not named:
            articles = ", ".join(f"[{t}]({article_url(t)}) is NPC {n}" for t, n in ids.items())
            problems.append((e, f"doesn't match its NPC article: {articles}"))
    return problems


def report(entries, forever_lists, new_forever=None, missing=(), quests=None):
    """Markdown: what needs a look, from the committed (or just fetched) snapshots."""
    out = []
    stale, seen = [], set()
    for title, revision, e, c in all_sources(entries):
        if not (c or e)["text"] or not e["text"]:
            continue
        snap = read_snapshot(title)
        if snap and snap["revision"] != revision and (e["id"], title, revision) not in seen:
            seen.add((e["id"], title, revision))
            stale.append((e, title, revision, snap["revision"]))
    out.append("### Summaries to update")
    if stale:
        out.append("Their articles' text has changed since they were written. Update the summary in "
                   "`tools/lore/zones.txt` (zones), `tools/lore/npcs.txt` (NPCs) or `tools/lore/classes.txt` (classes), set the source's revision "
                   "to the new one, and run `python3 tools/wiki_lore.py build`.")
        out.append("")
        for e, title, old, new in stale:
            out.append(f"- **{e['name']}** ({e['id']}): [{title}]({article_url(title)}), "
                       f"[what changed]({WIKI}/index.php?diff={new}&oldid={old}) (revision {old} to {new})")
    else:
        out.append("None: every summary was written from its articles' current text.")
    out.append("")

    problems = chapter_problems(entries, quest_ids() if quests is None else quests)
    if problems:
        out.append("### Chapters to check")
        out.append("A chapter is shown once its `after` quest is done, so that quest must be the one its story "
                   "comes from, and one LorePath knows. Fix the quest ID in `tools/lore/zones.txt` or "
                   "`tools/lore/npcs.txt` (or the source).")
        out.append("")
        for e, c, why in problems:
            out.append(f"- **{e['name']}** ({e['id']}): the chapter after {c['after']} {c['name']} {why}")
        out.append("")

    people = npc_problems(entries)
    if people:
        out.append("### NPCs to check")
        out.append("An NPC entry's article should be about that NPC. Fix the NPC ID in `tools/lore/npcs.txt` "
                   "(or the source).")
        out.append("")
        for e, why in people:
            out.append(f"- **{e['name']}** ({e['id']}) {why}")
        out.append("")

    if missing:
        out.append("### Sources that weren't found")
        out.append("Renamed or deleted on the wiki? Fix the title in `tools/lore/zones.txt` or `tools/lore/npcs.txt`.")
        out.append("")
        out += [f"- {title}" for title in missing]
        out.append("")

    used = {title for title, _, _, _ in all_sources(entries)}
    if new_forever:
        out.append("### New Forever articles")
        out.append("New on the wiki since the last check. Worth a summary, or a line in one?")
        out.append("")
        for category, title in new_forever:
            out.append(f"- [{title}]({article_url(title)}) ({category})")
        out.append("")

    unused = [(c, t) for c in FOREVER_CATEGORIES for t in sorted(forever_lists.get(c, [])) if t not in used]
    if unused:
        out.append("<details><summary>" + f"{len(unused)} Forever articles no summary uses yet" + "</summary>")
        out.append("")
        for category, title in unused:
            out.append(f"- [{title}]({article_url(title)}) ({category})")
        out.append("")
        out.append("</details>")
        out.append("")

    pages = lore_pages()
    with_text = {e["id"] for e in entries if e["text"] and "ids" not in e and "class" not in e}
    out.append(f"{len(pages & with_text)} of LorePath's {len(pages)} zone, dungeon and raid pages have a summary.")
    npcs = [e for e in entries if "ids" in e and e["text"]]
    if npcs:
        out.append(f"{len(npcs)} NPCs have lore.")
    classes = {e["id"] for e in entries if "class" in e and e["text"]}
    out.append(f"{len(classes)} of {len(CLASS_NAMES)} classes have lore"
               + (f" (missing: {', '.join(CLASS_NAMES[c] for c in CLASS_NAMES if c not in classes)})."
                  if len(classes) < len(CLASS_NAMES) else "."))
    return "\n".join(out) + "\n", stale


def fetch(report_file):
    entries = read_all()
    os.makedirs(SNAPSHOTS, exist_ok=True)

    old_lists = read_forever_list()
    lists = {category: fetch_category(category) for category in FOREVER_CATEGORIES}
    with open(FOREVER_LIST, "w", encoding="utf-8") as f:
        f.write(render_forever_list(lists))
    old_titles = {t for titles in old_lists.values() for t in titles}
    new_forever = [] if not old_lists else [
        (c, t) for c in FOREVER_CATEGORIES for t in sorted(lists[c]) if t not in old_titles]
    forever = {t for titles in lists.values() for t in titles}

    titles = sorted({title for title, _, _, _ in all_sources(entries)})
    pages, changed = snapshot_titles(titles, entries, forever)
    missing = [t for t in titles if t not in pages]

    text, stale = report(entries, lists, new_forever, missing)
    print(f"Fetched {len(pages)} articles ({changed} changed) and {len(forever)} Forever article titles.",
          file=sys.stderr)
    if report_file:
        with open(report_file, "w", encoding="utf-8") as f:
            f.write(text)
    else:
        print(text)


def snapshot_titles(titles, entries, forever=frozenset()):
    """Fetch these titles and write their snapshots: ({title: page} found, how many
    changed). Kept whole: Forever articles and quest articles (their story is under
    Objectives and Description). An NPC's article keeps its story up to the end of
    vanilla (story_part); others keep their opening section."""
    forever = set(forever) | {t for t in titles if "(Forever)" in t}
    forever |= set(fetch_forever_members(titles))
    # Chapters' and NPCs' sources: which are quest or NPC articles, and whose.
    cited = {title for title, _, _, _ in all_sources(entries)}
    # A title nothing cites yet (fetched with `snapshot` to write a new NPC entry
    # from) is checked too: a quest article is kept whole, the rest keep their story.
    new = set(titles) - cited
    boxed = sorted(({title for title, _, e, c in all_sources(entries) if c or "ids" in e} | new) & set(titles))
    box_of = fetch_box_ids(boxed)
    quests = {t for t, ids in box_of.items() if ids["quest"]}
    # NPC entries' articles keep their story, except an article a zone also cites
    # (kept as its opening for the zone) that isn't about the NPC themselves.
    zone_cited = {title for title, _, e, _ in all_sources(entries) if "ids" not in e and "class" not in e}
    story = {title for title, _, e, c in all_sources(entries) if not c and "ids" in e
             and (title not in zone_cited or title in {e["name"]} | set(e["aliases"]))}
    # A class summary's articles (the class's own, its orders') keep their story too.
    story |= {title for title, _, e, c in all_sources(entries) if not c and "class" in e
              and title not in zone_cited}
    # Except a class's "<Class> races" article and the WoW Forever article, kept
    # whole: they say which races can be the class (Forsaken paladins), in a
    # section per race or a table, not a story section.
    races = {title for title, _, e, _ in all_sources(entries) if "class" in e
             and (title.endswith(" races") or title == "World of Warcraft: Forever")}
    story = (story | new) - quests - races
    pages = fetch_pages(titles, forever | quests | races, story)
    changed = 0
    for title in titles:
        page = pages.get(title)
        if not page:
            continue
        old = read_snapshot(title)
        ids = box_of.get(title, {})
        quest, npc = ids.get("quest"), ids.get("npc")
        # Keep the snapshot (and its revision) unless the text itself changed,
        # so edits elsewhere in a long article don't show up as changes.
        if old and old["text"] == page["text"].strip() and old["part"] == page["part"]:
            if old["quest"] != quest or old["npc"] != npc:
                with open(snapshot_path(title), "w", encoding="utf-8") as f:
                    f.write(render_snapshot(title, old["revision"], old["part"], old["text"], quest, npc))
            continue
        with open(snapshot_path(title), "w", encoding="utf-8") as f:
            f.write(render_snapshot(title, page["revision"], page["part"], page["text"], quest, npc))
        changed += 1
    return pages, changed


def snapshot(titles):
    """Fetch just these articles' snapshots, to write a new summary from: a full
    fetch reads every source, which takes a while."""
    os.makedirs(SNAPSHOTS, exist_ok=True)
    pages, changed = snapshot_titles(sorted(set(titles)), read_all())
    for title in sorted(set(titles)):
        page = pages.get(title)
        snap = read_snapshot(title)
        if not page or not snap:
            print(f"{title}: not found on the wiki")
            continue
        boxes = "".join(f", {k} {snap[k]}" for k in ("quest", "npc") if snap[k])
        print(f"{title}: revision {snap['revision']} ({snap['part']}{boxes}) in {os.path.relpath(snapshot_path(title), ROOT)}")


def fetch_forever_members(titles):
    """Which of these titles are in any "Forever ..." category (quests, NPCs too)."""
    members = []
    for start in range(0, len(titles), BATCH):
        batch = titles[start:start + BATCH]
        data = api_get({"action": "query", "prop": "categories", "cllimit": "max", "redirects": 1,
                        "titles": "|".join(batch)})
        for page in data.get("query", {}).get("pages", []):
            if any(c["title"].startswith("Category:Forever ") for c in page.get("categories", [])):
                members.append(page["title"])
    return members


def status():
    text, _ = report(read_all(), read_forever_list())
    print(text)


def main(argv):
    args = argv[1:]
    if args == ["build"]:
        build()
    elif args == ["status"]:
        status()
    elif args[:1] == ["fetch"] and (len(args) == 1 or (len(args) == 3 and args[1] == "--report")):
        fetch(args[2] if len(args) == 3 else None)
    elif args[:1] == ["snapshot"] and len(args) > 1:
        snapshot(args[1:])
    else:
        print(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

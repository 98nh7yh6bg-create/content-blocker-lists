"""Keeps a bad list from reaching anyone, without holding up the others.

A list looks wrong when:

- it lost more than 20% of its rules since the last published build (50%
  for HaGeZi's "mini" lists, which swing a lot by themselves), or more
  than doubled (build.sh caps every list at WebKit's limit), or
- one of its rules would block the main page of a major site, or
- it's the adult list and names a major site (it would leave history), or
- it's the list of Ad-Shield's sites and names one of MUST_LOAD's.

Such a list is held: the last published copy goes out again, and every
other list is published as it is. (Until 9 Dec one odd list stopped them
all: 18 and 19 Nov, 7 Dec.) A list whose size changed is let through when
the next day's build has about the same new size (within SAME_SIZE): the
change is real, not a bad download. Losing more than half never is.

A list held for HOLD_DAYS days goes in work/stale.txt, and the workflow
fails after publishing, so GitHub emails about it. Which lists are held,
since when and at what size is kept in the `held-lists` release (held.json).

Sets PUBLISH=true in $GITHUB_ENV when there's something new to publish.
FORCE publishes every list as built. DRY_RUN (pull requests) changes
nothing and never fails. HELD_FILE reads and writes the held lists in a
local file instead of the release (for trying it out).
"""
import datetime
import json
import os
import re
import subprocess
import sys
import tempfile

FORCE = bool(os.environ.get("FORCE"))
DRY_RUN = bool(os.environ.get("DRY_RUN"))
HELD_FILE = os.environ.get("HELD_FILE")
HELD_RELEASE = "held-lists"
MAX_SHRINK = 0.20
MAX_GROWTH = 1.00
# HaGeZi's "mini" lists keep only sites in this week's most-visited
# rankings, so they swing by a quarter from one day to the next (pro.mini:
# 79k, 93k, 108k, then 79k, then 96k sites, 3-8 Dec), which stopped all of
# 7 Dec's lists. Losing half is still a broken download.
CHURNING = {"extra-multi", "extra-gambling"}
MAX_SHRINK_CHURNING = 0.50
# A size change is real when two days' builds agree to within this.
SAME_SIZE = 0.10
# Never let through by itself: a list that lost more than half.
NEVER_SHRINK = 0.50
HOLD_DAYS = int(os.environ.get("STALE_AFTER_DAYS", "3"))
GROUPS = ("lists", "optionalLists", "domainLists", "pageRules", "languageLists", "extraLists", "siteLists")

# Sites that must always load. A rule that blocks one of these pages outright
# is almost certainly a mistake upstream.
MUST_LOAD = [
    "https://www.google.com/",
    "https://www.apple.com/",
    "https://www.youtube.com/",
    "https://en.wikipedia.org/wiki/Main_Page",
    "https://github.com/",
    "https://www.amazon.com/",
    "https://www.reddit.com/",
    "https://www.bbc.com/",
    "https://x.com/",
    "https://www.instagram.com/",
]


def export(name, value):
    path = os.environ.get("GITHUB_ENV")
    if path:
        with open(path, "a") as env:
            env.write(f"{name}={value}\n")


def published_manifest():
    """The manifest of the newest release archive.sh made.

    (The live site answers the runners with 403, so it can't be read here.)
    """
    try:
        tag = subprocess.run(
            ["gh", "release", "list", "--limit", "100", "--json", "tagName", "--jq",
             '[.[].tagName | select(startswith("lists-"))] | sort | last // empty'],
            check=True, capture_output=True, text=True,
        ).stdout.strip()
        if not tag:
            print("No published build yet; skipping comparisons.")
            return None
        data = subprocess.run(
            ["gh", "release", "download", tag, "--pattern", "manifest.json", "--output", "-"],
            check=True, capture_output=True, text=True,
        ).stdout
        files = subprocess.run(
            ["gh", "release", "view", tag, "--json", "assets", "--jq", ".assets[].name"],
            check=True, capture_output=True, text=True,
        ).stdout.split()
        print(f"Comparing with {tag}.")
        manifest = json.loads(data)
        manifest["_files"] = files
        manifest["_tag"] = tag
        return manifest
    except (subprocess.CalledProcessError, json.JSONDecodeError) as error:
        sys.exit(f"Couldn't read the last published manifest: {getattr(error, 'stderr', '') or error}")


def read_held():
    """The lists held back so far: name -> {since, rules, why}."""
    if HELD_FILE:
        return json.load(open(HELD_FILE)) if os.path.exists(HELD_FILE) else {}
    result = subprocess.run(
        ["gh", "release", "download", HELD_RELEASE, "--pattern", "held.json", "--output", "-"],
        capture_output=True, text=True,
    )
    if result.returncode != 0:
        # No release yet (the first run), or nothing held.
        if "not found" not in (result.stderr or "").lower():
            print(f"::warning::Couldn't read {HELD_RELEASE}: {result.stderr.strip()}")
        return {}
    try:
        return json.loads(result.stdout or "{}")
    except json.JSONDecodeError:
        print(f"::warning::{HELD_RELEASE}'s held.json isn't readable; starting afresh")
        return {}


def write_held(held):
    if HELD_FILE:
        json.dump(held, open(HELD_FILE, "w"), indent=2, sort_keys=True)
        return
    path = os.path.join(tempfile.mkdtemp(), "held.json")
    json.dump(held, open(path, "w"), indent=2, sort_keys=True)
    exists = subprocess.run(["gh", "release", "view", HELD_RELEASE], capture_output=True).returncode == 0
    if not exists:
        subprocess.run(
            ["gh", "release", "create", HELD_RELEASE, "--prerelease", "--latest=false",
             "--title", "Held lists",
             "--notes", "Lists the daily build is holding back (keeping their last published copy), "
                        "since when and why: held.json. Updated by scripts/check.py; not a build."],
            check=True,
        )
    subprocess.run(["gh", "release", "upload", HELD_RELEASE, path, "--clobber"], check=True)


# Everyday sites the adult list must never name, besides MUST_LOAD's.
NOT_ADULT = ["tumblr.com", "t.me", "discord.com", "twitch.tv", "patreon.com", "imgur.com",
             "deviantart.com", "pixiv.net", "vimeo.com", "dailymotion.com", "tiktok.com"]


def names_major_site(domains, others=()):
    """A major site a domain list names, itself or a parent of it."""
    listed = set(domains)
    for host in [url.split("/")[2] for url in MUST_LOAD] + list(others):
        labels = host.split(".")
        for i in range(len(labels) - 1):
            if ".".join(labels[i:]) in listed:
                return host
    return None


def blocks_main_page(rule):
    """Whether a rule blocks a top-level page of a MUST_LOAD site."""
    action, trigger = rule.get("action", {}), rule.get("trigger", {})
    if action.get("type") != "block":
        return None
    types = trigger.get("resource-type")
    if types and "document" not in types:
        return None
    if trigger.get("load-type") == ["third-party"]:
        return None
    if any(key in trigger for key in ("if-domain", "if-top-url", "if-frame-url")):
        return None
    flags = 0 if trigger.get("url-filter-is-case-sensitive") else re.IGNORECASE
    try:
        pattern = re.compile(trigger.get("url-filter", ""), flags)
    except re.error:
        return None
    unless = trigger.get("unless-domain", [])
    for url in MUST_LOAD:
        host = url.split("/")[2]
        if any(host == d.lstrip("*") or host.endswith("." + d.lstrip("*.")) for d in unless):
            continue
        if pattern.search(url):
            return url
    return None


def entries(manifest):
    return [entry for group in GROUPS for entry in manifest.get(group, [])]


def find_problems(manifest, before, held):
    """name -> why the list looks wrong, for the lists that do. A size
    change the held lists say was seen yesterday too is let through."""
    problems = {}
    page_rules = manifest.get("pageRules", [])
    for entry in entries(manifest):
        old = before.get(entry["name"])
        # A page rule list is a handful of names: a few more is 20%.
        if not old or not old.get("rules") or entry in page_rules:
            continue
        change = (entry["rules"] - old["rules"]) / old["rules"]
        print(f"{entry['name']}: {old['rules']} -> {entry['rules']} rules ({change:+.1%})")
        shrink = MAX_SHRINK_CHURNING if entry["name"] in CHURNING else MAX_SHRINK
        if change < -shrink or change > MAX_GROWTH:
            seen = held.get(entry["name"], {}).get("rules")
            if seen and change >= -NEVER_SHRINK and abs(entry["rules"] - seen) <= SAME_SIZE * seen:
                print(f"{entry['name']}: about the same size as yesterday's build ({seen}), so the change is real; letting it through")
                continue
            problems[entry["name"]] = (f"changed by {change:+.0%} ({old['rules']} -> {entry['rules']})", entry["rules"])

    for group, others in (("domainLists", NOT_ADULT), ("siteLists", ())):
        for entry in manifest.get(group, []):
            site = names_major_site(json.load(open(f"dist/{entry['file']}")), others)
            if site:
                problems[entry["name"]] = (f"names {site}", None)

    for group in ("lists", "optionalLists", "languageLists", "extraLists"):
        for entry in manifest.get(group, []):
            for rule in json.load(open(f"dist/{entry['file']}")):
                url = blocks_main_page(rule)
                if url:
                    problems[entry["name"]] = (f"blocks {url}: {json.dumps(rule['trigger'])}", None)
                    break
    return problems


def hold(manifest, name, previous, before):
    """Puts the last published copy of a list back in dist/ and the
    manifest. Without one, an optional list is left out; False when it
    can't be either (one of the four lists every app has)."""
    old = before.get(name)
    for group in GROUPS:
        for i, entry in enumerate(manifest.get(group, [])):
            if entry["name"] != name:
                continue
            if old and old["file"] in previous["_files"]:
                subprocess.run(
                    ["gh", "release", "download", previous["_tag"], "--pattern", old["file"], "--dir", "dist", "--clobber"],
                    check=True, capture_output=True,
                )
                manifest[group][i] = old
                return True
            if group == "lists":
                return False
            del manifest[group][i]
            os.remove(f"dist/{entry['file']}")
            print(f"{name}: no published copy to keep; left out")
            return True
    return True


def main():
    manifest = json.load(open("dist/manifest.json"))
    previous = published_manifest()
    before = {entry["name"]: entry for entry in entries(previous)} if previous else {}
    held = read_held()
    now = datetime.datetime.now(datetime.timezone.utc)
    today = now.strftime("%Y-%m-%d")

    problems = find_problems(manifest, before, held)
    if problems:
        print("Looks wrong:\n- " + "\n- ".join(f"{name} {why}" for name, (why, _) in sorted(problems.items())))

    now_held = {}
    if FORCE:
        if problems:
            print("FORCE is set; publishing every list as built.")
    elif problems and not previous and not DRY_RUN:
        sys.exit("No published build to keep copies from.")
    else:
        for name, (why, rules) in sorted(problems.items()):
            if not DRY_RUN and not hold(manifest, name, previous, before):
                print(f"::error::{name} {why}, and there's no published copy to keep")
                sys.exit(1)
            since = held.get(name, {}).get("since", today)
            now_held[name] = {"since": since, "why": why}
            if rules:
                now_held[name]["rules"] = rules
            print(f"{name}: held (since {since}); its last published copy goes out again")
        if not DRY_RUN:
            json.dump(manifest, open("dist/manifest.json", "w"), indent=2)

    for name in sorted(set(held) - set(now_held)):
        print(f"{name}: no longer held")

    # Held for HOLD_DAYS days or more: the workflow fails after publishing.
    stale = []
    for name, info in sorted(now_held.items()):
        since = datetime.datetime.strptime(info["since"], "%Y-%m-%d").replace(tzinfo=datetime.timezone.utc)
        if now - since >= datetime.timedelta(days=HOLD_DAYS):
            stale.append(f"{name} (held since {since:%d %b}: {info['why'][:120]})")
    if stale:
        print("::warning::Held for 3 days or more: " + ", ".join(stale))
        if not DRY_RUN:
            os.makedirs("work", exist_ok=True)
            old = open("work/stale.txt").read().strip() if os.path.exists("work/stale.txt") else ""
            open("work/stale.txt", "w").write(", ".join(([old] if old else []) + stale))

    if DRY_RUN:
        print("Dry run: would hold " + (json.dumps(now_held, indent=2, sort_keys=True) if now_held else "nothing"))
    elif now_held != held:
        write_held(now_held)

    if previous:
        lists = entries(manifest)
        # A list the last build named but didn't publish (popups.json on
        # 25 Oct) gets published, even unchanged.
        published = all(e["file"] in previous["_files"] for e in lists)
        if published and len(lists) == len(before) and all(e["sha256"] == before.get(e["name"], {}).get("sha256") for e in lists):
            print("Lists unchanged; nothing to publish.")
            return

    export("PUBLISH", "true")


if __name__ == "__main__":
    main()

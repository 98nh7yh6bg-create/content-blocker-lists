"""Stops a bad build before it reaches anyone.

Sets PUBLISH=true in $GITHUB_ENV when the lists changed and look sane.
Fails the job when they don't, unless FORCE is set:

- a list lost more than 20% of its rules since the last published build
  (50% for HaGeZi's "mini" lists, which swing a lot by themselves), or
  more than doubled (growth alone is fine: build.sh caps every list at
  WebKit's limit, and upstream lists do grow, HaGeZi's pop-ups by 28% on
  18 Nov, which stopped two days' lists), or
- a rule would block the main page of a major site, or
- the adult list names a major site (it would leave history).
"""
import json
import os
import re
import subprocess
import sys

FORCE = bool(os.environ.get("FORCE"))
MAX_SHRINK = 0.20
MAX_GROWTH = 1.00
# HaGeZi's "mini" lists keep only sites in this week's most-visited
# rankings, so they swing by a quarter from one day to the next (pro.mini:
# 79k, 93k, 108k, then 79k, then 96k sites, 3-8 Dec), which stopped all of
# 7 Dec's lists. Losing half is still a broken download.
CHURNING = {"extra-multi", "extra-gambling"}
MAX_SHRINK_CHURNING = 0.50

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
        return manifest
    except (subprocess.CalledProcessError, json.JSONDecodeError) as error:
        sys.exit(f"Couldn't read the last published manifest: {getattr(error, 'stderr', '') or error}")


# Everyday sites the adult list must never name, besides MUST_LOAD's.
NOT_ADULT = ["tumblr.com", "t.me", "discord.com", "twitch.tv", "patreon.com", "imgur.com",
             "deviantart.com", "pixiv.net", "vimeo.com", "dailymotion.com", "tiktok.com"]


def names_major_site(domains):
    """A major site a domain list names, itself or a parent of it."""
    listed = set(domains)
    for host in [url.split("/")[2] for url in MUST_LOAD] + NOT_ADULT:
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


def main():
    manifest = json.load(open("dist/manifest.json"))
    rule_lists = manifest["lists"] + manifest.get("optionalLists", []) + manifest.get("languageLists", []) + manifest.get("extraLists", [])
    page_rules = manifest.get("pageRules", [])
    lists = rule_lists + manifest.get("domainLists", []) + page_rules
    previous = published_manifest()
    problems = []

    if previous:
        before = {entry["name"]: entry for entry in previous.get("lists", []) + previous.get("optionalLists", []) + previous.get("domainLists", []) + previous.get("pageRules", []) + previous.get("languageLists", []) + previous.get("extraLists", [])}
        # A list the last build named but didn't publish (popups.json on
        # 25 Oct) gets published, even unchanged.
        published = all(e["file"] in previous["_files"] for e in lists)
        if published and len(lists) == len(before) and all(e["sha256"] == before.get(e["name"], {}).get("sha256") for e in lists):
            print("Lists unchanged; nothing to publish.")
            return
        for entry in lists:
            old = before.get(entry["name"])
            # A page rule list is a handful of names: a few more is 20%.
            if not old or not old.get("rules") or entry in page_rules:
                continue
            change = (entry["rules"] - old["rules"]) / old["rules"]
            print(f"{entry['name']}: {old['rules']} -> {entry['rules']} rules ({change:+.1%})")
            shrink = MAX_SHRINK_CHURNING if entry["name"] in CHURNING else MAX_SHRINK
            if change < -shrink or change > MAX_GROWTH:
                problems.append(f"{entry['name']} changed by {change:+.0%} ({old['rules']} -> {entry['rules']})")

    for entry in manifest.get("domainLists", []):
        site = names_major_site(json.load(open(f"dist/{entry['file']}")))
        if site:
            problems.append(f"{entry['name']} names {site}")

    for entry in rule_lists:
        rules = json.load(open(f"dist/{entry['file']}"))
        for rule in rules:
            url = blocks_main_page(rule)
            if url:
                problems.append(f"{entry['name']} blocks {url}: {json.dumps(rule['trigger'])}")
                break

    if problems:
        print("Sanity checks failed:\n- " + "\n- ".join(problems))
        if not FORCE:
            sys.exit(1)
        print("FORCE is set; publishing anyway.")

    export("PUBLISH", "true")


if __name__ == "__main__":
    main()

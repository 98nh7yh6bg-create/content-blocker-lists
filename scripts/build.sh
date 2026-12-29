#!/bin/bash
# Converts the downloaded filter lists into WebKit content-blocker JSON and
# writes dist/manifest.json describing them.
#
# For the ad and privacy lists, generic element-hiding rules (`##selector`
# with no domain) are dropped: they apply thousands of selectors to every
# page, which slows styling and breaks more pages than it fixes. Network rules
# and site-specific hiding (`example.com##selector`) are kept. The cookie list
# keeps its generic rules, since that's how it finds banners on any site, but
# only on the main page (see `convert_source`).
#
# Optional lists (only annoyances so far) go under `optionalLists` in the
# manifest. Apps that predate them only read `lists`, so they don't pick up
# lists they have no switch for.
#
# Domain lists (only adult sites so far) aren't content blockers: each is a
# sorted JSON array of domains, under `domainLists`, which older apps don't
# read either.
#
# Page rules (only YouTube's so far) are names of data Lens takes out of a
# page: under `pageRules`, which older apps don't read.
#
# Extra lists (AdGuard's Mobile Ads and Tracking Protection, HaGeZi's Fake,
# Gambling mini and Multi PRO mini) are ones people turn on in Lens (Settings › Privacy &
# Security › More Block Lists): under `extraLists`, which apps download only
# once turned on. Not `optionalLists`: builds before them download every
# optional list and attach any they don't know, so all of them would have
# been on for everyone.
#
# Language lists (RU AdList, EasyList Germany...) block ads on sites in one
# language, on top of EasyList: under `languageLists`, each with the languages
# it's for. Apps download only the ones for their phone's languages; older
# apps don't read the key.
set -euo pipefail

SAFARI_VERSION=26
MAX_RULES=150000
mkdir -p dist work

convert() {
  local name=$1 source=$2 title=$3 url=$4 generic=${5:-drop} optional=${6:-} kind=${7:-rules}
  local version=""
  if [ ! -f "sources/$source" ]; then
    # fetch.sh couldn't download this list; keep the last published copy,
    # from the newest release archive.sh made. (The live site answers the
    # runners with 403, so it can't be read from here.)
    echo "$name: no fresh source, keeping the last published copy"
    local tag
    tag=$(gh release list --limit 100 --json tagName --jq '[.[].tagName | select(startswith("lists-"))] | sort | last // empty')
    if [ -n "$tag" ] && gh release download "$tag" --pattern "$name.json" --dir dist --clobber; then
      # The kept copy's source is as old as that release says (manifests
      # from before `sourceVersion` only give the build's own time).
      version=$(gh release download "$tag" --pattern manifest.json --output - | python3 -c '
import json, sys
manifest = json.load(sys.stdin)
entry = next((e for e in manifest["lists"] + manifest.get("optionalLists", []) + manifest.get("domainLists", []) + manifest.get("pageRules", []) + manifest.get("languageLists", []) + manifest.get("extraLists", []) if e["name"] == sys.argv[1]), {})
print(entry.get("sourceVersion") or manifest["version"])' "$name") || version=""
      echo "$name" >> work/kept.txt
    elif [ -n "$optional" ]; then
      echo "::warning::$name: no fresh source and no published copy; leaving it out"
      return
    else
      echo "::error::$name: no fresh source and no published copy to keep"
      exit 1
    fi
  elif [ "$kind" = domains ]; then
    domains_source "$name" "$source"
    version=$(cat "sources/$source.version" 2>/dev/null || true)
  elif [ "$kind" = page ]; then
    # Already in dist/: scripts/youtube.py made it.
    version=$(cat "sources/$source.version" 2>/dev/null || true)
  else
    convert_source "$name" "$source" "$generic"
    version=$(cat "sources/$source.version" 2>/dev/null || true)
  fi
  # Also on a kept copy, so the change reaches lists whose source is down.
  if [ "$generic" = keep ]; then main_page_only "$name"; fi
  # WebKit's rule limit doesn't apply to a domain list.
  describe "$name" "$title" "$url" "$version" "$([ "$kind" = domains ] && echo 1000000 || echo "$MAX_RULES")"
}

# A domain list from an Adblock-style list of `||domain^` lines, without the
# sites in `<name>-allow.txt` (and their subdomains).
domains_source() {
  python3 - "$1" "sources/$2" <<'PY2'
import json, os, re, sys
name, source = sys.argv[1], sys.argv[2]
allow_file = f"{name}-allow.txt"
allowed = set()
if os.path.exists(allow_file):
    allowed = {line.split("#")[0].strip() for line in open(allow_file, encoding="utf-8")} - {""}
rule = re.compile(r"\|\|([a-z0-9.-]+)\^")
found = {m.group(1).strip(".") for line in open(source, encoding="utf-8") if (m := rule.fullmatch(line.strip().lower()))}
kept = sorted(d for d in found if d and not any(d == site or d.endswith("." + site) for site in allowed))
json.dump(kept, open(f"dist/{name}.json", "w"), separators=(",", ":"))
print(f"{name}: {len(kept)} of {len(found)} domains (the rest in {allow_file})")
PY2
}

# Site-wide hiding rules apply to the main page only. Checked in every frame
# too, their thousands of selectors cost each embedded ad, video and comment
# box some styling time (about 5% in Speedometer, which runs its tests in
# frames), while banners almost always sit on the main page.
main_page_only() {
  python3 - "dist/$1.json" <<'PY'
import json, sys
path = sys.argv[1]
rules = json.load(open(path))
scoped = 0
for rule in rules:
    trigger = rule["trigger"]
    if rule["action"]["type"] == "css-display-none" and not any(
        key in trigger for key in ("if-domain", "if-top-url", "if-frame-url", "load-context")
    ):
        trigger["load-context"] = ["top-frame"]
        scoped += 1
json.dump(rules, open(path, "w"), separators=(",", ":"))
print(f"{path}: {scoped} site-wide hiding rules on the main page only")
PY
}

convert_source() {
  local name=$1 source=$2 generic=$3
  if [ "$generic" = keep ]; then
    cp "sources/$source" "work/$name.txt"
  else
    # Drop generic cosmetic rules, including ones that only exclude domains
    # (`~example.com##.ad`), and their generic exceptions.
    grep -v -E '^(##|#@#|#\?#|#\$#|#@\$#|#@\?#)|^~[^#]*#[@$?]*#' "sources/$source" > "work/$name.txt" || true
  fi
  if [ "$name" = ads ] && [ -f sources/antiadblock-kept.txt ]; then
    printf '\n' >> "work/$name.txt"
    cat sources/antiadblock-kept.txt >> "work/$name.txt"
  fi
  # Our own fixes go last, so their exceptions override the list's rules.
  # (WebKit only applies exceptions within the same list, so each gets a copy.)
  printf '\n' >> "work/$name.txt"
  cat unbreak.txt >> "work/$name.txt"
  # Our own hiding rules, which the dropping above would have taken out.
  if [ "$name" = ads ]; then cat ads-own.txt >> "work/$name.txt"; fi
  # Two sites whose cookie box has to show.
  if [ "$name" = cookies ]; then cat cookies-own.txt >> "work/$name.txt"; fi

  "${CONVERTER:-./ConverterTool}" convert \
    --safari-version "$SAFARI_VERSION" \
    --input-path "work/$name.txt" \
    --safari-rules-json-path "dist/$name.json" >/dev/null
}

describe() {
  local name=$1 title=$2 url=$3 version=${4:-} max_rules=${5:-$MAX_RULES}
  python3 - "$name" "$title" "$url" "$max_rules" "$version" <<'PY'
import hashlib, json, os, sys
name, title, url, max_rules, version = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5]
path = f"dist/{name}.json"
data = open(path, "rb").read()
rules = json.loads(data)
if not isinstance(rules, list) or not rules:
    sys.exit(f"{name}: converter produced no rules")
if len(rules) > max_rules:
    sys.exit(f"{name}: {len(rules)} rules is over the limit of {max_rules}")
entry = {
    "name": name,
    "file": f"{name}.json",
    "sha256": hashlib.sha256(data).hexdigest(),
    "bytes": len(data),
    "rules": len(rules),
    "source": title,
    "sourceURL": url,
}
if version:
    # When the filter list itself was last updated (YYYYMMDDHHMM).
    entry["sourceVersion"] = int(version[:12])
os.makedirs("work/entries", exist_ok=True)
json.dump(entry, open(f"work/entries/{name}.json", "w"))
print(f"{name}: {len(rules)} rules, {len(data)} bytes")
PY
}

# EasyList's Adblock Warning Removal List goes in the ads list, so every
# version of the app has it. Left out: its exceptions (they let ad files load
# again, so a site won't notice), what EasyList and EasyPrivacy already block
# (most of it), and its hiding rules for every site: they hid the box on 14
# magazines (How-To Geek, XDA, Screen Rant…) but not what it does to the page,
# which stayed dark and wouldn't scroll, with no x left to tap (30 Dec 2026).
if [ -f sources/antiadblock.txt ]; then
  python3 - <<'PY'
import os, re
known = set()
for name in ("easylist.txt", "easyprivacy.txt"):
    if os.path.exists(f"sources/{name}"):
        known |= {line.strip().removesuffix("$third-party") for line in open(f"sources/{name}", encoding="utf-8") if line.startswith("||")}
lines = [line.strip() for line in open("sources/antiadblock.txt", encoding="utf-8")]
rules = [line for line in lines if line and line[0] not in "![" ]
kept = [line for line in rules
        if not line.startswith("@@") and not re.search(r"#@[$?]*#", line) and not re.match(r"(~[^#]*)?##", line)
        and line.removesuffix("$third-party") not in known]
open("sources/antiadblock-kept.txt", "w", encoding="utf-8").write("\n".join(kept) + "\n")
print(f"ads: {len(kept)} of {len(rules)} rules of the Adblock Warning Removal List added")
PY
fi
convert ads easylist.txt "EasyList" "https://easylist.to/"
convert privacy easyprivacy.txt "EasyPrivacy" "https://easylist.to/"
convert cookies easylist-cookie.txt "EasyList Cookie List" "https://easylist.to/" keep

# Fanboy's Annoyance List (newsletter and "open in app" pop-ups, chat and
# notification prompts, social widgets) also bundles the cookie list. Those
# sections are taken out, so the app's cookie switch still decides them. Each
# bundled file starts with a line naming it (`! easylist_cookie_general_hide.txt`,
# or `! *** easylist:easylist_cookie/general_hide.txt ***` before October
# 2026); if none of them name the cookie list, the format changed and the
# list is left out (keeping the last published copy) rather than published
# with cookie rules.
if [ -f sources/fanboy-annoyance.txt ]; then
  python3 - <<'PY2' || rm -f sources/annoyances.txt
import re, sys
marker = re.compile(r"^! (?:\*\*\* (\S+) \*\*\*|([\w./-]+\.txt))$")
kept, skipping, removed, dropped = [], False, 0, 0
for line in open("sources/fanboy-annoyance.txt", encoding="utf-8").read().splitlines():
    match = marker.match(line)
    if match:
        skipping = "easylist_cookie" in (match.group(1) or match.group(2))
        removed += skipping
    if skipping:
        dropped += 1
    else:
        kept.append(line)
if not removed:
    sys.exit("::warning::annoyances: couldn't find the bundled cookie list sections; leaving it out")
open("sources/annoyances.txt", "w", encoding="utf-8").write("\n".join(kept) + "\n")
print(f"annoyances: took out {removed} cookie list sections ({dropped} lines), kept {len(kept)} lines")
PY2
  if [ -f sources/annoyances.txt ]; then cp sources/fanboy-annoyance.txt.version sources/annoyances.txt.version; fi
fi
convert annoyances annoyances.txt "Fanboy's Annoyance List" "https://easylist.to/" keep optional

# HaGeZi's Pop-Up Ads: the ad networks behind pop-ups, pop-unders and fake
# "I'm not a robot" boxes on streaming and download sites. They change
# address faster than EasyList follows; this list keeps up. It's only
# domains, which cost almost nothing per request. Those EasyList already
# blocks are left out, to keep it light. Apps download it and don't bundle it.
if [ -f sources/hagezi-popupads.txt ]; then
  python3 - <<'PY'
import os
easylist = set()
if os.path.exists("sources/easylist.txt"):
    easylist = {line.strip() for line in open("sources/easylist.txt", encoding="utf-8") if line.startswith("||")}
# Real sites the list would block whole (popups-allow.txt), with their subdomains.
allowed = {line.split("#")[0].strip() for line in open("popups-allow.txt", encoding="utf-8")} - {""}
def is_allowed(rule):
    host = rule[2:].split("^")[0]
    return any(host == site or host.endswith("." + site) for site in allowed)
lines = open("sources/hagezi-popupads.txt", encoding="utf-8").read().splitlines()
domains = [line for line in lines if line.startswith("||")]
kept = [line for line in domains if line not in easylist and not is_allowed(line)]
open("sources/popups.txt", "w", encoding="utf-8").write("\n".join([lines[0]] + kept) + "\n")
print(f"popups: {len(kept)} of {len(domains)} domains (the rest already in EasyList, or in popups-allow.txt)")
PY
  cp sources/hagezi-popupads.txt.version sources/popups.txt.version
fi
convert popups popups.txt "HaGeZi's Pop-Up Ads" "https://github.com/hagezi/dns-blocklists"

# Each language's list, like EasyList without its generic hiding rules. The
# languages each is for are in the manifest step below (LANGUAGES).
convert lang-ru lang-ru.txt "RU AdList" "https://forums.lanik.us/viewforum.php?f=102" drop optional
convert lang-de lang-de.txt "EasyList Germany" "https://easylist.to/" drop optional
convert lang-fr lang-fr.txt "Liste FR" "https://forums.lanik.us/viewforum.php?f=91" drop optional
convert lang-it lang-it.txt "EasyList Italy" "https://easylist.to/" drop optional
convert lang-es lang-es.txt "EasyList Spanish" "https://easylist.to/" drop optional
convert lang-pt lang-pt.txt "EasyList Portuguese" "https://easylist.to/" drop optional
convert lang-nl lang-nl.txt "EasyList Dutch" "https://easylist.to/" drop optional
convert lang-pl lang-pl.txt "EasyList Polish" "https://easylist.to/" drop optional
convert lang-zh lang-zh.txt "EasyList China" "https://github.com/easylist/easylistchina" drop optional
convert lang-ja lang-ja.txt "AdGuard Japanese filter" "https://github.com/AdguardTeam/AdguardFilters" drop optional
convert lang-tr lang-tr.txt "AdGuard Turkish filter" "https://github.com/AdguardTeam/AdguardFilters" drop optional
convert lang-ko lang-ko.txt "filterslists-KO Classic" "https://github.com/FilteringDev/filterslists-KO" drop optional
convert lang-el lang-el.txt "Greek AdBlock Filter" "https://github.com/kargig/greek-adblockplus-filter" drop optional

# The extra lists, like EasyList without its generic hiding rules. HaGeZi's
# start with an `[Adblock Plus]` line, which the converter would take for a
# rule: it goes.
for source in extra-scams.txt extra-gambling.txt extra-multi.txt; do
  if [ -f "sources/$source" ]; then sed -i.bak '/^\[Adblock Plus/d' "sources/$source" && rm -f "sources/$source.bak"; fi
done
# Multi PRO mini without the sites EasyList and EasyPrivacy already block
# (about a fifth of it), as for the pop-ups list: lighter on the phone.
if [ -f sources/extra-multi.txt ]; then
  python3 - <<'PY'
import os
known = set()
for name in ("easylist.txt", "easyprivacy.txt"):
    if os.path.exists(f"sources/{name}"):
        known |= {line.strip() for line in open(f"sources/{name}", encoding="utf-8") if line.startswith("||")}
lines = open("sources/extra-multi.txt", encoding="utf-8").read().splitlines()
kept = [line for line in lines if not (line.startswith("||") and line.strip() in known)]
open("sources/extra-multi.txt", "w", encoding="utf-8").write("\n".join(kept) + "\n")
print(f"extra-multi: {sum(l.startswith('||') for l in kept)} sites (the rest already in EasyList or EasyPrivacy)")
PY
fi
# uBlock Origin's ads and privacy filters, as one list; its version, the
# newer of the two. Both or neither: with one missing (its ads file was over a
# week old on 21 Dec, which stopped the whole build here), the last published
# copy is kept, as for any other list.
if [ -f sources/extra-ublock-ads.txt ] && [ -f sources/extra-ublock-privacy.txt ]; then
  cat sources/extra-ublock-ads.txt sources/extra-ublock-privacy.txt > sources/extra-ublock.txt
  cat sources/extra-ublock-ads.txt.version sources/extra-ublock-privacy.txt.version | sort | tail -n 1 > sources/extra-ublock.txt.version
fi
convert extra-mobile extra-mobile.txt "AdGuard Mobile Ads filter" "https://github.com/AdguardTeam/AdguardFilters" drop optional
convert extra-trackers extra-trackers.txt "AdGuard Tracking Protection filter" "https://github.com/AdguardTeam/AdguardFilters" drop optional
convert extra-scams extra-scams.txt "HaGeZi's Fake" "https://github.com/hagezi/dns-blocklists" drop optional
convert extra-gambling extra-gambling.txt "HaGeZi's Gambling mini" "https://github.com/hagezi/dns-blocklists" drop optional
convert extra-multi extra-multi.txt "HaGeZi's Multi PRO mini" "https://github.com/hagezi/dns-blocklists" drop optional
convert extra-ublock extra-ublock.txt "uBlock filters" "https://github.com/uBlockOrigin/uAssets" drop optional
convert extra-malware extra-malware.txt "Online Malicious URL Blocklist" "https://gitlab.com/malware-filter/urlhaus-filter" drop optional
convert extra-banners extra-banners.txt "AdGuard Mobile App Banners filter" "https://github.com/AdguardTeam/AdguardFilters" drop optional

# HaGeZi's NSFW: adult sites, which Lens can keep out of history (Settings ›
# Privacy & Security). Its `rules` count is the number of domains. Apps
# download it and don't bundle it (GPL-3.0).
convert adult hagezi-nsfw.txt "HaGeZi's NSFW" "https://github.com/hagezi/dns-blocklists" drop optional domains

# The parts of YouTube's data Lens takes out, as names, from uBlock Origin's
# and AdGuard's rules. Apps download it and don't bundle it (GPL-3.0).
if [ -f sources/youtube.txt ]; then
  python3 scripts/youtube.py sources/youtube.txt youtube-own.txt dist/youtube.json || rm -f sources/youtube.txt
fi
convert youtube youtube.txt "uBlock Origin and AdGuard" "https://github.com/uBlockOrigin/uAssets" drop optional page

python3 - "${CONVERTER_VERSION:-unknown}" <<'PY'
import datetime, json, os, sys
now = datetime.datetime.now(datetime.timezone.utc)
lists = [json.load(open(f"work/entries/{name}.json")) for name in ("ads", "privacy", "cookies", "popups")]
optional = [json.load(open(f"work/entries/{name}.json")) for name in ("annoyances",) if os.path.exists(f"work/entries/{name}.json")]
domains = [json.load(open(f"work/entries/{name}.json")) for name in ("adult",) if os.path.exists(f"work/entries/{name}.json")]
pages = [json.load(open(f"work/entries/{name}.json")) for name in ("youtube",) if os.path.exists(f"work/entries/{name}.json")]
# The languages each language list is for (ISO 639 codes, as apps read the
# phone's languages), and its licence, which apps show with its name. RU
# AdList also covers Ukrainian, Belarusian, Kazakh and Uzbek sites.
LANGUAGES = {
    "lang-ru": (["ru", "uk", "be", "kk", "uz"], "CC BY 3.0"),
    "lang-de": (["de"], "CC BY-SA 3.0"),
    "lang-fr": (["fr"], "CC BY-SA 3.0"),
    "lang-it": (["it"], "CC BY-SA 3.0"),
    "lang-es": (["es"], "CC BY-SA 3.0"),
    "lang-pt": (["pt"], "CC BY-SA 3.0"),
    "lang-nl": (["nl"], "CC BY-SA 3.0"),
    "lang-pl": (["pl"], "CC BY-SA 3.0"),
    "lang-zh": (["zh"], "CC BY-SA 3.0"),
    "lang-ja": (["ja"], "GPL-3.0"),
    "lang-tr": (["tr"], "GPL-3.0"),
    "lang-ko": (["ko"], "GPL-3.0"),
    "lang-el": (["el"], "CC BY-SA 4.0"),
}
languages = []
for name, (codes, licence) in LANGUAGES.items():
    if os.path.exists(f"work/entries/{name}.json"):
        entry = json.load(open(f"work/entries/{name}.json"))
        entry["languages"] = codes
        entry["license"] = licence
        languages.append(entry)
# The extra lists, each with its licence, which apps show with its name.
EXTRA = {
    "extra-mobile": "GPL-3.0",
    "extra-trackers": "GPL-3.0",
    "extra-scams": "GPL-3.0",
    "extra-gambling": "GPL-3.0",
    "extra-multi": "GPL-3.0",
    "extra-ublock": "GPL-3.0",
    "extra-malware": "CC0-1.0",
    "extra-banners": "GPL-3.0",
}
extra = []
for name, licence in EXTRA.items():
    if os.path.exists(f"work/entries/{name}.json"):
        entry = json.load(open(f"work/entries/{name}.json"))
        entry["license"] = licence
        extra.append(entry)
manifest = {
    "format": 1,
    # Identifies the build; rollbacks may put an older one live.
    "version": int(now.strftime("%Y%m%d%H%M")),
    # How often apps should check; can be raised later without an app update.
    "checkEveryHours": 24,
    "generated": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
    "converter": sys.argv[1],
    "license": "EasyList, EasyPrivacy and Adblock Warning Removal List (CC BY-SA 3.0), Fanboy's Annoyance List and EasyList Cookie List (CC BY 3.0); https://easylist.to/. HaGeZi's Pop-Up Ads and NSFW (GPL-3.0); https://github.com/hagezi/dns-blocklists. uBlock Origin's and AdGuard's rules (GPL-3.0); https://github.com/uBlockOrigin/uAssets, https://github.com/AdguardTeam/AdguardFilters. EasyList's language lists (CC BY-SA 3.0), RU AdList (CC BY 3.0), Liste FR (CC BY-SA 3.0), AdGuard Japanese and Turkish filters (GPL-3.0), filterslists-KO (GPL-3.0); https://github.com/FilteringDev/filterslists-KO. Greek AdBlock Filter (CC BY-SA 4.0); https://github.com/kargig/greek-adblockplus-filter. AdGuard Mobile Ads and Tracking Protection filters (GPL-3.0); https://github.com/AdguardTeam/AdguardFilters. HaGeZi's Fake, Gambling mini and Multi PRO mini (GPL-3.0); https://github.com/hagezi/dns-blocklists. uBlock filters and uBlock filters – Privacy (GPL-3.0); https://github.com/uBlockOrigin/uAssets. AdGuard Mobile App Banners filter (GPL-3.0); https://github.com/AdguardTeam/AdguardFilters. Online Malicious URL Blocklist (CC0 and MIT, from URLhaus, CC0); https://gitlab.com/malware-filter/urlhaus-filter",
    "lists": lists,
    # Lists apps attach only when the user turns them on.
    "optionalLists": optional,
    # Sorted domains, each counting for its subdomains: not content blockers.
    "domainLists": domains,
    # Names of data taken out of a page: not content blockers.
    "pageRules": pages,
    # Content blockers for sites in one language: apps download those for
    # their phone's languages (`languages`).
    "languageLists": languages,
    # Content blockers people turn on in the app: downloaded only then.
    "extraLists": extra,
}
# The build the App Store has, from app-store.json: Lens's TestFlight copies
# ask testers to move over once it has caught up with theirs.
if os.path.exists("app-store.json"):
    manifest["appStore"] = {"build": int(json.load(open("app-store.json"))["build"])}
json.dump(manifest, open("dist/manifest.json", "w"), indent=2)
print(f"manifest version {manifest['version']}")
PY

# Lists kept from an earlier build whose source is 3 days old or more: their
# download has been failing for about that long. They're still published as
# they are; the workflow fails afterwards, so GitHub emails about it.
python3 - <<'PY'
import datetime, json, os
limit = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=int(os.environ.get("STALE_AFTER_DAYS", "3")))
manifest = json.load(open("dist/manifest.json"))
kept = set(open("work/kept.txt").read().split()) if os.path.exists("work/kept.txt") else set()
stale = []
for entry in manifest["lists"] + manifest.get("optionalLists", []) + manifest.get("domainLists", []) + manifest.get("pageRules", []) + manifest.get("languageLists", []) + manifest.get("extraLists", []):
    version = str(entry.get("sourceVersion") or "")
    if entry["name"] in kept and version:
        updated = datetime.datetime.strptime(version[:12], "%Y%m%d%H%M").replace(tzinfo=datetime.timezone.utc)
        if updated < limit:
            stale.append(f"{entry['name']} (last updated {updated:%d %b})")
open("work/stale.txt", "w").write(", ".join(stale))
if stale:
    print("::warning::Not updated for 3 days or more: " + ", ".join(stale))
PY

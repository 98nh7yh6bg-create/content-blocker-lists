#!/bin/bash
# Downloads the filter lists into sources/. Each list is tried at its official
# URL first, then at a mirror where one is kept up to date. A list that can't
# be fetched, or is over a week old, is left out and build.sh keeps the last
# published copy of it instead, so one source being down doesn't stop the
# others from updating. Fails only if every list is missing.
set -uo pipefail

mkdir -p sources
fetched=0
# A list older than this is treated as a failed download, since mirrors can
# lag far behind.
MAX_AGE_DAYS=7

# A list can allow more days by being fetched as `max_age=<days> fetch ...`
# (the Greek list, updated by one person every few weeks).
fetch() {
  local file=$1; shift
  local oldest
  oldest=$(python3 -c "import datetime as d; print((d.datetime.now(d.timezone.utc) - d.timedelta(days=${max_age:-$MAX_AGE_DAYS})).strftime('%Y%m%d%H%M'))")
  for url in "$@"; do
    # AdGuard's lists start with `! Checksum:` rather than `[Adblock Plus`,
    # and name themselves with `! Title:` as the others do.
    if ! curl -fsSL --retry 3 --retry-all-errors --connect-timeout 20 --max-time 120 -o "sources/$file.tmp" "$url" ||
      ! { head -n 1 "sources/$file.tmp" | grep -q '^\[Adblock Plus' || head -n 20 "sources/$file.tmp" | grep -q '^! Title:'; }; then
      echo "::warning::$file: couldn't fetch a filter list from $url"
      continue
    fi
    local version
    # AdGuard's lists give the time as `! TimeUpdated: 2026-11-11T13:08:41+00:00`;
    # their `! Version:` is a release number (2.0.78.36).
    version=$(grep -m 1 -i '^! TimeUpdated:' "sources/$file.tmp" | tr -dc '0-9')
    if [ -z "$version" ]; then
      version=$(grep -m 1 -i '^! Version:' "sources/$file.tmp" | tr -dc '0-9')
    fi
    # malware-filter's lists: `! Updated: 2026-11-30T12:08:29Z`.
    if [ -z "$version" ]; then
      version=$(grep -m 1 -i '^! Updated:' "sources/$file.tmp" | tr -dc '0-9')
    fi
    # The cookie list has no version line, only the time it last changed
    # (`! Last modified: 2026-10-22 09:50 UTC`), which reads the same way.
    # uBlock Origin's write it as a mail date (`Sun, 29 Nov 2026 23:25:08
    # +0000`), turned into the same digits here.
    if [ -z "$version" ]; then
      local modified
      modified=$(grep -m 1 -i '^! Last modified:' "sources/$file.tmp" | sed 's/^! Last modified: *//I')
      if echo "$modified" | grep -q '^[A-Za-z]'; then
        version=$(python3 -c 'import sys, email.utils as e; print(e.parsedate_to_datetime(sys.argv[1]).strftime("%Y%m%d%H%M"))' "$modified" 2>/dev/null)
      else
        version=$(echo "$modified" | tr -dc '0-9')
      fi
    fi
    # A day without a time (the Greek list's `2026102600`) reads as midnight.
    if [ -n "$version" ]; then version=$(printf '%-12.12s' "$version" | tr ' ' 0); fi
    if [ "${version:0:12}" \< "$oldest" ]; then
      echo "::warning::$file: the copy at $url is out of date (version ${version:-unknown})"
      continue
    fi
    mv "sources/$file.tmp" "sources/$file"
    # For the manifest (`sourceVersion`), and for spotting a list that's stuck.
    echo "${version:0:12}" > "sources/$file.version"
    echo "$file: fetched version $version from $url"
    fetched=$((fetched + 1))
    return
  done
  rm -f "sources/$file.tmp"
  echo "::warning::$file: every source failed; keeping the last published copy"
}

fetch easylist.txt \
  https://easylist.to/easylist/easylist.txt \
  https://easylist-downloads.adblockplus.org/easylist.txt
fetch easyprivacy.txt \
  https://easylist.to/easylist/easyprivacy.txt \
  https://easylist-downloads.adblockplus.org/easyprivacy.txt
# No mirror: the Adblock Plus copy of this one stopped updating in March 2024.
fetch easylist-cookie.txt \
  https://secure.fanboy.co.nz/fanboy-cookiemonster.txt
fetch fanboy-annoyance.txt \
  https://secure.fanboy.co.nz/fanboy-annoyance.txt \
  https://easylist.to/easylist/fanboy-annoyance.txt
fetch hagezi-popupads.txt \
  https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/popupads.txt \
  https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/popupads.txt
fetch hagezi-nsfw.txt \
  https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/nsfw.txt \
  https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/nsfw.txt

# Each language's list, on top of EasyList, for sites in that language (build.sh
# names the languages). Apps download only the ones for their phone's
# languages.
fetch lang-ru.txt \
  https://easylist-downloads.adblockplus.org/advblock.txt
fetch lang-de.txt \
  https://easylist.to/easylistgermany/easylistgermany.txt \
  https://easylist-downloads.adblockplus.org/easylistgermany.txt
fetch lang-fr.txt \
  https://easylist-downloads.adblockplus.org/liste_fr.txt
fetch lang-it.txt \
  https://easylist-downloads.adblockplus.org/easylistitaly.txt
fetch lang-es.txt \
  https://easylist-downloads.adblockplus.org/easylistspanish.txt
fetch lang-pt.txt \
  https://easylist-downloads.adblockplus.org/easylistportuguese.txt
fetch lang-nl.txt \
  https://easylist-downloads.adblockplus.org/easylistdutch.txt
fetch lang-pl.txt \
  https://easylist-downloads.adblockplus.org/easylistpolish.txt
fetch lang-zh.txt \
  https://easylist-downloads.adblockplus.org/easylistchina.txt
# AdGuard's own versions for Safari.
fetch lang-ja.txt \
  https://filters.adtidy.org/extension/safari/filters/7.txt
fetch lang-tr.txt \
  https://filters.adtidy.org/extension/safari/filters/13.txt
fetch lang-ko.txt \
  https://filters.adtidy.org/extension/safari/filters/227.txt
max_age=120 fetch lang-el.txt \
  https://www.void.gr/kargig/void-gr-filters.txt

# Extra lists people can turn on in Lens (`extraLists`): AdGuard's Mobile Ads
# and Tracking Protection filters, in the shorter versions AdGuard makes for
# iPhones, and HaGeZi's Fake (scam and fake sites), Gambling mini and Multi
# PRO mini.
fetch extra-mobile.txt \
  https://filters.adtidy.org/ios/filters/11_optimized.txt
fetch extra-trackers.txt \
  https://filters.adtidy.org/ios/filters/3_optimized.txt
fetch extra-scams.txt \
  https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/fake.txt \
  https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/fake.txt
fetch extra-gambling.txt \
  https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/gambling.mini.txt \
  https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/gambling.mini.txt
# HaGeZi's Multi PRO, in its mini version (the full one is over WebKit's
# 150,000 rules a list); a user asked for it (Max, 29 Nov).
fetch extra-multi.txt \
  https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/pro.mini.txt \
  https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/pro.mini.txt
# Three more (Max, 30 Nov): uBlock Origin's own filters (ads and privacy,
# merged into one list by build.sh), malware-filter's list of sites URLhaus
# knows to spread malware (its whole-site version: the one with every
# address is over WebKit's limit, 31 MB), and AdGuard's Mobile App Banners
# ("open in app" prompts), in its iPhone version.
# uBlock's go up to 30 days: they only change when someone edits them, and its
# ads file went over a week without an edit (14 to 21 Dec).
max_age=30 fetch extra-ublock-ads.txt \
  https://ublockorigin.github.io/uAssets/filters/filters.txt \
  https://ublockorigin.pages.dev/filters/filters.txt
max_age=30 fetch extra-ublock-privacy.txt \
  https://ublockorigin.github.io/uAssets/filters/privacy.txt \
  https://ublockorigin.pages.dev/filters/privacy.txt
fetch extra-malware.txt \
  https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-agh-online.txt \
  https://malware-filter.pages.dev/urlhaus-filter-agh-online.txt \
  https://curbengh.github.io/malware-filter/urlhaus-filter-agh-online.txt
fetch extra-banners.txt \
  https://filters.adtidy.org/ios/filters/20_optimized.txt

# The parts of YouTube's data Lens takes out come from uBlock Origin's and
# AdGuard's rules (scripts/youtube.py). These files don't start the way `fetch`
# checks and carry no date of their own. All of them or none, so the last
# published copy stays if one is down.
fetch_youtube() {
  local url
  : > sources/youtube.txt.tmp
  for url in \
    https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters.txt \
    https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/quick-fixes.txt \
    https://filters.adtidy.org/extension/ublock/filters/2_without_easylist.txt; do
    if ! curl -fsSL --retry 3 --retry-all-errors --connect-timeout 20 --max-time 120 "$url" >> sources/youtube.txt.tmp; then
      echo "::warning::youtube.txt: couldn't fetch $url; keeping the last published copy"
      rm -f sources/youtube.txt.tmp
      return
    fi
    # A file may not end in a line break.
    echo >> sources/youtube.txt.tmp
  done
  mv sources/youtube.txt.tmp sources/youtube.txt
  date -u +%Y%m%d%H%M > sources/youtube.txt.version
  echo "youtube.txt: fetched"
  fetched=$((fetched + 1))
}
fetch_youtube

# The sites with Ad-Shield, whose "An ad blocker is preventing this page from
# loading" screen no block list can stop: the names in tinyShield's public list
# (Max, 30 Dec). Only the names, as `||site^` lines, never its code: the file
# read has none, and anything in it that isn't a site's name is left out. So
# are its few names for any ending (`example.tld`), which don't say which
# sites they are. No date of its own, as for YouTube's.
fetch_adwall() {
  local url
  for url in \
    https://cdn.jsdelivr.net/npm/@filteringdev/tinyshield@latest/dist/grouped/metadata.json \
    https://unpkg.com/@filteringdev/tinyshield@latest/dist/grouped/metadata.json; do
    if curl -fsSL --retry 3 --retry-all-errors --connect-timeout 20 --max-time 120 -o sources/adwall.json.tmp "$url" &&
      python3 - sources/adwall.json.tmp sources/adwall.txt <<'PY'
import json, re, sys
site = re.compile(r"(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}")
listed = json.load(open(sys.argv[1], encoding="utf-8"))["DomainMapping"]
names = sorted(n for n in listed if len(n) <= 253 and site.fullmatch(n) and not n.endswith(".tld"))
if len(names) < 1000:
    sys.exit(f"only {len(names)} sites: not the list it was")
open(sys.argv[2], "w", encoding="utf-8").write("".join(f"||{n}^\n" for n in names))
print(f"adwall.txt: {len(names)} of {len(listed)} names")
PY
    then
      rm -f sources/adwall.json.tmp
      date -u +%Y%m%d%H%M > sources/adwall.txt.version
      echo "adwall.txt: fetched from $url"
      fetched=$((fetched + 1))
      return
    fi
    echo "::warning::adwall.txt: couldn't use $url"
  done
  rm -f sources/adwall.json.tmp sources/adwall.txt
  echo "::warning::adwall.txt: every source failed; keeping the last published copy"
}
fetch_adwall

if [ "$fetched" -eq 0 ]; then
  echo "::error::No filter list could be fetched."
  exit 1
fi

# content-blocker-lists

Daily WebKit content-blocker lists built from
[EasyList, EasyPrivacy, the EasyList Cookie List and Fanboy's Annoyance List](https://easylist.to/),
a list for each of 13 languages' sites,
and [HaGeZi's Pop-Up Ads](https://github.com/hagezi/dns-blocklists), for a WebKit browser app,
plus HaGeZi's NSFW as a plain list of adult sites the app keeps out of its history.

A daily GitHub Action downloads the filter lists, adds our own fixes from
`unbreak.txt`, converts them with AdGuard's
[SafariConverterLib](https://github.com/AdguardTeam/SafariConverterLib)
(built from source at a pinned tag and commit), runs sanity checks, and publishes to GitHub
Pages only when the lists change. Each published build is also kept as a
release (the newest 5).

Each list is fetched from its official URL; EasyList and EasyPrivacy also fall
back to the Adblock Plus mirror (`easylist-downloads.adblockplus.org`). A
download over a week old counts as failed. If a list can't be fetched,
the build keeps the last published copy of that list (from the newest release) and still updates the others.
Pull requests run the whole build as a dry run without publishing.

## Files

- `ads.json` – EasyList as WebKit content-blocker JSON
- `privacy.json` – EasyPrivacy as WebKit content-blocker JSON
- `cookies.json` – EasyList Cookie List (hides cookie consent banners)
- `popups.json` – [HaGeZi's Pop-Up Ads](https://github.com/hagezi/dns-blocklists)
  (the networks behind pop-ups, pop-unders and fake "I'm not a robot" boxes),
  without the domains EasyList already blocks. Apps download it; they don't
  bundle it.
- `annoyances.json` – Fanboy's Annoyance List without its copy of the cookie
  list (newsletter and "open in app" pop-ups, chat and notification prompts,
  social widgets). Listed under `optionalLists`, which apps only use when the
  user turns it on; older app builds read only `lists` and never see it.
- `extra-mobile.json`, `extra-trackers.json`, `extra-scams.json`, `extra-gambling.json`, `extra-multi.json`, `extra-ublock.json`, `extra-malware.json`, `extra-banners.json` –
  extra lists people can turn on in Lens (Settings › Privacy & Security ›
  More Block Lists): [AdGuard's](https://github.com/AdguardTeam/AdguardFilters)
  Mobile Ads, Tracking Protection and Mobile App Banners filters (the shorter
  versions AdGuard makes for iPhones), [HaGeZi's](https://github.com/hagezi/dns-blocklists)
  Fake (scam and fake sites), Gambling mini and Multi PRO mini (without the
  sites EasyList and EasyPrivacy already block), [uBlock Origin's](https://github.com/uBlockOrigin/uAssets)
  own filters (ads and privacy, as one list; its script fixes can't carry
  over) and [malware-filter's](https://gitlab.com/malware-filter/urlhaus-filter)
  Online Malicious URL Blocklist (from URLhaus; its whole-site version). Converted like EasyList,
  without generic hiding rules. Listed under `extraLists`, each with its
  `license`; apps download one only once it's turned on. Not under
  `optionalLists`: app builds before these download every optional list and
  attach any they don't know, which would have turned them all on.
- `adult.json` – [HaGeZi's NSFW](https://github.com/hagezi/dns-blocklists)
  as a sorted JSON array of domains (each counts for its subdomains), without
  the everyday sites in `adult-allow.txt`. Not a content blocker: Lens checks
  a site against it on the phone before saving a visit to history. Listed
  under `domainLists` (its `rules` is the number of domains), which older
  app builds don't read. Apps download it; they don't bundle it.
- `adwall.json` – sites with Ad-Shield, whose "An ad blocker is preventing this
  page from loading" screen no block list can stop, as a sorted JSON array of
  domains (each counts for its subdomains): the names in
  [tinyShield's](https://github.com/FilteringDev/tinyShield) public list
  (MPL-2.0), and none of its code. Not a content blocker: Lens uses its own small
  fix on these sites. Listed under `siteLists` (its `rules` is the number of
  domains), which older app builds don't read. Apps download it; they don't bundle it.
- `youtube.json` – the parts of YouTube's data Lens takes out, as a JSON array
  of names (`adPlacements`, `playerResponse.playerAds`...), from the YouTube rules
  in [uBlock Origin's](https://github.com/uBlockOrigin/uAssets) and
  [AdGuard's](https://github.com/AdguardTeam/AdguardFilters) lists, plus our own in
  `youtube-own.txt`. Only names, never code: only rules for `m.youtube.com` that
  name an ad's part, with no conditions (`scripts/youtube.py`). Listed under
  `pageRules`, which older app builds don't read. Apps download it; they don't
  bundle it.
- `lang-ru.json`, `lang-de.json`… – a list for sites in one language, on top
  of EasyList: [RU AdList](https://forums.lanik.us/viewforum.php?f=102) (also
  Ukrainian, Belarusian, Kazakh and Uzbek sites), EasyList Germany, Italy,
  Spanish, Portuguese, Dutch, Polish and [China](https://github.com/easylist/easylistchina),
  [Liste FR](https://forums.lanik.us/viewforum.php?f=91),
  [AdGuard's Japanese and Turkish filters](https://github.com/AdguardTeam/AdguardFilters),
  [filterslists-KO](https://github.com/FilteringDev/filterslists-KO) and the
  [Greek AdBlock Filter](https://github.com/kargig/greek-adblockplus-filter)
  (it changes every few weeks, so it may be up to 120 days old). Converted like
  EasyList, without generic hiding rules. Listed under `languageLists`, each
  with its `languages` (ISO 639 codes) and `license`; apps download only those
  for their phone's languages, and older app builds don't read the key.
- `manifest.json` – version, and each list's SHA-256, size and rule count
- `manifest.sig` – Ed25519 signature of `manifest.json`

Served at `https://lists.angelakismax.com/<file>` (GitHub Pages).

Apps should verify `manifest.sig` against their built-in public key, then each
list's SHA-256 against the manifest, before using anything.

## When a site breaks

Add an exception to `unbreak.txt` and push; it goes live on the next run (run
the workflow by hand to publish right away). A real site the pop-ups list
blocks whole goes in `popups-allow.txt` instead (it only affects that list).
An everyday site on the adult list goes in `adult-allow.txt`.

An ad EasyList misses on many sites can be hidden with a rule in `ads-own.txt`,
which is added to the ads list only and may apply to every site.

A site that needs its cookie box goes in `cookies-own.txt`, which is added to the
cookie list only.

## Safety checks

A list looks wrong if it loses more than 20% of its rules since the last
published build (50% for HaGeZi's "mini" lists, extra-multi and extra-gambling, which
swing a lot from day to day), or more than doubles, or if any rule would block the main page of a major site, if the adult list
names a major site, or if the list of Ad-Shield's sites names one of the sites that must always load. That list is held: its last published copy goes out again,
and the other lists are published as usual. If the next day's build has about the
same new size (within 10%), the change is real and goes out; a list that lost more
than half never does by itself. A list held for 3 days fails the run (after
publishing), so GitHub emails about it. What's held, since when and why is in
the `held-lists` release (`held.json`). Run the workflow with **force** to publish
every list as built after checking.

To undo a bad build, run the workflow with **rollback_to** set to an earlier
release tag (e.g. `lists-202609270417`); that build goes live again.

## What's included

Network blocking rules and site-specific element hiding. For the ad and privacy
lists, generic element-hiding rules (`##selector` with no domain) are left out:
they apply thousands of selectors to every page, which slows pages down and
breaks more than it fixes. The cookie list keeps them, since generic rules are
how it finds consent banners on any site, and so does the annoyances list.

## Signing

`scripts/keygen.swift` makes a key pair. The private key is stored only in the
`SIGNING_KEY` Actions secret; the public key is built into the app. Replacing the
key requires an app update with the new public key.

## License

The lists are derived from EasyList and EasyPrivacy, available under the same
terms: [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/) (EasyList
is dual licensed with GPLv3). The annoyances list is derived from Fanboy's Annoyance
List and the cookie list from the EasyList Cookie List, both
[CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). The pop-ups list is derived from
HaGeZi's Pop-Up Ads, and the adult list from HaGeZi's NSFW, [GPL-3.0](https://www.gnu.org/licenses/gpl-3.0.html). `youtube.json` is derived from uBlock Origin's and AdGuard's lists, GPL-3.0 too. `adwall.json` is derived from tinyShield's list of sites and available under the same terms, [MPL-2.0](https://www.mozilla.org/MPL/2.0/). The build scripts are MIT licensed.

## The App Store's build (for Lens's TestFlight testers)

`app-store.json` (`{"build": 18}`) names the newest Lens build on the App Store. The manifest carries it as `appStore.build`, signed with the rest, and Lens's TestFlight copies ask their testers to move to the App Store once it has caught up with their build. Update it when a version is released; without the file, the field is left out and nobody is asked.

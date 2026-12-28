# AO3 Browser

Read Archive of Our Own on your reMarkable, no account needed, and save any work to your
library as an EPUB. An e-ink-friendly take on [CO3](https://github.com/tbvns/CO3).

![Works list](docs/screenshot-list.png)

## What it does

- Browse recent AO3 works, a page at a time.
- Filter the way AO3's own filters work: sort order, rating, fandoms, tags to include and
  exclude, archive warnings, and complete works only. Tag and fandom names are picked from
  AO3's suggestions as you type.
- Mature and Explicit works are hidden by default; tick **Show mature works** on the filter
  page to include them.
- Tap a work to see its details: rating, warnings, tags, summary and stats.
- **Save to library** turns the work into an EPUB and puts it in your library — by default the
  *AO3* folder. Tap **Save to folder** on a work to pick another folder (`/` makes
  subfolders); the choice is remembered. No restart needed.

The adult content warning is handled automatically.

## Requirements

- A reMarkable tablet with [AppLoad](https://github.com/asivery/rm-appload). Paper Pro,
  Paper Pro Move and Paper Pure (aarch64) are what's been tested; the reMarkable 1 / 2
  (armv7) build is included but untested.
- For saving to the library: `librarian` and `xovi-message-broker` (both are in Vellum:
  `vellum add librarian xovi-message-broker`).

## Install

Copy `manifest.json`, `icon.png`, `resources.rcc` and `backend/entry` into
`/home/root/xovi/exthome/appload/ao3-rm/` on the tablet, then **Reload** in the AppLoad menu
(or reopen AppLoad). `./release.sh <version>` builds that folder up as a zip.

## Notes

- Browsing works without `librarian`; only **Save to library** needs it.
- Filters and the last page stay as you left them when you reopen the app.
- AO3 rate-limits busy clients. If it asks you to wait a minute, that's why.
- No login, kudos, comments or bookmarks — reading and saving only.

## Building

```sh
./build.sh arm64      # dist-arm64/ao3-rm (Paper Pro, Move, Pure)
./build.sh armv7      # dist-armv7/ao3-rm (reMarkable 1 / 2, untested)
./release.sh <ver>    # both zips + sha512
```

## Credits

Icons by [Lucide](https://lucide.dev). The app icon uses the AO3 logo. Archive of Our Own
is a service of the Organization for Transformative Works; this app is unofficial.

## Licence

MIT — see `LICENSE`.

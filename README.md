# AO3 Browser for reMarkable

Browse [Archive of Our Own](https://archiveofourown.org) on a reMarkable tablet without an
account: read listings, narrow them down with AO3's own filters, look up a work's info, and
save any work straight into the tablet's document library as an EPUB.

A simplified, e-ink-friendly take on [CO3](https://github.com/tbvns/CO3), built as an AppLoad
app with a Go backend.

![Works list](docs/screenshot-list.png)
![Filter screen](docs/screenshot-filter.png)
![Work info](docs/screenshot-work-info.png)

## Requirements

| | |
|---|---|
| Tablet | reMarkable Paper Pro, Paper Pro Move or Paper Pure (aarch64) |
| Firmware | reMarkable OS 3.29.1.0 tested (AppLoad 0.6.0 supports 3.28.x–3.29.x) |
| Vellum packages | `appload` (required), `librarian` + `xovi-message-broker` (for **Save to library**) |
| Network | reachable `archiveofourown.org` (no VPN blocking AO3's bot wall) |

Install everything with:

```sh
vellum add ao3          # pulls appload, librarian, xovi-message-broker as dependencies
vellum add librarian xovi-message-broker   # or add those first if you only want Save to library
```

Tested on a Paper Pro Move (OS 3.29.1.0, appload 0.6.0, librarian 0.4.4, xovi-message-broker
19.0.1). The same build is used on the Paper Pro.

## Usage

Open **AO3 Browser** from the AppLoad menu. The app opens on the most recently updated works
across AO3, 20 per page.

### Browse and page

- The list scrolls in the e-ink *Animation* mode (fast partial updates) and repaints the
  area in full quality when you stop scrolling, which clears the ghosting.
- **‹** / **›** at the bottom flip pages (greyed when there is no next/previous page).

### Filters (the Filter button)

- **Sort**: Latest / Kudos / Words / Hits.
- **Rating**: Any / General / Teen / Mature / Explicit (AO3 ids 10–13).
- **Fandoms**, **Include tags**, **Exclude tags**: any number of entries, shown as chips with
  an ✕ to remove. The add buttons open a field that searches AO3's tag autocomplete as you
  pause typing (e.g. `Herm` → Hermitcraft SMP, Moby Dick – Herman Melville, …) and lists the
  matching canonical tags to tap. **Add** also accepts exactly what you typed, for names that
  are not in the list.
- **Archive warnings**: multi-select — No Archive Warnings Apply, Creator Chose Not To Use,
  Graphic Depictions Of Violence, Major Character Death, Rape/Non-Con, Underage.
- **Complete works only**.
- A tag page (if the listing is a tag) with a **Clear tag** button.

Filters are sent to AO3 as the same query parameters its own forms use, and the current page's
filter state is echoed back by the backend so the header always matches what was fetched.

### Work info

Tapping a work shows the work info screen: title, author, rating, warnings, category,
completion, stats (words, chapters, kudos, date), summary, then the FANDOMS, RELATIONSHIPS,
CHARACTERS and OTHER TAGS as plain text. **Save to library** downloads the work and adds it to
the tablet's library.

### Save to library

- Downloads `/downloads/<work id>/work.html` (AO3's EPUB download has been disabled during the
  current outage, so the app builds its own EPUB 3 — `mimetype`, `container.xml`,
  `content.opf`, `toc.ncx`, `nav.xhtml`, `chapter.xhtml`).
- Imports it through **rm-librarian** over the **xovi-message-broker** pipes:
  `>eensureFolder:AO3` then `>eimportDocument:<path>,AO3`. No xochitl restart is needed; the
  document appears in the **AO3** folder of the library immediately. The EPUB is named after
  the work, which becomes the document name.
- The built EPUB is cached at `~/.cache/ao3-rm/<work id>/<title>.epub`.

### Adult-content gate

The whole app runs cookie-jar-ed and passes AO3's adult-content gate automatically
(`?view_adult=true` + the `view_adult` cookie): there is no blocked work page.

### Errors and offline

- No connection: the list area shows **Can't connect to AO3** and a **Try again** button
  (the raw URL is never shown).
- AO3 rate-limits after a burst of requests (HTTP 429): the app says so and keeps the last
  listing on screen; the in-memory page cache serves back/forward navigation.
- Anything else from AO3 (503, bot wall) is reported in the header line.

## What it does not do

- No login, kudos, comments, bookmarks, subscriptions or posting.
- No AO3 EPUB/PDF download (see above).
- Not built or tested for reMarkable 1 / 2 (armv7) — aarch64 only for now.

## State and paths

| Path | Contents |
|---|---|
| `~/.config/ao3-rm/state.json` | last browse state (tag, rating, sort, include/exclude/fandom tags, warnings) so the app reopens where it left off |
| `~/.cache/ao3-rm/<id>/<title>.epub` | EPUBs built for Save to library (transient) |

## How it talks to AO3

- **Bot wall**: AO3 429s a bare User-Agent; the client sends a full set of browser headers
  (`setAO3Headers`), takes gzip, and uses a cookie jar.
- **Filters**: the same query parameters AO3's own forms use — `work_search[rating_ids][]`,
  `work_search[complete]=T`, `work_search[sort_column]=…`, `work_search[other_tag_names]`,
  `work_search[excluded_tag_names]`, `work_search[fandom_names]`,
  `archive_warning_ids[]` (tag pages nest the rating/complete/warning filters under
  `include_work_search[…]`; tags/fandoms stay `work_search[…]`).
- **Autocomplete**: `GET /autocomplete/{fandom|tag}?term=<q>` (JSON `[{id,name}]`).
- **Listings**: parsed from the HTML of `/works/search` / `/tags/<tag>/works`; the adult gate
  is passed with `?view_adult=true`.

## Development

```
manifest.json / icon.png / resources.rcc   AppLoad app (id "ao3-rm", name "AO3 Browser")
ui/main.qml                                QML frontend (list, filters, work info, tag entry)
ui/icons/*.svg                             Lucide icons (check, x, chevrons) bundled via application.qrc
backend/main.go, main_test.go              Go backend (AppLoad socket protocol, AO3 client, EPUB builder)
build.sh                                   ./build.sh [amd64|arm64]
run-pc.sh                                  appload-run wrapper for the PC harness
packaging/VELBUILD                         Vellum package definition
release.sh                                 builds the release zip (ao3-<ver>-arm64.zip)
```

### Build and test

```sh
./build.sh              # dist-pc/ao3-rm (amd64) for the appload-run harness
./build.sh arm64        # dist-arm64/ao3-rm (aarch64) for the tablet
cd backend && AO3_SAMPLE_DIR=<saved ao3 html> go test ./...   # parser/EPUB/FIFO unit tests
cd backend && AO3_LIVE=1 go test -run AutocompleteLive ./...  # live AO3 autocomplete check
./run-pc.sh --size 700x900 --screenshot shot.png
```

On a desktop the harness also takes `--control <socket>`; send `tap X,Y`,
`stroke X1,Y1:X2,Y2`, `screenshot FILE`, `quit` with `appload-run --send <socket> …`.

### Deploy to a tablet

```sh
tar cf - -C dist-arm64 ao3-rm | ssh root@<tablet> \
  'rm -rf /home/root/xovi/exthome/appload/ao3-rm && tar xf - -C /home/root/xovi/exthome/appload && chown -R root:root /home/root/xovi/exthome/appload/ao3-rm'
```

Then close and reopen the app (or **Reload** in the AppLoad menu) — rescanning `exthome` is not
automatic.

### Release

```sh
./release.sh 1.0.0      # -> release/ao3-1.0.0-arm64.zip + sha512
```

Upload the zip to a GitHub release tagged `v1.0.0` and put its sha512 into
`packaging/VELBUILD` (see the file for the fields Vellum wants).

## Notes for maintainers

- **QML tap handlers in overlapping layers do not block each other**: with an overlay open a tap
  also hits the layer beneath, so every layer below an overlay is `enabled: !root.showFilter &&
  !root.showDetail` (that includes the header's Filter button, whose corner overlaps the
  overlay's Close button).
- **e-ink refresh**: the list and the work-info scroll are wrapped in xochitl's
  `ScreenModeItem` (`xofm.libs.epaper`): `Animation` while moving, `Content` once stopped.
- **Icons**: Lucide SVGs have `stroke="currentColor"`, which Qt SVG does not resolve — the
  bundled copies use concrete black/white strokes.
- **librarian replies** on `/run/xovi-mb-out` have no trailing newline and the writer closes the
  pipe: read until EOF with data, not until `\n`.
- **EPUB version**: retagged as EPUB 3 (nav document + `dcterms:modified`) after EPUB 2 output
  was converted to fixed pages without the text-settings menu.

## Credits and licence

- AO3 is a service of the Organization for Transformative Works. This app is unofficial and
  not affiliated with the OTW. The icon uses the AO3 logo.
- Icons: [Lucide](https://lucide.dev) (ISC).
- Code: MIT — see `LICENSE`.

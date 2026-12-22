# AO3 for reMarkable

A reMarkable AppLoad app: browse Archive of Our Own without an account, filter by
rating / completeness / sort / tag, and save any work into the tablet's own document
library as an EPUB (via rm-librarian, no xochitl restart).

A simplified take on [CO3](https://github.com/tbvns/CO3) for e-ink.

```
manifest.json / icon.png / resources.rcc   AppLoad app (id "ao3-rm", name "AO3")
ui/main.qml                                QML frontend (list, filters, detail)
backend/main.go, main_test.go              Go backend (AppLoad socket protocol)
build.sh                                   ./build.sh [amd64|arm64]
run-pc.sh                                  appload-run wrapper (PC harness)
```

## What it does

- **Browse**: latest works across AO3 (most recently updated), 20 per page, page by page.
- **Tag drill-down**: tap any tag on a work (in the detail view) to list that tag's works;
  filters stay applied. Clear the tag from the Filter screen.
- **Filters** (Filter button):
  - sort: Latest / Kudos / Words / Hits
  - rating: any / General / Teen / Mature / Explicit (AO3 ids 10/11/12/13)
  - fandoms, include tags, exclude tags — any number, each a chip with an ✕ to remove;
    the add buttons open a field that searches AO3's tag autocomplete and lists matches to
    pick (typing + Add also accepts the text as-is), using xochitl's native keyboard
  - archive warnings (multi-select: No Archive Warnings Apply, Creator Chose Not To Use,
    Graphic Depictions Of Violence, Major Character Death, Rape/Non-Con, Underage)
  - complete works only
  - current tag (shown with a Clear tag button)
  - listing scrolls in the fast e-ink Animation mode, repainted in Content when it stops
- **Detail view** ("work info"): title, author, rating, warnings, category, completion,
  stats, summary, then fandoms / relationships / characters / other tags as plain text.
- **Save to library**: downloads `/downloads/<id>/work.html`, wraps the XHTML in a small
  EPUB 2 (mimetype, container.xml, content.opf, toc.ncx, chapter.xhtml), and hands the
  file to the reMarkable document library.

## How it talks to AO3

- Browser-like headers are required: AO3's bot wall 429s a bare UA. Headers are in
  `setAO3Headers`.
- The adult-content gate is passed automatically: every listing/work page request uses a
  cookie jar and download pages need no gate; works opened directly use `?view_adult=true`.
- Filters use the same parameters as AO3's own forms:
  - global search (`/works/search`): `work_search[rating_ids][]=<id>`,
    `work_search[complete]=T`, `work_search[sort_column]=kudos_count|word_count|hits|revised_at`,
    `work_search[sort_direction]=desc`
  - tag pages (`/tags/<tag>/works`): rating filter nests under `include_work_search[...]`
    (a `work_search[rating_ids]` there is a "syntax error" page).
  - include/exclude tags: `work_search[other_tag_names]` and
    `work_search[excluded_tag_names]`, comma-separated names — these stay `work_search[...]`
    on tag pages too. Lowercase names match (`fluff` finds Fluff); an unknown tag just
    gives "no results", it is not an error.

## Text entry

Tag/fandom entry is a focused `TextInput` — xochitl's native keyboard comes up for it
(AppLoad's own virtual keyboard is only wired for external/QTFB apps). As you type (350 ms
pause) the backend calls AO3's `/autocomplete/{fandom|tag}?term=` and shows matching
canonical tags to tap.

## Icons and assets

Lucide SVGs in `ui/icons/` (check, x, chevron-left/right — `currentColor` rewritten to
black/white since Qt SVG doesn't resolve it), bundled via `application.qrc`.
`icon.png` is the AO3 logo (white) on the AO3 burgundy rounded square.
- AO3 rate-limits aggressively (HTTP 429 after a handful of quick requests). Listing
  pages are cached in memory for the session; a 429 is surfaced to the UI as
  "AO3 is rate-limiting this tablet — wait a minute and try again".

## Saving into the library (rm-librarian)

Needs two xovi pieces on the tablet (both in Vellum):
`xovi-message-broker` (FIFOs `/run/xovi-mb`, `/run/xovi-mb-out`) and `rm-librarian`
(`extensions.d/librarian-aarch64.so`). Protocol used from the Go backend:

```
>eensureFolder:AO3                       -> folder UUID
>eimportDocument:/path/<title>.epub,AO3  -> document UUID
```

The EPUB file is named after the work title because rm-librarian strips `.epub` and uses
the file name as the document name. Files go to `~/.cache/ao3-rm/<work id>/<title>.epub`.
No xochitl restart is needed — the document appears in xochitl's library immediately.

## State and paths

- `~/.config/ao3-rm/state.json` — last browse state (tag, rating, complete, sort), so the
  app reopens where it left off.
- `~/.cache/ao3-rm/<id>/<title>.epub` — downloaded/built EPUB files (transient).

## Build and test

```sh
./build.sh            # dist-pc/ao3-rm (amd64) for the appload-run harness
./build.sh arm64      # dist-arm64/ao3-rm (aarch64) for Paper Pro / Move
cd backend && AO3_SAMPLE_DIR=<dir with saved AO3 html> go test ./...
./run-pc.sh --size 700x900 --screenshot shot.png
```

On the shared bot desktop the harness supports `--control /tmp/ao3.sock` and
`appload-run --send /tmp/ao3.sock tap X,Y | stroke X1,Y1:X2,Y2 | screenshot file | quit`.

## Deploy to a tablet

```sh
tar cf - -C dist-arm64 ao3-rm | ssh root@<tablet> \
  'rm -rf /home/root/xovi/exthome/appload/ao3-rm && tar xf - -C /home/root/xovi/exthome/appload && chown -R root:root /home/root/xovi/exthome/appload/ao3-rm'
```

Then tap **Reload** in the AppLoad menu (rescanning `exthome` is not automatic).

## QML gotcha learned here

TapHandlers in overlapping layers do not block each other: with an overlay open, one tap
fires the overlay's handler *and* the list delegate underneath. The lower layers
(`list`, `pager`, empty state) are therefore `enabled: !root.showFilter && !root.showDetail`.

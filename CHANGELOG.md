# Changelog

## Unreleased

## 1.0.5 (2026-12-04)

- **Browse by Folders (`librarycore.lua`, `libraryview.lua`).** Added a **Folders** switch alongside **Collections** and **Genres** on the **Collections** tab (`Collections | Genres | Folders`). Each subfolder under your Library root appears as its own visual shelf with stacked covers, book counts, search filtering, A–Z strip navigation, and per-folder sort/view memory — ideal if you organize your books into one folder per genre or category. Books sitting directly in the root folder are grouped under **Root** at the end.
- **Refined button & chip design (`libraryview.lua`, `librarytile.lua`).** Footer icon buttons (`☰`, cover size, layout toggle, and active page arrows) and the header `Log` button now sit on soft, cohesive rounded pills with hairline borders that follow your active Colorsoft palette (or clean neutral grayscale in Monochrome / Library-only mode), paired with softer unselected filter and shelf chips for stronger active/inactive hierarchy. Thanks to u/Few_Hotel7407 (Reddit).

## 1.0.4 (2026-12-03)

- **Keep SimpleUI's bottom navigation bar visible in Library GUI (`librarysimpleui.lua`, `libraryview.lua`).** When **Use as SimpleUI library page** is on and SimpleUI's bottom bar is enabled, Library GUI now docks SimpleUI's own native bottom bar right below the Library footer (highlighting **Library GUI** as the active tab, and reserving its height so nothing overlaps). Tapping **Home**, **History**, **Favorites**, or any other SimpleUI tab closes the Library and switches directly to that tab in one tap — no more `☰ → Close Library` detour. When SimpleUI's navpager arrows are enabled, they turn Library pages too. Zero impact when SimpleUI is absent or the setting is off. Thanks to u/Few_Hotel7407 (Reddit).

## 1.0.3 (2026-12-02)

- **In-plugin updater now checks GitHub Releases (`libraryupdate.lua`).** Switched **☰ → Updates** from the old GitLab endpoint (which stopped at v0.8.1) to `voantony/koreader-library-gui` on GitHub Releases, reading `library.koplugin-v<version>.zip` and its SHA256 directly from the published release notes so future updates install directly on-device.
- **Gestures menu shortcut fix (`librarygestures.lua`).** Restored `Gestures.menuPath` so opening KOReader's gesture manager from the Library's Gestures menu works reliably, and registered `spec/librarygestures_spec.lua` in the test suite (`1076 passed, 0 failed`).

## 1.0.2 (2026-12-02)

- **Library view only mode.** One master toggle (in the Library's ☰ menu and under ☰ → Library / Tools → More tools → Library) for users who want only the clean, metadata-based Library view without any broader KOReader UI skinning or reader overrides. Turning it on keeps the **Library book icon** in KOReader's stock top menu bar, moves all plugin menu items out of stock **☰** into **Tools → More tools → Library** (so **Exit** stays on page 1), switches the Library view to stock monochrome grayscale without Cover Vivid Boost, hides the header `Log` button and Reading Log home redirect, and leaves KOReader's stock top tap, reader status bar, Controls panel, Book Finished modal, and sleep screen completely untouched — all non-destructively so toggling it off restores your saved choices.
- **Put Library menu in Tools → More tools.** Independent toggle (auto-enabled in Library view only mode) that moves the Library submenu and reader shortcuts out of KOReader's stock **☰** menu into **Tools → More tools**, keeping **Exit** on page 1 even when using all v1.0 features. Thanks to r/koreader community feedback.

## 1.0.1 (2026-12-02)

- **A–Z strip letter style (Bold / Regular / Small).** In the Library's ☰ → **A–Z** dialog and under ☰ → Library → **A–Z letters**. **Bold** (the default) keeps the original look; **Regular** drops the bold weight; **Small** uses a smaller, non-bold face while keeping the exact same wide touch target for tapping and dragging. Existing settings stay on Bold until you switch. Thanks to r/koreader community feedback.

## 1.0.0 (2026-12-02)

Colorsoft / Kaleido 3 Reading OS release — seven major pillars built on top of KOReader while keeping monochrome e-ink screens and v0.8.1 settings fully intact.

- **Colorsoft / Kaleido 3 theme engine & Cover Vivid Boost (`librarytheme.lua`, `librarycovers.lua`).** Auto-enabled subtle jewel-tone colour accents (`theme_mode = "auto"`, palettes **Colorsoft** teal/amber/rose, **Forest**, **Terracotta**, **Ocean**, and **Monochrome**) on colour screens; B&W screens and night mode stay pure grayscale. Progress bars, Read/New badges, active tabs/chips, Controls sliders/toggles, Reading Log rings, A–Z scrubber highlight, and active reader-bar tiles all follow the active theme. **Cover vivid boost** (**Auto** / **Off** / **Subtle** / **Vivid**) gently lifts colour cover saturation without tinting B&W covers, stored under profile-scoped cache keys. Configurable in the Library's ☰ → **Theme** and under ☰ → Library → **Theme**.
- **Editorial Book Details card & 1–5 star ratings (`librarydetails.lua`, `librarycore.lua`, `libraryindex.lua`).** Rounded two-column editorial card with a cover-sampled adaptive accent CTA pill (`Continue` / `Open`), interactive 1–5 star ratings saved back to KOReader's `summary.rating` (preserving status and notes, cached in `CACHE_VERSION = 4`), compact metadata pills (`EPUB · 312 pages · 420 KB`) plus relative Last read time, clickable author/series/genre/collection links, full-width paged synopsis, and rounded bottom action pills.
- **Book Finished celebration & Next-Up modal (`libraryfinished.lua`).** Shown when you finish a book (toggleable via ☰ → Library → **Book finished celebration**): displays reading time, pages and pace, an interactive 1–5 star rating row, a one-tap **Read next** card for the next book in the series (or a smart unread pick), and **Back to Library**.
- **Sleep Screen Studio & Smart Discovery widgets (`librarysleep.lua`, `librarywidgets.lua`).** Four sleep screen modes under ☰ → Library → **Sleep screen**: **Off**, **Book cover**, **Cover + progress** (live progress & time-left banner refreshed on suspend), and **Reading stats card** (streak, weekly hours, current book cover & progress). Adds three new smart home widgets: **Next in series**, **Finish tonight** (short books or books near completion), and **Forgotten gems** (dusty unread books).
- **Multi-Profile Reading Presets (`libraryreadability.lua`, `libraryreaderpanel.lua`).** One tap on **Readability** in the top reader bar stays the instant Readability / Undo toggle; holding **Readability** (or opening ☰ → Library → **Reading presets**, or Dispatcher action `library_reading_presets`) opens the preset picker with **Daylight Crisp**, **Bedtime Warm**, **Comic / Manga** (every-page full refresh + bright cool light, works on PDFs/comics too), **Save current as Custom**, and **Restore original settings** (preserving manual edits made afterward).
- **QR Wi-Fi "Send to Reader" (`librarytransfer.lua`).** Local on-device HTTP upload server under ☰ → **Receive books over Wi-Fi** (and ☰ → Library) showing a scannable QR code and LAN URL with a one-time `/dev/urandom` token, drag-and-drop mobile/desktop web drop page, atomic `.part` file writes with cleanup, auto-rescan on arrival, and automatic 10-minute idle shutdown.
- **Color Highlights & Notes Hub (`libraryhighlights.lua`).** Full-screen hub accessible from the Library's ☰ menu, ☰ → Library → **Highlights**, and Dispatcher (`library_highlights`). Aggregates highlights and notes across your library with colour-coded accent bars (yellow, green, blue, pink, orange, gray), filter chips, live search, book jump-to-page, and Markdown export.

## 0.8.1 (2026-11-28)

- **SimpleUI library page.** Off by default, including for a Library saved before this setting. ☰ → Library → **Use as SimpleUI library page**, and the same switch in the Library's ☰ menu. When SimpleUI is installed, Library GUI adds a navigation action named **Library GUI**. SimpleUI's own Library tab cannot be removed by another plugin, so it stays until you take it off the bar: SimpleUI's settings (the gear, or hold the bar) → **Bars** → **Navigation Bar** → **Tabs**, remove **Library**, and add **Library GUI**. Leave **Home** where it is. A Reading Log module on that home page stays. Nothing is registered when SimpleUI is not installed. Thanks to u/Aladris666 (Reddit), who asked for this.

## 0.8.0 (2026-11-27)

- **Reading log.** An optional home page, off until you choose it. ☰ → Library → **Home page** is **Library** (the default, including a Library saved before this setting) or **Reading log**. **On startup** and **After closing a book** are unchanged. The page is black on white with grey secondary text. Continue reading is a **cover row** (covers, a thin rail, and the percent) unless **Continue reading** is set to **Card**. **Stats style** defaults to **Standard**: a boxed This week tile with rings, the week totals, two average figures, and the streak. A yearly goal bar and a daily-goal arc show only when those settings are on. **Minimal** is one boxed strip of three figures. **Detailed** puts an activity box beside a compact week tile and adds a Today / Month / Year switch. **Yearly book goal** is off until chosen. A finished book counts for that year when its sidecar says complete and `summary.modified` falls in the year. That time is when the sidecar was written, not a separate finish date, and a finished book with no time is skipped. The page reads KOReader's `page_stat_data` directly, bounded to this year or the last 120 days. If that database is missing, Continue reading stays and a note says **Turn on Reading statistics**. **Reading log provider** is unchanged. Thanks to u/Aladris666 (Reddit) for the idea. The layout follows the shape of SimpleUI's home (GPL-3.0) and stevenzamora1/reading-log's Today page (AGPL-3.0); the code is original.

## 0.7.9 (2026-11-12)

- **Left-edge brightness.** Off by default, including for a Library saved before this setting. A vertical swipe on the left edge no longer sets the frontlight unless **Left-edge brightness** is on. The switch is in the Library's ☰ menu next to Gestures, inside that Gestures list, and under ☰ → Library next to Gestures. Off, that edge does whatever the file browser or the Left edge gesture says. A gesture set to Brightness still slides the light when the setting is off. A slide already underway still finishes. Warmth on the right edge is unchanged.

## 0.7.8 (2026-11-11)

- **Status bar text.** In the Library's ☰ menu, and under ☰ → Library → **Status bar text**. **Small** (the default) is the original status-bar face. **Match clock** uses the same size and weight as the battery-icon clock. The battery symbol stays KOReader's icon. A saved settings table with no `status_bar_size` key stays Small, and the rest of that table is left as it was. Thanks to @drkhn1234 (#16).
- **Filter expands shelf.** In the Library's ☰ menu, and under ☰ → Library. On (the default, which is how v0.7.7 worked): choosing Unread, Reading, or another filter hides the widgets so the book list can use that space. Off: a filter leaves the shelf expanded or collapsed exactly as it was. A saved settings table from v0.7.7 has no such key, and keeps the old behaviour. Thanks to @drkhn1234 (#11).
- **Widget covers.** In the Library's ☰ menu, and under ☰ → Library → **Widget covers**. **Compact** (the default) is the original 120-pixel cap, so an update looks the same as v0.7.7. **Fill** grows the covers to the space under the widget title, still at the cover's usual shape. A saved settings table with no `widget_covers` key stays Compact, and its view and per-shelf memory are left as they were. Thanks to @drkhn1234 (#12).
- **A–Z when short.** In the Library's ☰ menu, and under ☰ → Library. **One side** (the default, the v0.7.7 column on the right), **Auto** (split #–M and N–Z only when one column is too short), or **Always split**. The minimum letter size still does not change how tall the shelf is. A saved settings table with no `az_layout` key stays One side, and its view memory is left alone. Thanks to @drkhn1234 (#14).
- **Letter tap keeps shelf expanded.** Off by default: tapping a letter collapses an expanded shelf, as turning the page does. On, the shelf stays expanded. Swipe up to expand works after a letter tap either way. That stuck gesture was a bug. Thanks to @drkhn1234 (#15).
- **Tabs along the bottom.** Books, Collections, Authors and Series can sit under the footer, where a thumb reaches them on a Kindle. The choice is in the Library menu and in ☰ → Library. It is off by default: the row stays under the search bar, next to the filters, and the bottom row stays the page controls. The widgets and the filters do not move with it. A saved settings table with no `tab_row` key stays at the top, and its view and per-shelf memory are left as they were. Thanks to @drkhn1234 (#17).
- **Layout button.** In the Library's ☰ menu, and under ☰ → Library → **Layout button**. **Classic** (the default, which is how v0.7.7 cycled) is cover grid, list, compact, and compact in two columns. **Layouts only** is cover grid, list, and a two-column list, and that tap does not change the row size. Compact, Cover only, and List · 2 columns stay in the view menu either way, and the size button still reaches small, medium, and large on whatever layout is showing. The size button always steps large, then medium, then small. The old jump from the largest covers straight to the smallest was a bug, so it is not a setting. A saved compact or compact-two-column layout, and a saved column count of 3, 4, or 5, are kept. An unknown view name becomes the cover grid. Thanks to @drkhn1234 (#13).
- **Settings backup.** Before the in-plugin updater installs a new version, it copies the Library settings to KOReader's settings folder as `library_plugin_settings.backup.YYYYMMDD-HHMMSS.lua` and keeps the last three. ☰ → Library → **Settings backup** can write one now, restore a copy (pick it, then confirm), or reset the Library settings to the defaults (confirm; a backup is written first). A restore checks the file and runs the usual settings migrations. The plugin saves through KOReader's settings and flushes them. It does not edit `settings.reader.lua` itself.

## 0.7.7 (2026-11-11)

- **Author, then year.** A sort just after Author, in the footer picker and the ☰ menu. Books are ordered by the first author (unknown authors last), then by publication year, oldest first. A book with no year follows that author's dated books. The same title, then the file path, breaks a tie. The year is Calibre's publication date when the library has one (the 0101-01-01 placeholder is ignored), otherwise a date KOReader already stored, otherwise the year in an EPUB's OPF. The A–Z strip follows the author, as it does for Author. Rows that show a sort date show that year. Thanks to Antony, who asked for this.

## 0.7.6 (2026-11-11)

- **KOReader version check.** A release can declare the KOReader it needs with a `Requires KOReader: v2025.04` line in the release notes, next to the `SHA256:` line. The updater reads that before it downloads. If this KOReader is older, it does not download or install, and it does not update KOReader. **Check for updates now** and **Notify me** say that Library GUI vX needs that KOReader or newer, and to update KOReader from its own updater (Tools or the menu > Update). **Install quietly** skips the download and shows the same note the next time Updates is opened. A dev build such as `v2025.04-42` counts as newer than the `v2025.04` tag. A release with no such line, or a version that cannot be parsed, is installed as before.

## 0.7.5 (2026-11-10)

Reported by u/ucsilahsor on Reddit.

- **Straight back to the Library.** Closing a book that was opened from the Library, or when the Library is the home screen, paints the Library first. KOReader's file browser stays underneath and is not shown on the way. One full-screen refresh clears the ghost of that file browser on a colour e-ink screen such as the Kindle Colorsoft. Thanks to u/ucsilahsor, who reported the flash on Reddit.
- **After closing a book.** In the Library's ☰ menu, and under ☰ → Library: **Return to Library** (the default, above) or **Return to file browser** (KOReader's file browser, and the Library stays closed). Choosing Library from inside a book still opens it.
- **On startup.** **Open Library** or **Resume last book**. Resume last book uses KOReader's Start with set to the last file. If KOReader opens that book, the Library is not drawn on top of it.

## 0.7.4 (2026-11-10)

Reported by u/ucsilahsor on Reddit.

- **Duplicate books.** The same file is one book. A symlink, a second path onto it, `/mnt/us` and `/mnt/base-us`, and a capitalisation difference on those volumes used to show up as separate tiles, each with its own progress. **Merge copies of the same book** (on, in ☰ → Library) also folds several formats or folders of one work into one tile: the same title and authors, or the same Calibre id. The copy you have started is kept, then the one you read last, then EPUB, AZW3, MOBI, PDF. Long-press the tile: the details card lists the other copies, and each one opens that file. Turn the setting off to see every format again. The same file is still listed only once.
- **Files that are not books.** The grid was filling up with notes, readme files, exported highlights and folders from code and the device (`latest-captures`, `launchers`, `annotations`, and the like). Hidden folders, `.sdr` sidecar folders, KOReader's own folders, and common code and system folders (`node_modules`, `.git`, `build`, `venv`, `__pycache__`, `system`, `Android`, and others) are not scanned. EPUB, PDF, MOBI, AZW, AZW3, KFX, FB2, DjVu, CBZ, CBR, CB7, DOCX, RTF and CHM stay. TXT, HTML, Markdown and JSON are off until **Show plain text and web files** is on. Exported highlight and annotation files stay hidden either way. **Folders to skip** edits the folder-name list; clear it and save to put the default list back. The next time the library is opened, the new defaults apply. Nothing has to be switched on by hand.
- **Counts.** All, Unread, Reading, Barely started and Finished are counted after duplicates are folded and those files are left out. A book KOReader has marked finished (`summary.status` `complete`, including the spellings `finished` and `read`) counts as Finished, including when the sidecar was stored under `/mnt/us` and the library saw `/mnt/base-us`.
- **Menu close.** Closing a menu or a dialog over the Library leaves the Library on top and repaints the whole screen with a full flash, including the A–Z strip, the clock and the footer. A partial refresh was leaving ghosted menu text and NEW badges down the right-hand covers and the A–Z strip, and could paint the file browser through that area. Seen on a Kindle Colorsoft.

## 0.7.3 (2026-11-10)

- **Updates.** ☰ → Updates, and the same entry under ☰ → Library. **Check for updates now** looks up the latest release. A newer one shows the version and a short changelog. Update checks the published SHA256, replaces `library.koplugin` (the previous folder is kept as `library.koplugin.bak` and put back if the install fails), and offers to restart KOReader. Settings stay in `koreader/settings`. **Automatic updates** are **Notify me** until you change them (an unset choice is Notify me). **Off** turns background checks off; checking by hand still works. **Notify me** looks about once a week, only when Wi-Fi is already on, and only shows a short notice. **Install quietly** does that check and, when a newer release is found and no book is open, downloads it, checks the SHA256, installs it, and says it takes effect at the next restart. It does not turn Wi-Fi on, does not restart KOReader, and says nothing if the install fails. On a Mac, `curl -fsSL https://gitlab.com/antonyvo/koreader-library-gui/-/raw/main/tools/install.sh | bash` does the same install when a Kindle volume is mounted, or with `kpush` when that is on your PATH.

## 0.7.2 (2026-11-10)

- **Clock and battery.** Beside the search bar, three looks: **Battery icon** (the default: a bold time and a battery that fills, with a bolt while charging), **Status bar** (KOReader's own battery icon and the percentage), and **Plain text** (the original line). A saved thin-bar choice shows the battery icon. The clock follows KOReader's 12-hour clock setting, and the header rebuilds when that setting changes. Tap the clock or battery to open Controls, as before.

## 0.7.1 (2026-11-10)

- **Details card fix.** The book details card (long-press a book) crashed while drawing pages, last read, file size and path, a bug since v0.6.0. Fixed.
- README refreshed for v0.7.0 with new screenshots of the Gestures menu, Cover only, and the badges.

## 0.7.0 (2026-11-10)

File-browser gestures on the Library home, and a Gestures menu so the Library can use its own bindings. Thanks to @drkhn1234 for #9 and for saying which gestures they use on a Kindle Paperwhite 4.

- **Top menu and two-finger rotate.** A swipe down from the top edge opens KOReader's menu, the same zone the file browser uses. A two-finger swipe follows the file-browser gesture profile, including when it starts on the A–Z strip. If that gesture rotates the screen, the Library is rebuilt for the new size instead of being left laid out for the old one. The left edge still sets brightness, and warmth on the right edge is still forwarded. Page turns, the shelf swipe, and a one-finger jump on the A–Z strip are unchanged. Related to #9.
- **Gestures menu.** On the Library's ☰ button, and under ☰ → Library → Gestures. Each gesture (swipe down from the top, two-finger swipes, the screen edges, corner taps and holds, and multiswipe, pinch and spread) can stay **Same as file browser** (the default, so nothing changes), do **Nothing**, or run its own action: open KOReader's menu, rotate, brightness, warmth, open the current book, the Library menu, Controls, or turn a page. **KOReader gesture manager** opens the file-browser profile, which is what Same as file browser follows.

## 0.6.0 (2026-11-09)

Read / New badges, time left, Want to Read, and a Cover only view, on top of v0.5.0.

- **Read / New badges.** New means the book has never been opened (no sidecar and no history entry). A book you opened and left on the cover stays unmarked. Read means KOReader's doc settings say finished (`summary.status == "complete"`). On hold is unchanged.
- **Time left.** Shown on in-progress books only. A cover and a compact row put the duration next to the percent (`42 % · 2h 15m`). A list row puts it under the percent. It is computed from that book's own reading speed. If those numbers are missing, the line is hidden. Nothing is filled in with a default pace.
- **Want to Read.** A KOReader collection named Want to Read, created when you add the first book. Long-press opens the details card, which has **Add to Want to Read** / **Remove from Want to Read**. The same action is on the book's More menu. The collection then shows on the Collections tab like any other.
- **Cover only.** A new entry on the View picker (grid sizes, List, Compact, Compact · 2 columns, Cover only). Covers keep the progress row and the badges, and drop the title and author, so more of them fit. The choice is stored in the same per-shelf memory as the other layouts.
- **Details card.** Still read-only. Under the title, author and series it now lists pages, last read (`Never` when there is no opened time), file size and path. Progress, including a known time left, stays on the progress line.

## 0.5.0 (2026-11-09)

Thanks to @drkhn1234, the first outside contributor, for the issues and the mockups. Thanks to Muse for the patch behind !4.

### Home screen

- Configurable widgets above the book grid: Continue Reading, Favorites, a series, a collection, or a folder. Long-press a title to switch it. None gives the books the full height. Defaults stay the single Continue reading strip (!6, closes #1).
- The bottom-left hamburger opens the Library menu upward from that button. A hold or double-tap in that corner is left to the corner gesture; a swipe is still LiveLight or the bottom-edge gesture (!6).
- When two widgets share the top, tapping a title expands one and turns the other into a tab. Tapping again restores the pair (!7, closes #2).
- Each widget remembers its page when a book is opened, and restores it when the Library returns. The page is also saved in plugin settings, so a restart keeps it (!8).
- Recently added is a widget choice. Books are sorted by file mtime, newest first (!10).

### Filters and the A–Z strip

- Filter chips keep their full labels and scroll sideways. A chip cropped at the screen edge shows that more sit past it (!5, closes #5).
- The A–Z strip is one right-hand column, with a larger bold face and a wider hit area. When Continue reading shortens it, letters are spread with dots instead of shrinking the type. A drag still scrubs every letter (!5).
- A vertical swipe that starts in the LiveLight edge is offered to that zone. Taps and drags on the strip still pick a letter (!5).
- While the finger is down on the strip, a large letter is shown in the middle of the screen and hidden on release. Dragging uses a fast refresh of the strip and the bubble, not a full flash (!9).
- On the Library screen the A–Z strip wins. A tap, drag, or vertical swipe that starts on it picks a letter and is not offered to LiveLight. The painted column is only as wide as the letters; the hit area still reaches the screen edge and a gutter, and a cover keeps a tap that lands on it. The centered letter is cleared however the finger comes off, including a missing release, and that rectangle gets a UI refresh (#8).
- The footer Resume button is removed. The current-book cover opens that book, and a long-press shows the title and progress. With no book, the slot stays empty so the footer does not shift (#4).
- A vertical drag on the left edge sets brightness with `setIntensity` on each step, the same call as the Controls slider, and does not repaint the Library during the drag. This plugin does not ship LiveLight; warmth on the right edge is still forwarded to that plugin when the swipe starts outside the strip (#8).
- Scrubbing the A–Z strip no longer crashes. The touch area is always a rectangle with a `contains` method, including before the strip is laid out, so the first touch does not call `contains` on a plain table (!14, #8).

### Shelf, footer, search, and startup (!4)

Muse's patch, plus the review fixes on the same branch. Closes #3, #4, #6, #7, #8, and #10.

- Swipe up on the shelf hides Continue reading; swipe down brings it back (#3).
- The book you are reading has a shortcut in the footer (#4).
- Cover size and view sit beside the page arrows (#5, the footer part, already on !4).
- The search clear button hides when the query is empty, without rebuilding the text box (#6).
- An A–Z jump anchors the first matching book at the top of the page (#7).
- An installed LiveLight plugin can still take a right-edge swipe that starts outside the A–Z strip. Left-edge brightness on the Library screen is handled here (#8).
- Startup uses KOReader's Start with setting (#10).
- File-browser gestures on the library home screen are the separate, droppable commit on !4. That does not close #9.

### Docs

- Contributing guide, GitLab issue templates, a merge request template, and this changelog (!11).

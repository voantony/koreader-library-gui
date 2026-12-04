local Core = require("librarycore")
local F = require("fixtures.fake_library")

local function names(books)
    local out = {}
    for i, b in ipairs(books) do out[i] = b.name end
    return out
end

local function titles(books)
    local out = {}
    for i, b in ipairs(books) do out[i] = b.title end
    return out
end

local function library()
    local books = Core.scan(F.root, F.fs, F.is_book)
    return Core.enrich(books, F.get_props, F.get_status)
end

describe("helpers", function()
    it("splits paths", function()
        local d, n = Core.splitPath("/a/b/c.epub")
        eq(d, "/a/b"); eq(n, "c.epub")
        d, n = Core.splitPath("c.epub")
        eq(d, ""); eq(n, "c.epub")
    end)
    it("finds extensions and stems", function()
        eq(Core.extension("Emma.EPUB"), "epub")
        eq(Core.extension("README"), "")
        eq(Core.extension("archive.tar.gz"), "gz")
        eq(Core.stem("Moby Dick.pdf"), "Moby Dick")
        eq(Core.stem("README"), "README")
    end)
    it("computes relative folders", function()
        eq(Core.relativeDir("/r", "/r"), "")
        eq(Core.relativeDir("/r/", "/r/a/b"), "a/b")
        eq(Core.relativeDir("/r", "/other/x"), "/other/x")
        eq(Core.relativeDir("/r", "/rx/y"), "/rx/y")
    end)
    it("splits author strings", function()
        same(Core.splitAuthors("A\nB"), { "A", "B" })
        same(Core.splitAuthors("A; B ;A"), { "A", "B" })
        same(Core.splitAuthors("A & B"), { "A", "B" })
        same(Core.splitAuthors(""), {})
        same(Core.splitAuthors(nil), {})
    end)
    it("formats sizes", function()
        eq(Core.formatSize(0), "0 B")
        eq(Core.formatSize(1536), "1.5 KB")
        eq(Core.formatSize(9000000), "8.6 MB")
        eq(Core.formatSize(5 * 1024 ^ 4), "5120.0 GB")
    end)
end)

describe("scan", function()
    it("finds books recursively, skipping hidden, .sdr and non-books", function()
        local books = Core.scan(F.root, F.fs, F.is_book)
        same(names(books), {
            "Persuasion.mobi", "Emma.EPUB", "Moby Dick.pdf", -- names sort bytewise per folder
            "Pride and Prejudice.epub",
            "Frankenstein.fb2", "The Time Machine.epub", "The War of the Worlds.epub",
        })
    end)
    it("records folder, extension, size and date", function()
        local books = Core.scan(F.root, F.fs, F.is_book)
        local persuasion = books[1]
        eq(persuasion.folder, "Classics/Deep/Deeper")
        eq(persuasion.ext, "mobi")
        eq(persuasion.size, 300000)
        eq(persuasion.modification, 500)
        eq(books[4].folder, "")
    end)
    it("respects max_depth", function()
        local books = Core.scan(F.root, F.fs, F.is_book, { max_depth = 1 })
        for _, b in ipairs(books) do
            if b.name == "Persuasion.mobi" then error("went too deep") end
        end
        eq(#books, 6)
    end)
    it("includes hidden folders on request", function()
        local books = Core.scan(F.root, F.fs, F.is_book, { show_hidden = true })
        eq(#books, 8)
    end)
    it("stops at the limit and reports truncation", function()
        local books, truncated = Core.scan(F.root, F.fs, F.is_book, { limit = 3 })
        eq(#books, 3); eq(truncated, true)
        local _, t2 = Core.scan(F.root, F.fs, F.is_book)
        eq(t2, false)
    end)
    it("tolerates an unreadable root", function()
        local books = Core.scan("/does/not/exist", F.fs, F.is_book)
        eq(#books, 0)
    end)
end)

describe("enrich", function()
    it("falls back to the file name when the title is blank", function()
        for _, b in ipairs(library()) do
            if b.name == "Moby Dick.pdf" then
                eq(b.title, "Moby Dick")
                same(b.authors, {})
                eq(b.status, "new")
            end
        end
    end)
    it("normalises series and unknown statuses", function()
        for _, b in ipairs(library()) do
            if b.name == "The Time Machine.epub" then
                eq(b.series, "Wells Classics"); eq(b.series_index, 1); eq(b.status, "abandoned")
            elseif b.name == "Frankenstein.fb2" then
                eq(b.status, "reading")
                same(b.authors, { "Mary Shelley", "Percy Bysshe Shelley" })
            end
        end
    end)
end)

describe("sort", function()
    it("sorts by title, case-insensitively", function()
        same(titles(Core.sortBooks(library(), "title")), {
            "Emma", "Frankenstein", "Moby Dick", "Persuasion",
            "Pride and Prejudice", "The Time Machine", "The War of the Worlds",
        })
    end)
    it("sorts by author with unknown authors last", function()
        local sorted = Core.sortBooks(library(), "author")
        eq(sorted[1].authors[1], "H. G. Wells")
        eq(sorted[#sorted].title, "Moby Dick")
    end)
    it("sorts by series index inside a series", function()
        local sorted = Core.sortBooks(library(), "series")
        eq(sorted[1].title, "The Time Machine")
        eq(sorted[2].title, "The War of the Worlds")
    end)
    it("sorts by date added, newest first", function()
        local sorted = Core.sortBooks(library(), "added")
        eq(sorted[1].title, "The War of the Worlds")
        eq(sorted[#sorted].title, "Frankenstein")
    end)
    it("does not mutate the input", function()
        local books = library()
        local first = books[1]
        Core.sortBooks(books, "size")
        eq(books[1], first)
    end)
    it("uses a custom collator when given", function()
        local reversed = Core.sortBooks(library(), "title", function(a, b) return a > b end)
        eq(reversed[1].title, "The War of the Worlds")
    end)
end)

describe("group", function()
    it("groups by author, listing co-authors under each", function()
        local groups = Core.group(library(), "author")
        local keys = {}
        for i, g in ipairs(groups) do keys[i] = g.key .. ":" .. #g.books end
        same(keys, {
            "H. G. Wells:2", "Jane Austen:3", "Mary Shelley:1",
            "Percy Bysshe Shelley:1", Core.UNKNOWN .. ":1",
        })
    end)
    it("groups by status in a fixed order", function()
        local keys = {}
        for i, g in ipairs(Core.group(library(), "status")) do keys[i] = g.key end
        same(keys, { "reading", "new", "abandoned", "complete" })
    end)
    it("groups by format and folder", function()
        local fmt = {}
        for i, g in ipairs(Core.group(library(), "format")) do fmt[i] = g.key end
        same(fmt, { "epub", "fb2", "mobi", "pdf" })
        local folders = {}
        for i, g in ipairs(Core.group(library(), "folder")) do folders[i] = g.key end
        same(folders, { "", "Classics", "Classics/Deep/Deeper", "Sci-Fi" })
    end)
    it("rejects unknown groupings", function()
        local ok = pcall(Core.group, library(), "colour")
        eq(ok, false)
    end)
end)

describe("search", function()
    it("matches every word across fields, case-insensitively", function()
        same(titles(Core.search(library(), "austen EMMA")), { "Emma" })
        eq(#Core.search(library(), "wells classics"), 2)
        eq(#Core.search(library(), "romance"), 1)
        eq(#Core.search(library(), ".fb2"), 1)
    end)
    it("honours case sensitivity", function()
        eq(#Core.search(library(), "austen", true), 0)
        eq(#Core.search(library(), "Austen", true), 3)
    end)
    it("returns everything for an empty query", function()
        eq(#Core.search(library(), "   "), 7)
    end)
    it("treats magic characters literally", function()
        eq(#Core.search(library(), "H. G."), 2)
        eq(#Core.search(library(), "%"), 0)
    end)
end)

describe("summaries", function()
    it("returns recent books", function()
        same(titles(Core.recent(library(), 2)), { "The War of the Worlds", "The Time Machine" })
    end)
    it("counts statuses", function()
        same(Core.countByStatus(library()), {
            all = 7, new = 3, reading = 2, abandoned = 1, complete = 1,
        })
    end)
    it("builds list labels", function()
        local b = { title = "The Time Machine", authors = { "H. G. Wells" }, series_index = 1 }
        eq(Core.label(b), "The Time Machine — H. G. Wells")
        eq(Core.label(b, true), "1. The Time Machine — H. G. Wells")
        eq(Core.label({ name = "x.epub", authors = {} }), "x.epub")
        eq(Core.label({ title = "T", series_index = 2.5 }, true), "2.5. T")
    end)
end)

describe("Library core: grid, filters, search index, calibre, cache", function()
    local function bk(t) return t end
    local books = {
        bk{ path = "/a", name = "a.epub", title = "Emma", authors = { "Jane Austen" }, status = "complete", modification = 1 },
        bk{ path = "/b", name = "b.epub", title = "Dracula", authors = { "Bram Stoker" }, status = "reading",
            percent = 0.3, last_opened = 50, modification = 2 },
        bk{ path = "/c", name = "c.epub", title = "Ivanhoe", authors = { "Walter Scott" }, status = "new", modification = 3 },
        bk{ path = "/d", name = "d.epub", title = "Kidnapped", authors = { "R. L. Stevenson" }, series = "David Balfour",
            status = "abandoned", last_opened = 80, modification = 0 },
    }

    it("sorts by recent: last opened first, then never-opened books by author", function()
        local sorted = Core.sortBooks(books, "recent")
        -- Emma (Jane Austen) before Ivanhoe (Walter Scott), though Ivanhoe's file is newer
        same({ sorted[1].path, sorted[2].path, sorted[3].path, sorted[4].path }, { "/d", "/b", "/a", "/c" })
    end)

    it("filters by status chip", function()
        eq(#Core.filterStatus(books, "all"), 4)
        eq(Core.filterStatus(books, "unread")[1].path, "/c")
        eq(Core.filterStatus(books, "reading")[1].path, "/b")
        eq(Core.filterStatus(books, "finished")[1].path, "/a")
        same(Core.countFilters(books), { all = 4, unread = 1, reading = 1, barely = 0, finished = 1 })
    end)

    it("searches precomputed keys and narrows previous results", function()
        Core.indexBooks(books)
        eq(#Core.searchIndexed(books, "STEV"), 1)
        eq(#Core.searchIndexed(books, "balfour kid"), 1)
        eq(#Core.searchIndexed(books, ""), 4)
        local prev = Core.searchIndexed(books, "a")
        local narrowed = Core.searchIndexed(books, "au", nil, prev)
        eq(#narrowed, 1)
        eq(Core.isRefinement("au", "aus"), true)
        eq(Core.isRefinement("aus", "au"), false)
        eq(Core.isRefinement("", "a"), false)
    end)

    it("pages lists and clamps the page", function()
        local list = {}
        for i = 1, 25 do list[i] = i end
        local items, page, pages = Core.page(list, 10, 3)
        same(items, { 21, 22, 23, 24, 25 }); eq(page, 3); eq(pages, 3)
        local _, p2 = Core.page(list, 10, 9)
        eq(p2, 3)
        local empty, p3, n3 = Core.page({}, 10, 1)
        eq(#empty, 0); eq(p3, 1); eq(n3, 1)
    end)

    it("pages with a smaller first page and a larger later page", function()
        local list = {}
        for i = 1, 27 do list[i] = i end
        local p1, page, pages = Core.page(list, 5, 1, 10)
        same(p1, { 1, 2, 3, 4, 5 }); eq(page, 1); eq(pages, 4)
        local p2 = Core.page(list, 5, 2, 10)
        same(p2, { 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 })
        local p4, last, n = Core.page(list, 5, 99, 10)
        same(p4, { 26, 27 }); eq(last, 4); eq(n, 4)
        eq(Core.pageCount(27, 5, 10), 4)
        eq(Core.pageOfIndex(1, 5, 10), 1)
        eq(Core.pageOfIndex(5, 5, 10), 1)
        eq(Core.pageOfIndex(6, 5, 10), 2)
        eq(Core.pageOfIndex(15, 5, 10), 2)
        eq(Core.pageOfIndex(16, 5, 10), 3)
        eq(Core.pageOfIndex(27, 5, 10), 4)
    end)

    it("computes a grid layout with 2:3 covers", function()
        local l = Core.gridLayout(1000, 1500, 4, 60, 10)
        eq(l.cols, 4); eq(l.tile_w, 237); eq(l.rows, 4); eq(l.cover_h, 302); eq(l.per_page, 16)
        local roomy = Core.gridLayout(1000, 900, 4, 60, 10)
        eq(roomy.rows, 2); eq(roomy.cover_h, 355)
        local small = Core.gridLayout(1000, 200, 4, 60, 10)
        eq(small.rows, 1)
        eq(small.tile_h <= 180, true)
    end)

    it("maps metadata.calibre entries to absolute paths", function()
        local map = Core.calibreIndex({
            { lpath = "documents/Emma.epub", title = "Emma", authors = { "Jane Austen" }, series = "Novels",
              series_index = 2, tags = { "classic" } },
            { lpath = "", title = "skipped" },
            "junk",
        }, "/mnt/us/")
        local e = map["/mnt/us/documents/Emma.epub"]
        eq(e.title, "Emma"); eq(e.authors, "Jane Austen"); eq(e.series_index, 2); eq(e.keywords, "classic")
        local n = 0
        for _ in pairs(map) do n = n + 1 end
        eq(n, 1)
    end)

    it("looks for metadata.calibre in the root and its parents", function()
        same(Core.calibreCandidateDirs("/mnt/us/documents", { "/mnt/us/inbox" }),
            { "/mnt/us/documents", "/mnt/us", "/mnt", "/mnt/us/inbox" })
    end)

    it("reconciles scanned files with cache entries by size and mtime", function()
        local scanned = {
            { path = "/x", size = 1, modification = 1 },
            { path = "/y", size = 2, modification = 2 },
            { path = "/z", size = 3, modification = 3 },
        }
        local cache = {
            ["/x"] = { size = 1, modification = 1, title = "X", src = "bim", cal = "s", status = "new" },
            ["/y"] = { size = 2, modification = 9, title = "Y", src = "bim", cal = "s", status = "complete" },
        }
        local reused, stale = Core.reconcile(scanned, cache, "s")
        eq(#reused, 1); eq(reused[1].title, "X")
        eq(#stale, 2); eq(stale[1].status, "complete")
        local _, stale2 = Core.reconcile({ { path = "/x", size = 1, modification = 1 } }, cache, "other")
        eq(#stale2, 1)
    end)

    it("round-trips the cache through serialize/deserialize", function()
        local data = { version = 2, root = "/r", entries = { ["/a \"q\""] = { title = "A\nB", percent = 0.125, authors = { "X", "Y" }, ok = true } } }
        local back = Core.deserialize(Core.serialize(data))
        same(back, data)
        eq(Core.deserialize("return os.exit()"), nil)
        eq(Core.deserialize("garbage("), nil)
    end)
end)

describe("list view", function()
    it("fits whole rows and stretches them to fill the height", function()
        local l = Core.listLayout(1300, 130, 6)
        eq(l.rows, 10); eq(l.row_h, 130); eq(l.per_page, 10)
        eq(l.thumb_h, 118); eq(l.thumb_w, 79)
        local s = Core.listLayout(1000, 130, 6)
        eq(s.rows, 7); eq(s.row_h, 142)
        eq(s.rows * s.row_h <= 1000, true)
    end)
    it("gives 8 to 10 rows on a Kindle Colorsoft body", function()
        -- body height and row height measured in the emulator at 1264x1680, 300 dpi
        for _, h in ipairs({ 1180, 1250, 1320 }) do
            local l = Core.listLayout(h, 128, 6)
            eq(l.rows >= 8 and l.rows <= 10, true, "rows for " .. h)
        end
    end)
    it("keeps one row, shrunk, when the space is tiny", function()
        local l = Core.listLayout(50, 130, 6)
        eq(l.rows, 1); eq(l.row_h, 50); eq(l.thumb_h, 38)
    end)
    it("reads saved view modes", function()
        eq(Core.viewMode("list"), "list")
        eq(Core.viewMode("grid"), "grid")
        eq(Core.viewMode(nil), "grid")
        eq(Core.viewMode("tiles"), "grid")
    end)
end)

describe("continue reading", function()
    local function b(name, status, opened, mod)
        return { name = name, title = name, path = "/" .. name, status = status, last_opened = opened, modification = mod or 0 }
    end
    local books = {
        b("old", "reading", 10),
        b("done", "complete", 100),
        b("new", "new", nil, 500),
        b("current", "reading", 90),
        b("hold", "abandoned", 80),
        b("mid", "reading", 50),
        b("nohistory", "reading", nil, 300),
        b("recent2", "reading", 70),
        b("recent3", "reading", 60),
    }
    it("picks in-progress books, most recently opened first", function()
        same(names(Core.continueReading(books, 5)), { "current", "recent2", "recent3", "mid", "old" })
        same(names(Core.continueReading(books, 10)), { "current", "recent2", "recent3", "mid", "old", "nohistory" })
        same(names(Core.continueReading(books, 2)), { "current", "recent2" })
    end)
    it("is empty when nothing is in progress", function()
        eq(#Core.continueReading({ b("a", "new"), b("b", "complete", 5) }, 5), 0)
        eq(#Core.continueReading({}, 5), 0)
    end)
    it("shows only on the unfiltered Books tab with no search", function()
        local base = { enabled = true, tab = "books", query = "", filter = "all" }
        local function with(k, v)
            local s = {}
            for kk, vv in pairs(base) do s[kk] = vv end
            s[k] = v
            return s
        end
        eq(Core.showContinue(base), true)
        eq(Core.showContinue(with("query", "   ")), true)
        eq(Core.showContinue(with("query", "oz")), false)
        eq(Core.showContinue(with("filter", "reading")), false, "a filter hides the strip by default")
        local leave = with("filter", "reading")
        leave.filter_expands = false
        eq(Core.showContinue(leave), true, "the setting can leave the strip up")
        eq(Core.showContinue(with("tab", "authors")), false)
        eq(Core.showContinue(with("group", { name = "x" })), false)
        eq(Core.showContinue(with("enabled", false)), false)
        eq(Core.showContinue(with("keyboard", true)), false)
    end)
    it("sizes the strip and leaves room for the books below", function()
        local c = Core.continueLayout(1264, 1300, 3, 70, 40, 12, { slots = 5, frac = 0.24, min_rest = 400 })
        eq(c.count, 3); eq(c.slots, 5)
        eq(c.slot_w, 238); eq(c.cover_h, 312); eq(c.tile_h, 382); eq(c.height, 434)
        eq(Core.continueLayout(1264, 1300, 9, 70, 40, 12).count, 5)
        eq(Core.continueLayout(1264, 1300, 0, 70, 40, 12), nil)
        -- too little room left below: no strip
        eq(Core.continueLayout(1264, 600, 3, 70, 40, 12, { min_rest = 400 }), nil)
        -- covers never get wider than their slot
        local narrow = Core.continueLayout(300, 2000, 2, 20, 10, 0, { slots = 5 })
        eq(narrow.cover_h, 90)
    end)
end)

describe("list view caps", function()
    it("caps rows and makes them taller instead", function()
        local l = Core.listLayout(1300, 100, 6, { max_rows = 10 })
        eq(l.rows, 10); eq(l.row_h, 130)
    end)
end)

describe("grid under the Continue reading strip", function()
    it("takes a second row with smaller covers when allowed", function()
        -- 4 columns in what is left under the strip on a Colorsoft
        eq(Core.gridLayout(1264, 846, 4, 108, 12).rows, 1)
        local l = Core.gridLayout(1264, 846, 4, 108, 12, 0.6)
        eq(l.rows, 2); eq(l.per_page, 8)
        eq(l.rows * (l.tile_h + 12) <= 846, true)
    end)
end)

describe("footer size and view cycling", function()
    it("steps cover sizes Large -> Medium -> Small, one column at a time", function()
        eq(Core.nextColumns(3), 4)
        eq(Core.nextColumns(4), 5)
        eq(Core.nextColumns(5), 3)
        eq(Core.nextColumns(6), 4, "unknown count: Medium")
        eq(Core.nextColumns(nil), 4)
    end)

    it("steps the classic four forms by default", function()
        eq(Core.layoutButton(nil), "classic")
        eq(Core.layoutButton({}), "classic")
        eq(Core.layoutButton({ layout_button = "layouts" }), "layouts")
        eq(Core.nextViewMode("grid"), "list")
        eq(Core.nextViewMode("list"), "compact")
        eq(Core.nextViewMode("compact"), "compact2")
        eq(Core.nextViewMode("compact2"), "grid")
        eq(Core.nextViewMode("list2"), "grid", "list · 2 columns is not in the classic cycle")
        eq(Core.nextViewMode("bogus"), "list", "unknown normalises to grid, then steps on")
        eq(Core.nextViewMode(nil), "list")
    end)

    it("steps Grid -> List -> two-column list when the button is layouts only", function()
        eq(Core.nextViewMode("grid", "layouts"), "list")
        eq(Core.nextViewMode("list", "layouts"), "list2")
        eq(Core.nextViewMode("list2", "layouts"), "grid")
        eq(Core.nextViewMode("compact", "layouts"), "list2")
        eq(Core.nextViewMode("compact2", "layouts"), "grid")
    end)

    it("shows the form's columnar shape as the view button icon", function()
        eq(Core.viewFormIcon("grid"), "column.three")
        eq(Core.viewFormIcon("list"), "column.one")
        eq(Core.viewFormIcon("list2"), "column.two")
        eq(Core.viewFormIcon("compact"), "column.one")
        eq(Core.viewFormIcon("compact2"), "column.two")
        eq(Core.viewFormIcon("bogus"), "column.three")
    end)
end)

describe("settings kept from v0.7.7", function()
    it("leaves the status bar small and does not rewrite the saved view", function()
        local Status = require("librarystatus")
        local saved = {
            view = "grid", columns = 4, status_style = "compact", show_clock = true,
            view_memory = { books = { filter = "reading", t = 1 } },
        }
        Core.migrateSettings(saved)
        eq(saved.view, "grid")
        eq(saved.columns, 4)
        eq(saved.status_style, "compact")
        eq(saved.status_bar_size, nil)
        eq(Status.barSize(saved), "small")
        eq(Status.face("compact").size, 16)
        eq(Core.viewPrefs(saved, "books").filter, "reading")
    end)

    it("leaves a saved library table alone and keeps a filter expanding the shelf", function()
        local saved = {
            view = "compact2", columns = 5, sort = "title", show_scrubber = true,
            status_style = "compact", show_clock = true,
            view_memory = { ["tab:authors"] = { view = "list", sort = "author", filter = "unread", t = 1 } },
        }
        local before = saved.view
        Core.migrateSettings(saved)
        eq(saved.view, before)
        eq(saved.columns, 5)
        eq(saved.view_memory["tab:authors"].view, "list")
        eq(saved.view_memory["tab:authors"].filter, "unread")
        eq(Core.filterExpands(saved), true, "the key is absent, so the old behaviour stands")
        local prefs = Core.viewPrefs(saved, "tab:authors")
        eq(prefs.view, "list")
        eq(prefs.sort, "author")
        eq(prefs.filter, "unread")
    end)

    it("leaves view, columns and per-shelf memory, and widget covers stay compact", function()
        local W = require("librarywidgets")
        local saved = {
            view = "list", columns = 3, sort = "recent",
            view_memory = { ["series:Oz"] = { view = "compact", sort = "series", filter = "reading", t = 2 } },
        }
        Core.migrateSettings(saved)
        eq(saved.view, "list")
        eq(saved.columns, 3)
        eq(saved.widget_covers, nil)
        eq(W.coverMode(saved), "compact")
        eq(Core.viewPrefs(saved, "series:Oz").view, "compact")
    end)

    it("keeps the single strip and a collapsing letter tap, and does not rewrite views", function()
        local saved = {
            view = "compact", columns = 4, sort = "title", show_scrubber = true,
            view_memory = { ["tab:authors"] = { view = "list", sort = "author", filter = "all", t = 1 } },
        }
        Core.migrateSettings(saved)
        eq(saved.view, "compact")
        eq(saved.columns, 4)
        eq(saved.az_layout, nil)
        eq(saved.letter_keeps_shelf, nil)
        eq(saved.edge_brightness, nil)
        eq(Core.azLayout(saved), "one")
        eq(Core.letterKeepsShelf(saved), false)
        eq(Core.edgeBrightness(saved), false, "an older table is not switched on")
        eq(Core.viewPrefs(saved, "tab:authors").view, "list")
    end)

    it("keeps the tab row at the top and does not rewrite the saved view", function()
        local saved = {
            view = "list", columns = 3, sort = "title",
            view_memory = { ["tab:series"] = { view = "grid", sort = "series", filter = "finished", t = 4 } },
        }
        Core.migrateSettings(saved)
        eq(saved.view, "list")
        eq(saved.columns, 3)
        eq(saved.tab_row, nil)
        eq(Core.tabRow(saved.tab_row), "top")
        eq(Core.viewPrefs(saved, "tab:series").view, "grid")
        eq(Core.viewPrefs(saved, "tab:series").filter, "finished")
    end)
end)

describe("tab row", function()
    it("stays at the top unless the setting says bottom", function()
        eq(Core.tabRow(nil), "top")
        eq(Core.tabRow("top"), "top")
        eq(Core.tabRow("bottom"), "bottom")
        eq(Core.tabRow("nope"), "top")
    end)
end)

describe("settings kept from v0.7.7", function()
    it("keeps compact layouts and maps only an unknown view or size", function()
        local saved = {
            view = "compact2",
            columns = 5,
            sort = "author",
            view_memory = {
                ["tab:authors"] = { view = "compact", sort = "author", filter = "unread", t = 1 },
                ["series:Oz"] = { view = "list", sort = "series", filter = "all", t = 2 },
                ["tab:series"] = { view = "tiles", sort = "title", filter = "reading", t = 3 },
            },
        }
        Core.migrateSettings(saved)
        eq(saved.view, "compact2")
        eq(saved.columns, 5)
        eq(saved.sort, "author")
        eq(saved.view_memory["tab:authors"].view, "compact")
        eq(saved.view_memory["series:Oz"].view, "list")
        eq(saved.view_memory["tab:series"].view, "grid", "an unknown view becomes the cover grid")
        eq(Core.viewPrefs(saved, "tab:authors").view, "compact")
        eq(Core.viewPrefs(saved, "series:Oz").filter, "all")
        eq(Core.layoutButton(saved), "classic")
        local odd = { view = "covers", columns = 6 }
        Core.migrateSettings(odd)
        eq(odd.view, "covers")
        eq(odd.columns, 5, "6 columns is nearer to small than to medium")
        local tiny = { columns = 2 }
        Core.migrateSettings(tiny)
        eq(tiny.columns, 3)
        eq(Core.closestColumns(4), 4)
        eq(Core.closestColumns(3), 3)
    end)
end)

describe("left-edge brightness setting", function()
    it("is off unless the reader turned it on", function()
        eq(Core.edgeBrightness(nil), false)
        eq(Core.edgeBrightness({}), false)
        eq(Core.edgeBrightness({ edge_brightness = false }), false)
        eq(Core.edgeBrightness({ edge_brightness = true }), true)
        local saved = { view = "grid", columns = 4, sort = "recent" }
        Core.migrateSettings(saved)
        eq(saved.edge_brightness, nil)
        eq(Core.edgeBrightness(saved), false)
    end)
end)

describe("edge strips", function()
    it("names the outer eighths of the screen and nothing in between", function()
        eq(Core.edgeStrip(0, 1264), "left")
        eq(Core.edgeStrip(157, 1264), "left")
        eq(Core.edgeStrip(158, 1264), nil)
        eq(Core.edgeStrip(600, 1264), nil)
        eq(Core.edgeStrip(1105, 1264), nil)
        eq(Core.edgeStrip(1106, 1264), "right")
        eq(Core.edgeStrip(1263, 1264), "right")
        eq(Core.edgeStrip(nil, 1264), nil)
        eq(Core.edgeStrip(10, 0), nil)
    end)
end)

describe("folder groups", function()
    it("groups books by relative folder and puts root books at the end", function()
        local books = {
            { title = "Dune", folder = "Sci-Fi" },
            { title = "Foundation", folder = "/Sci-Fi/" },
            { title = "Hobbit", folder = "Fantasy" },
            { title = "Mistborn", folder = "Fantasy\\Sanderson" },
            { title = "Loose", folder = "" },
            { title = "NoFolder" },
        }
        local groups = Core.folderGroups(books, nil, "Root")
        eq(#groups, 4)
        eq(groups[1].kind, "folders")
        eq(groups[1].name, "Fantasy")
        eq(#groups[1].books, 1)
        eq(groups[2].name, "Fantasy/Sanderson")
        eq(#groups[2].books, 1)
        eq(groups[3].name, "Sci-Fi")
        eq(#groups[3].books, 2)
        eq(groups[4].name, "Root")
        eq(groups[4].root, true)
        eq(#groups[4].books, 2)
        eq(#Core.folderGroups({}), 0)
    end)

    it("strips a shared wrapper prefix when every subfolder sits under one parent", function()
        local books = {
            { title = "Dune", folder = "documents/Sci-Fi" },
            { title = "Hobbit", folder = "documents/Fantasy" },
        }
        local groups = Core.folderGroups(books)
        eq(#groups, 2)
        eq(groups[1].name, "Fantasy")
        eq(groups[2].name, "Sci-Fi")
        -- Keep prefix when books also live directly in the parent folder
        books[#books + 1] = { title = "Misc", folder = "documents" }
        local mixed = Core.folderGroups(books)
        eq(#mixed, 3)
        eq(mixed[1].name, "documents")
        eq(mixed[2].name, "documents/Fantasy")
    end)

    it("enables the A-Z strip for the folders group list", function()
        eq(Core.scrubberMode({ kind = "groups", tab = "folders" }), "name")
    end)
end)

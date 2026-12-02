-- Book details card: plain descriptions, button labels, long-press routing,
-- progress text, and opening the shelf a chip or a name points at.
local Core = require("librarycore")
local Index = require("libraryindex")

describe("description cleanup", function()
    it("strips tags, keeps paragraphs, decodes entities", function()
        eq(Core.plainDescription(nil), nil)
        eq(Core.plainDescription("   "), nil)
        eq(Core.plainDescription("<p></p>"), nil)
        eq(Core.plainDescription("  Hello  "), "Hello")
        eq(Core.plainDescription("<p>Hello</p><p>World</p>"), "Hello\n\nWorld")
        eq(Core.plainDescription("<b>Bold</b> &amp; &lt;em&gt;"), "Bold & <em>")
        eq(Core.plainDescription("<script>bad()\nbad()</script>Hi"), "Hi")
        eq(Core.plainDescription("<style>p{color:red}</style>Hi<br>There"), "Hi\nThere")
        eq(Core.plainDescription("A&#8212;B"), "A\u{2014}B")
        eq(Core.plainDescription("<!-- secret -->Visible"), "Visible")
        eq(Core.plainDescription("<div>One</div><div>Two</div>"), "One\nTwo")
    end)

    it("uses the first source that has text, then the file", function()
        eq(Core.firstDescription({ "<p></p>", "  ", "<p>Real</p>" }), "Real")
        eq(Core.firstDescription({}), nil)
        eq(Core.firstDescription(nil), nil)
        eq(Core.descriptionFrom({ "<p>Calibre</p>" }, "From the file"), "Calibre")
        eq(Core.descriptionFrom({ "<br>" }, "<p>From the file</p>"), "From the file")
        eq(Core.descriptionFrom({}, nil), nil)
    end)

    it("reads Calibre comments without putting them on the indexed props", function()
        local map = Core.calibreComments({
            { lpath = "books/Emma.epub", comments = "<p>Emma Woodhouse, handsome, clever, and rich.</p>" },
            { lpath = "books/Empty.epub", comments = "", description = "Fallback blurb" },
            { lpath = "", comments = "skipped" },
        }, "/mnt/us")
        eq(map["/mnt/us/books/Emma.epub"], "<p>Emma Woodhouse, handsome, clever, and rich.</p>")
        eq(map["/mnt/us/books/Empty.epub"], "Fallback blurb")
        local props = Core.calibreIndex({
            { lpath = "books/Emma.epub", title = "Emma", comments = "<p>Secret</p>" },
        }, "/mnt/us")
        eq(props["/mnt/us/books/Emma.epub"].title, "Emma")
        eq(props["/mnt/us/books/Emma.epub"].comments, nil)
        eq(props["/mnt/us/books/Emma.epub"].description, nil)
    end)
end)

describe("button state", function()
    it("says Open only for an unread book, Continue after it has been started", function()
        eq(Core.detailsOpenAction({ status = "new" }), "open")
        eq(Core.detailsOpenAction({}), "open")
        eq(Core.detailsOpenAction(nil), "open")
        eq(Core.detailsOpenAction({ status = "reading" }), "continue")
        eq(Core.detailsOpenAction({ status = "abandoned" }), "continue")
        eq(Core.detailsOpenAction({ status = "complete" }), "continue")
    end)

    it("marks finished, or unread when the book is already finished", function()
        eq(Core.detailsStatusAction({ status = "reading" }), "mark_finished")
        eq(Core.detailsStatusAction({ status = "new" }), "mark_finished")
        eq(Core.detailsStatusAction({ status = "abandoned" }), "mark_finished")
        eq(Core.detailsStatusAction({ status = "complete" }), "mark_unread")
        eq(Core.detailsStatusAction(nil), "mark_finished")
    end)

    it("Continue only closes the card when the book is already open", function()
        eq(Core.detailsPrimaryDismisses(true), true)
        eq(Core.detailsPrimaryDismisses(false), false)
        eq(Core.detailsPrimaryDismisses(nil), false)
    end)
end)

describe("progress text", function()
    it("is a percent, and time left only when that duration is already known", function()
        eq(Core.progressPercent({ status = "reading", percent = 0.37 }), 37)
        eq(Core.progressPercent({ status = "new" }), 0)
        eq(Core.progressPercent({ status = "complete" }), 100)
        eq(Core.progressPercent({ status = "complete", percent = 0.37 }), 37)
        eq(Core.timeLeftText(nil), nil)
        eq(Core.timeLeftText(0), nil)
        eq(Core.timeLeftText(29), nil)
        eq(Core.timeLeftText(59), "1m")
        eq(Core.timeLeftText(120), "2m")
        eq(Core.timeLeftText(3600), "1h")
        eq(Core.timeLeftText(3 * 3600 + 39 * 60), "3h 39m")
        local pct, left = Core.progressParts({ status = "reading", percent = 0.37, time_left = 3 * 3600 + 39 * 60 })
        eq(Core.progressLine(pct, left), "37% · 3h 39m left")
        pct, left = Core.progressParts({ status = "reading", percent = 0.37 })
        eq(left, nil)
        eq(Core.progressLine(pct, left), "37%")
        eq(Core.knownTimeLeft({ time_left = 10 }), 10)
        eq(Core.knownTimeLeft({}, { stats = { time_left = 5 } }), 5)
        eq(Core.knownTimeLeft({ percent = 0.2 }, { stats = {} }), nil)
        -- a zero stored on the book does not count, so a real sidecar value can
        eq(Core.knownTimeLeft({ time_left = 0 }, { time_left = 80 }), 80)
    end)
end)

describe("long-press routing", function()
    it("opens details for a book and does nothing for a shelf", function()
        eq(Core.longPressAction({ book = { path = "/a.epub", title = "A" } }), "details")
        eq(Core.longPressAction({ group = { name = "Austen", kind = "authors" } }), nil)
        eq(Core.longPressAction({ book = { title = "no path" } }), nil)
        eq(Core.longPressAction({ book = { path = "" } }), nil)
        eq(Core.longPressAction(nil), nil)
    end)
end)

describe("details layout", function()
    it("uses two columns on a wide screen and one when two do not fit", function()
        eq(Core.detailsLayout(1264, 1680).columns, 2)
        eq(Core.detailsLayout(1680, 1264).columns, 2)
        eq(Core.detailsLayout(600, 800).columns, 1)
        eq(Core.detailsLayout(480, 800).columns, 1)
        eq(Core.detailsLayout(1680, 400).columns, 1)
        local wide = Core.detailsLayout(1264, 1680)
        eq(wide.cover_w < wide.text_w, true)
        eq(wide.text_w >= 300, true)
        local narrow = Core.detailsLayout(600, 800)
        eq(narrow.text_w, narrow.inner_w)
    end)
end)

describe("description page turns", function()
    local area = { x = 10, y = 20, w = 100, h = 80 }

    it("pages forward on the right half or a north swipe, back on the left or south", function()
        eq(Core.descriptionPageTurn({ kind = "tap", x = 80, y = 40 }, area), 1)
        eq(Core.descriptionPageTurn({ kind = "tap", x = 20, y = 40 }, area), -1)
        eq(Core.descriptionPageTurn({ kind = "swipe", direction = "north", x = 40, y = 40 }, area), 1)
        eq(Core.descriptionPageTurn({ kind = "swipe", direction = "south", x = 40, y = 40 }, area), -1)
        eq(Core.descriptionPageTurn({ kind = "swipe", direction = "east", x = 40, y = 40 }, area), nil)
        eq(Core.descriptionPageTurn({ kind = "tap", x = 200, y = 40 }, area), nil)
        eq(Core.descriptionPageTurn({ kind = "tap" }, area), nil)
    end)

    it("stays on the page at either end, and when there is only one page", function()
        eq(Core.turnPage(1, 4, 1), 2)
        eq(Core.turnPage(4, 4, 1), 4)
        eq(Core.turnPage(1, 3, -1), 1)
        eq(Core.turnPage(2, 1, 1), 1)
        eq(Core.turnPage(2, 3, 0), 2)
    end)
end)

describe("tappable shelves", function()
    it("matches a genre, author, series or collection by name, never Unsorted", function()
        local groups = {
            { name = "Classics", books = {} },
            { name = "Unsorted", unsorted = true, books = {} },
        }
        eq(Core.shelfMatch("classics", groups).name, "Classics")
        eq(Core.shelfMatch("Unsorted", groups), nil)
        eq(Core.shelfMatch("", groups), nil)
    end)

    it("lists the collections a book is in", function()
        local names = Core.collectionNames("/e", {
            { name = "Favorites", books = { { path = "/e" }, { path = "/p" } } },
            { name = "Other", books = { { path = "/p" } } },
            { name = "Unsorted", unsorted = true, books = { { path = "/e" } } },
        })
        same(names, { "Favorites" })
    end)

    it("gives each author its own name, and the series its own line", function()
        same(Core.authorNames({ authors = { "Arthur Conan Doyle", "Someone Else" } }),
            { "Arthur Conan Doyle", "Someone Else" })
        same(Core.authorNames({ authors = "Jane Austen\nAnother" }), { "Jane Austen", "Another" })
        eq(Core.seriesLine({ series = "Sherlock Holmes", series_index = 5 }), "Sherlock Holmes #5")
        eq(Core.seriesLine({ series = "Sherlock Holmes" }), "Sherlock Holmes")
        eq(Core.seriesLine({ title = "Emma" }), nil)
    end)

    it("packs chips onto rows", function()
        same(Core.packRows({ 10, 10, 10 }, 25, 2), { { 1, 2 }, { 3 } })
        same(Core.packRows({ 30 }, 25, 2), { { 1 } })
        same(Core.packRows({}, 25, 2), {})
    end)
end)

describe("description is not part of the grid index", function()
    it("loads Calibre comments and a stored time left only when asked", function()
        local calls = 0
        local idx = Index.new{
            root = "/mnt/us",
            fs = {
                attributes = function(path, field)
                    local a
                    if path == "/mnt/us/metadata.calibre" then
                        a = { mode = "file", size = 10, modification = 1 }
                    elseif path == "/sdr/emma.lua" then
                        a = { mode = "file", size = 1, modification = 3 }
                    end
                    if field then return a and a[field] end
                    return a
                end,
            },
            calibre_load = function()
                calls = calls + 1
                return {
                    { lpath = "Emma.epub", title = "Emma", comments = "<p>Emma Woodhouse, handsome, clever, and rich.</p>" },
                }
            end,
            docsettings = {
                findSidecarFile = function(_, path)
                    if path == "/mnt/us/Emma.epub" then return "/sdr/emma.lua" end
                end,
                openSettingsFile = function()
                    return { data = {
                        doc_props = { description = "Sidecar blurb" },
                        stats = { time_left = 3 * 3600 + 39 * 60 },
                    } }
                end,
            },
        }
        local list = idx:descriptionCandidates("/mnt/us/Emma.epub")
        eq(list[1], "<p>Emma Woodhouse, handsome, clever, and rich.</p>")
        eq(list[2], "Sidecar blurb")
        eq(Core.firstDescription(list), "Emma Woodhouse, handsome, clever, and rich.")
        eq(idx:knownTimeLeft("/mnt/us/Emma.epub", {}), 3 * 3600 + 39 * 60)
        eq(idx:knownTimeLeft("/mnt/us/Emma.epub", { time_left = 10 }), 10)
        eq(calls >= 1, true)
    end)

    it("uses the full calibre read when the slim loader has no comments", function()
        local slim, full = 0, 0
        local idx = Index.new{
            root = "/mnt/us",
            fs = {
                attributes = function(path, field)
                    local a = path == "/mnt/us/metadata.calibre" and { mode = "file", size = 10, modification = 1 } or nil
                    if field then return a and a[field] end
                    return a
                end,
            },
            calibre_load = function()
                slim = slim + 1
                return { { lpath = "Emma.epub", title = "Emma" } }
            end,
            calibre_load_full = function()
                full = full + 1
                return { { lpath = "Emma.epub", comments = "<p>From the full file.</p>" } }
            end,
            docsettings = { findSidecarFile = function() return nil end },
        }
        local list = idx:descriptionCandidates("/mnt/us/Emma.epub")
        eq(list[1], "<p>From the full file.</p>")
        eq(Core.firstDescription(list), "From the full file.")
        eq(full, 1)
        eq(slim, 0)
    end)
end)

describe("details card on screen", function()
    it("is shown with a full-screen ui refresh, not a bare show", function()
        eq(Core.detailsShowMode(), "ui")
    end)

    it("closes from Back and from Menu, or Left when the device has few keys", function()
        same(Core.detailsCloseKeys({ "Back" }, false), { "Back", "Menu" })
        same(Core.detailsCloseKeys({ "Back" }, true), { "Back", "Left" })
        same(Core.detailsCloseKeys(nil, false), { "Back", "Menu" })
        same(Core.detailsCloseKeys({ "Back", "Menu" }, false), { "Back", "Menu" })
    end)

    it("dismisses a tap outside the card and keeps a tap on the card", function()
        local frame = { x = 18, y = 18, w = 1228, h = 1644 }
        eq(Core.detailsTapOutside(4, 40, frame), true)
        eq(Core.detailsTapOutside(40, 4, frame), true)
        eq(Core.detailsTapOutside(200, 1700, frame), true, "below the card")
        eq(Core.detailsTapOutside(1260, 800, frame), true, "past the right edge")
        eq(Core.detailsTapOutside(200, 400, frame), false)
        eq(Core.detailsTapOutside(nil, 10, frame), false)
        eq(Core.detailsTapOutside(10, 10, nil), false)
    end)
end)

describe("search refresh while typing", function()
    it("stops above the keyboard instead of running to the bottom edge", function()
        local r = Core.searchRefreshRegion(1264, 1680, 110, 675)
        eq(r.x, 0)
        eq(r.y, 110)
        eq(r.w, 1264)
        eq(r.y + r.h, 1680 - 675)
        eq(r.h < 1680, true)
        -- the old region was the whole screen under the header, keyboard included
        eq(r.h < 1680 - 110, true)
    end)

    it("is the body under the header when the keyboard is closed", function()
        local r = Core.searchRefreshRegion(1264, 1680, 110, 0)
        eq(r.y, 110)
        eq(r.h, 1680 - 110)
    end)
end)

describe("reader menu order", function()
    it("puts Book details immediately after Library, once", function()
        local order = { "library_open", "history" }
        Core.placeAfter(order, "library_details", "library_open")
        Core.placeAfter(order, "library_details", "library_open")
        eq(table.concat(order, ","), "library_open,library_details,history")
    end)
end)

-- Long-press and shelf routing through the view, with KOReader stubbed.
local function stub()
    return setmetatable({}, {
        __index = function() return stub() end,
        __call = function() return stub() end,
    })
end

local function load(file, extra)
    local old_require = require
    local real = { librarycore = true, libraryzones = true, libraryindex = true, string = true, table = true, math = true }
    _G.require = function(name)
        if extra[name] ~= nil then return extra[name] end
        if real[name] then return old_require(name) end
        if name == "gettext" then return function(s) return s end end
        if name == "ffi/util" then
            return { template = function(s, ...)
                local a = { ... }
                return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end))
            end }
        end
        return stub()
    end
    local ok, mod = pcall(dofile, "library.koplugin/" .. file)
    _G.require = old_require
    if not ok then error(mod, 0) end
    return mod
end

describe("long-press opens the card, a tap still opens the book", function()
    local View = load("libraryview.lua", {
        ["ui/widget/container/inputcontainer"] = (function()
            local base = {}
            base.__index = base
            function base:extend(o) o = o or {}; o.__index = o; return setmetatable(o, self) end
            function base:new(o) o = o or {}; return setmetatable(o, self) end
            return base
        end)(),
        ["ui/uimanager"] = { unschedule = function() end, scheduleIn = function() end, setDirty = function() end },
        util = { stringLower = function(s) return s:lower() end },
    })

    local function books()
        return {
            { path = "/e", title = "Emma", authors = { "Jane Austen" }, series = "Novels", series_index = 2, keywords = "Classics" },
            { path = "/p", title = "Pride", authors = { "Jane Austen" }, series = "Novels", series_index = 1, keywords = "Classics" },
            { path = "/d", title = "Dracula", authors = { "Bram Stoker" }, keywords = "Horror" },
        }
    end

    local function view(settings)
        local opened, details = {}, {}
        local v = setmetatable({
            tab = "books", query = "", page = 3, sorted = books(), all_books = books(),
            groups_cache = {},
            plugin = {
                settings = settings or {},
                saveSettings = function() end,
                getCollections = function()
                    return { { kind = "collections", name = "Favorites", books = { { path = "/e" } } } }
                end,
                openBook = function(_, path) opened[#opened + 1] = path end,
                showBookDetails = function(_, book) details[#details + 1] = book.path end,
                showBookDialog = function() error("long-press must not open the old dialog") end,
            },
        }, { __index = View })
        v.keyboardGuard = function() end
        v.refreshBody = function(self) self.refreshed = (self.refreshed or 0) + 1 end
        v.applyRemembered = function() end
        return v, opened, details
    end

    it("a book hold opens details; a shelf hold does not; a tap still opens", function()
        local v, opened, details = view()
        v:onTileHold({ book = { path = "/e", title = "Emma" } })
        eq(details[1], "/e")
        v:onTileHold({ group = { name = "Jane Austen", kind = "authors" } })
        eq(#details, 1)
        v:onTileTap({ book = { path = "/p" } })
        eq(opened[1], "/p")
    end)

    it("a genre chip opens that genre, a collection opens Collections, a series stays in order", function()
        local settings = {}
        local v = view(settings)
        eq(v:openNamedShelf("genres", "classics"), true)
        eq(v.tab, "collections")
        eq(settings.collections_view, "genres")
        eq(v.group.name, "Classics")
        eq(#v.group.books, 2)

        eq(v:openNamedShelf("collections", "Favorites"), true)
        eq(settings.collections_view, nil)
        eq(v.group.name, "Favorites")
        eq(v.group.books[1].path, "/e")

        eq(v:openNamedShelf("series", "Novels"), true)
        eq(v.tab, "series")
        eq(v.group.books[1].path, "/p") -- series index 1 before 2
        eq(v.group.books[2].path, "/e")

        eq(v:openNamedShelf("authors", "Jane Austen"), true)
        eq(v.tab, "authors")
        eq(v.group.name, "Jane Austen")
        eq(#v.group.books, 2)
        eq(v:openNamedShelf("authors", "Nobody"), false)
    end)
end)

describe("star ratings", function()
    it("clamps to whole stars 1-5, everything else is no rating", function()
        eq(Core.clampRating(1), 1)
        eq(Core.clampRating(5), 5)
        eq(Core.clampRating("4"), 4)
        eq(Core.clampRating(0), nil)
        eq(Core.clampRating(6), nil)
        eq(Core.clampRating(2.5), nil)
        eq(Core.clampRating("five"), nil)
        eq(Core.clampRating(nil), nil)
    end)

    it("tap star N sets N; tap the active star N clears to 0", function()
        eq(Core.toggleRating(0, 3), 3)
        eq(Core.toggleRating(nil, 5), 5)
        eq(Core.toggleRating(3, 3), 0)
        eq(Core.toggleRating(3, 4), 4)
        eq(Core.toggleRating(4, 4), 0)
        eq(Core.toggleRating(2, 0), 2) -- a tap outside the stars changes nothing
        eq(Core.toggleRating(2, 9), 2)
    end)

    it("saving a rating preserves status, note and everything else", function()
        local summary = { status = "complete", note = "Loved the ending", rating = 2, custom = "x" }
        local saved = Core.applyRating(summary, 5)
        eq(saved.rating, 5)
        eq(saved.status, "complete")
        eq(saved.note, "Loved the ending")
        eq(saved.custom, "x")
        eq(summary.rating, 2) -- the caller's table is not mutated
        local cleared = Core.applyRating(summary, 0)
        eq(cleared.rating, nil)
        eq(cleared.status, "complete")
        eq(cleared.note, "Loved the ending")
        same(Core.applyRating(nil, 3), { rating = 3 })
        same(Core.applyRating(nil, 0), {})
    end)

    it("the index reads summary.rating into book.rating", function()
        local data = {}
        local idx = Index.new{
            root = "/b", cache_file = os.tmpname(),
            fs = { attributes = function(_, f) return f and 1 or { mode = "file", modification = 1 } end },
            docsettings = {
                findSidecarFile = function(_, path) return data[path] and path .. ".sdr" end,
                openSettingsFile = function(file) return { data = data[file:gsub("%.sdr$", "")] } end,
            },
        }
        data["/b/rated.epub"] = { summary = { status = "complete", rating = 4 }, percent_finished = 1 }
        local b = { path = "/b/rated.epub" }
        idx:refreshState(b)
        eq(b.rating, 4)
        data["/b/odd.epub"] = { summary = { status = "reading", rating = 7 }, percent_finished = 0.5 }
        local c = { path = "/b/odd.epub" }
        idx:refreshState(c)
        eq(c.rating, nil)
        local d = { path = "/b/none.epub" }
        idx:refreshState(d)
        eq(d.rating, nil)
    end)

    it("rating rides the index cache state fields", function()
        local cached = Core.deserialize(Core.serialize({ entries = Core.toCacheEntries{
            { path = "/r", size = 1, modification = 1, status = "complete", rating = 5, cal = "s", src = "bim" },
        } }))
        local reused = Core.reconcile({ { path = "/r", size = 1, modification = 1 } }, cached.entries, "s")
        eq(reused[1].rating, 5)
    end)
end)

describe("compact facts for the hero", function()
    it("formats format, pages and size as pills, skipping what is missing", function()
        same(Core.compactFacts({ ext = "epub", pages = 312, size = 420 * 1024 }),
            { "EPUB", "312 pages", "420 KB" })
        eq(Core.compactFactsLine({ ext = "epub", pages = 312, size = 420 * 1024 }),
            "EPUB \u{00B7} 312 pages \u{00B7} 420 KB")
        same(Core.compactFacts({ name = "Book.PDF", pages = 1 }), { "PDF", "1 page" })
        same(Core.compactFacts({ path = "/books/x.mobi" }), { "MOBI" })
        same(Core.compactFacts({}), {})
        eq(Core.compactFactsLine({}), nil)
        eq(Core.compactFactsLine(nil), nil)
    end)

    it("human sizes drop a trailing .0 but keep real fractions", function()
        eq(Core.humanSize(420 * 1024), "420 KB")
        eq(Core.humanSize(1536), "1.5 KB")
        eq(Core.humanSize(9000000), "8.6 MB")
        eq(Core.humanSize(512), "512 B")
        eq(Core.humanSize(nil), nil)
        eq(Core.humanSize(-3), nil)
    end)

    it("last read is relative: today, Yesterday, then a short date", function()
        local now = os.time({ year = 2026, month = 12, day = 2, hour = 12 })
        eq(Core.lastReadLabel(now - 3600, now), "Last read today")
        eq(Core.lastReadLabel(now - 86400, now), "Last read Yesterday")
        eq(Core.lastReadLabel(0, now), nil)
        eq(Core.lastReadLabel(nil, now), nil)
        local old = Core.lastReadLabel(now - 40 * 86400, now)
        eq(old:sub(1, 10), "Last read ")
        eq(#old > 10, true)
    end)
end)

-- Issue #1: configurable widgets above the book grid.
local W = require("librarywidgets")

local function book(path, title)
    return { path = path, title = title or path }
end

describe("widget cover size", function()
    it("keeps the 120px cap unless Fill is chosen", function()
        eq(W.coverMode(nil), "compact")
        eq(W.coverMode({}), "compact")
        eq(W.coverMode({ widget_covers = "fill" }), "fill")
        eq(W.coverMode({ widget_covers = "nope" }), "compact")
        -- 180px slot in a 300px body: compact stays at the old cap, fill uses 264.
        eq(W.coverHeight(180, 300, 36), 120)
        eq(W.coverHeight(180, 300, 36, "compact"), 120)
        eq(W.coverHeight(180, 300, 36, "fill"), 264)
        -- A narrow slot stops at 2:3 either way.
        eq(W.coverHeight(80, 400, 36, "fill"), 120)
        -- A short band still leaves a tappable cover.
        eq(W.coverHeight(200, 60, 36, "compact"), 48)
        eq(W.coverHeight(200, 60, 36, "fill"), 48)
    end)
end)

describe("home widgets", function()
    it("defaults to one Continue Reading widget", function()
        local slots = W.slots({})
        eq(#slots, 1)
        eq(slots[1].kind, "continue")
        eq(W.customized({}), false)
    end)

    it("an unchecked Show Continue Reading is no widgets", function()
        local slots = W.defaultFromContinue(false)
        eq(#slots, 0)
        eq(W.areaVisible(slots, { tab = "books" }), false)
    end)

    it("a saved empty list stays empty and hides the area", function()
        local slots = W.slots({ home_widgets = {}, show_continue = true })
        eq(#slots, 0)
        eq(W.customized({ home_widgets = {} }), true)
        eq(W.areaVisible(slots, { tab = "books" }), false)
    end)

    it("keeps at most two widgets and drops None", function()
        local slots = W.normalize({
            { kind = "continue" },
            { kind = "none" },
            { kind = "favorites" },
            { kind = "series", name = "Oz" },
        })
        eq(#slots, 2)
        eq(slots[1].kind, "continue")
        eq(slots[2].kind, "favorites")
    end)

    it("uses the same gates as Continue reading", function()
        local slots = { { kind = "favorites" } }
        eq(W.areaVisible(slots, { tab = "books" }), true)
        eq(W.areaVisible(slots, { tab = "books", query = "emma" }), false)
        eq(W.areaVisible(slots, { tab = "books", filter = "unread" }), false, "a filter hides the widgets by default")
        eq(W.areaVisible(slots, { tab = "books", filter = "unread", filter_expands = false }), true)
        eq(W.areaVisible(slots, { tab = "authors" }), false)
        eq(W.areaVisible(slots, { tab = "books", group = {} }), false)
        eq(W.areaVisible(slots, { tab = "books", keyboard = true }), false)
    end)

    it("labels match the issue's names", function()
        eq(W.label({ kind = "continue" }), "Continue Reading")
        eq(W.label({ kind = "favorites" }), "Favorites")
        eq(W.label({ kind = "added" }), "Recently added")
        eq(W.label({ kind = "series", name = "Oz" }), "Oz")
        eq(W.label({ kind = "folder", path = "/books/Novels" }), "Novels")
    end)

    it("Favorites, a series, a collection, and a folder each return their books", function()
        local fav = book("/b/a.epub", "Emma")
        local oz = book("/b/oz.epub", "Ozma")
        local ctx = {
            continue = { book("/b/c.epub", "Now") },
            favorites = { fav },
            series = { { name = "Oz", books = { oz } } },
            collections = { { name = "Holiday", books = { book("/b/h.epub", "Carol") } } },
            all = {
                book("/books/Novels/Emma.epub", "Emma"),
                book("/books/Poems/Leaves.epub", "Leaves"),
            },
        }
        eq(W.books({ kind = "continue" }, ctx)[1].title, "Now")
        eq(W.books({ kind = "favorites" }, ctx)[1], fav)
        eq(W.books({ kind = "series", name = "Oz" }, ctx)[1], oz)
        eq(W.books({ kind = "series", name = "Missing" }, ctx)[1], nil)
        eq(W.books({ kind = "collection", name = "Holiday" }, ctx)[1].title, "Carol")
        local folder = W.books({ kind = "folder", path = "/books/Novels" }, ctx)
        eq(#folder, 1)
        eq(folder[1].title, "Emma")
    end)

    it("switching a slot and removing it with None", function()
        local slots = W.setSlot({ { kind = "continue" } }, 1, { kind = "favorites" })
        eq(slots[1].kind, "favorites")
        slots = W.setSlot(slots, 2, { kind = "series", name = "Oz" })
        eq(#slots, 2)
        eq(slots[2].name, "Oz")
        slots = W.setSlot(slots, 1, { kind = "none" })
        eq(#slots, 1)
        eq(slots[1].kind, "series")
    end)

    it("a title tap expands one of two widgets, and a second tap restores the pair", function()
        eq(W.accordion(1, nil, 1), nil)
        eq(W.accordion(2, nil, 1), 1)
        eq(W.accordion(2, 1, 1), nil)
        eq(W.accordion(2, 1, nil), nil)
        eq(W.accordion(2, nil, 2), 2)
    end)

    it("Recently added is a menu choice and lists the newest file first", function()
        local choice
        for _, item in ipairs(W.CHOICES) do
            if item.kind == "added" then choice = item end
        end
        eq(choice.label, "Recently added")
        eq(choice.pick, nil)
        local books = {
            { path = "/old", title = "Old", modification = 10 },
            { path = "/new", title = "New", modification = 50 },
            { path = "/mid", title = "Mid", modification = 20 },
        }
        local got = W.books({ kind = "added" }, { all = books })
        eq(got[1].title, "New")
        eq(got[2].title, "Mid")
        eq(got[3].title, "Old")
        eq(books[1].title, "Old", "the library list is not reordered")
    end)

    it("remembers a page per widget, and a new map does not change the old one", function()
        local pages = W.rememberPage(nil, { kind = "continue" }, 3)
        eq(W.storedPage(pages, { kind = "continue" }), 3)
        eq(W.storedPage(nil, { kind = "continue" }), nil)
        local again = W.rememberPage(pages, { kind = "folder", path = "/books/Novels" }, 2)
        eq(W.storedPage(pages, { kind = "folder", path = "/books/Novels" }), nil)
        eq(W.storedPage(again, { kind = "continue" }), 3)
        eq(W.storedPage(again, { kind = "folder", path = "/books/Novels" }), 2)
        eq(W.pageKey({ kind = "series", name = "Oz" }) ~= W.pageKey({ kind = "series", name = "Mars" }), true)
        eq(W.storedPage(W.rememberPage(nil, { kind = "continue" }, 0), { kind = "continue" }), 1)
    end)

    it("folder choices are the directories the books live in", function()
        local dirs = W.folderChoices({
            book("/mnt/books/Novels/a.epub"),
            book("/mnt/books/Novels/b.epub"),
            book("/mnt/books/Poems/c.epub"),
        })
        eq(#dirs, 2)
        eq(dirs[1], "/mnt/books/Novels")
        eq(dirs[2], "/mnt/books/Poems")
    end)
end)

describe("smart discovery widgets", function()
    local function bk(o)
        local b = { path = o.path, title = o.title or o.path }
        for k, v in pairs(o) do b[k] = v end
        return b
    end

    it("next in series: first unread volume after a started or finished one", function()
        local books = {
            bk{ path = "/oz1", series = "Oz", series_index = 1, status = "complete" },
            bk{ path = "/oz2", series = "Oz", series_index = 2, status = "new" },
            bk{ path = "/oz3", series = "Oz", series_index = 3 },
            bk{ path = "/mars1", series = "Mars", series_index = 1, status = "reading", percent = 0.3 },
            bk{ path = "/mars2", series = "Mars", series_index = 2 },
            bk{ path = "/dune1", series = "Dune", series_index = 1 },
            bk{ path = "/dune2", series = "Dune", series_index = 2 },
            bk{ path = "/done1", series = "Done", series_index = 1, status = "complete" },
            bk{ path = "/plain", title = "No series" },
        }
        local got = W.nextInSeries(books)
        eq(#got, 2, "one per qualifying series, shelf ordered by series name")
        eq(got[1].path, "/mars2")
        eq(got[2].path, "/oz2")
        -- via the widget book source too
        local via = W.books({ kind = "next_in_series" }, { all = books })
        eq(#via, 2)
        eq(via[2].path, "/oz2")
        eq(W.label({ kind = "next_in_series" }), "Next in series")
    end)

    it("finish tonight: reading books with at most two hours left, soonest first", function()
        local books = {
            bk{ path = "/a", status = "reading", time_left = 3600 },
            bk{ path = "/b", status = "reading", time_left = 900 },
            bk{ path = "/c", status = "reading", time_left = 7200 },
            bk{ path = "/d", status = "reading", time_left = 7201 },
            bk{ path = "/e", status = "reading", time_left = 0 },
            bk{ path = "/f", status = "reading" },
            bk{ path = "/g", status = "new", time_left = 600 },
            bk{ path = "/h", status = "complete", time_left = 600 },
        }
        local got = W.finishTonight(books)
        eq(#got, 3)
        eq(got[1].path, "/b")
        eq(got[2].path, "/a")
        eq(got[3].path, "/c")
        eq(W.label({ kind = "finish_tonight" }), "Finish tonight")
    end)

    it("dusty shelf: reading books untouched for over 30 days, oldest first", function()
        local now = 100 * 86400
        local books = {
            bk{ path = "/old", status = "reading", last_opened = 10 * 86400 },
            bk{ path = "/older", status = "reading", last_opened = 5 * 86400 },
            bk{ path = "/edge", status = "reading", last_opened = 70 * 86400 },
            bk{ path = "/recent", status = "reading", last_opened = 99 * 86400 },
            bk{ path = "/never", status = "reading" },
            bk{ path = "/finished-long-ago", status = "complete", last_opened = 1 * 86400 },
        }
        local got = W.dustyShelf(books, now)
        eq(#got, 2, "exactly 30 days old is not dusty yet")
        eq(got[1].path, "/older")
        eq(got[2].path, "/old")
        local via = W.books({ kind = "dusty" }, { all = books, now = now })
        eq(#via, 2)
        eq(W.label({ kind = "dusty" }), "Dusty shelf")
    end)

    it("the three kinds are in the slot picker", function()
        local seen = {}
        for _, c in ipairs(W.CHOICES) do seen[c.kind] = c.label end
        eq(seen.next_in_series, "Next in series")
        eq(seen.finish_tonight, "Finish tonight")
        eq(seen.dusty, "Dusty shelf")
        local slots = W.normalize({ { kind = "dusty" }, { kind = "finish_tonight" } })
        eq(#slots, 2)
        eq(slots[1].kind, "dusty")
    end)
end)

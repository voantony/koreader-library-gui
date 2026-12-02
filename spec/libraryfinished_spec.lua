-- Book Finished celebration: model stats, next-up choice and star rating.
local Finished = require("libraryfinished")

local function book(path, extra)
    local b = { path = path, title = path, status = "new" }
    for k, v in pairs(extra or {}) do b[k] = v end
    return b
end

describe("finished: stats", function()
    it("computes time, pages and pace from book_stats", function()
        local m = Finished.buildModel(
            book("/b/dune.epub", { title = "Dune", pages = 412 }),
            { total_time = 5 * 3600, pages_read = 412 })
        eq(m.total_time, 18000)
        eq(m.time_label, "5h")
        eq(m.pages_read, 412)
        eq(m.pages_label, "412 pages")
        eq(m.pages_per_hour, 412 / 5)
        eq(m.minutes_per_page, 300 / 412)
        eq(m.pace_label, "82 pages/hr")
    end)

    it("accepts the other stat key spellings", function()
        local m = Finished.buildModel(book("/b/a.epub", {}), { seconds = 5400, pages = 90 })
        eq(m.total_time, 5400)
        eq(m.time_label, "1h 30m")
        eq(m.pages_read, 90)
        eq(m.pace_label, "60 pages/hr")
        local m2 = Finished.buildModel(book("/b/a.epub", {}), { duration = 2700 })
        eq(m2.total_time, 2700)
        eq(m2.time_label, "45m")
    end)

    it("falls back to the book's pages when no stats were kept", function()
        local m = Finished.buildModel(book("/b/a.epub", { pages = 320 }))
        eq(m.pages_read, 320)
        eq(m.total_time, 0)
        eq(m.pages_per_hour, nil)
        eq(m.minutes_per_page, nil)
        eq(m.pace_label, "—")
    end)

    it("derives pages read from percent when only that is known", function()
        local m = Finished.buildModel(book("/b/a.epub", { pages = 200, percent = 0.5 }),
            { total_time = 3600 })
        eq(m.pages_read, 100)
        eq(m.pages_per_hour, 100)
    end)

    it("clamps pages read to the page count and survives empty input", function()
        local m = Finished.buildModel(book("/b/a.epub", { pages = 100 }),
            { total_time = -5, pages_read = 250 })
        eq(m.pages_read, 100)
        eq(m.total_time, 0)
        local empty = Finished.buildModel(nil, nil, nil, nil, nil)
        eq(empty.pages_read, 0)
        eq(empty.time_label, "0m")
        eq(empty.next_book, nil)
        eq(#empty.suggestions, 0)
    end)

    it("formats durations and slow paces", function()
        eq(Finished.formatDuration(0), "0m")
        eq(Finished.formatDuration(59), "1m")
        eq(Finished.formatDuration(3600), "1h")
        eq(Finished.formatDuration(7500), "2h 5m")
        eq(Finished.formatPages(1), "1 page")
        local slow = Finished.buildModel(book("/b/a.epub", {}),
            { total_time = 3600, pages_read = 12 })
        eq(slow.pace_label, "12 pages/hr")
        local slower = Finished.buildModel(book("/b/a.epub", {}),
            { total_time = 36000, pages_read = 100 })
        eq(slower.pace_label, "10 pages/hr")
    end)
end)

describe("finished: next in series", function()
    local dune = book("/b/dune.epub",
        { title = "Dune", series = "Dune", series_index = 1, status = "complete" })
    local messiah = book("/b/messiah.epub",
        { title = "Dune Messiah", series = "Dune", series_index = 2 })
    local children = book("/b/children.epub",
        { title = "Children of Dune", series = "Dune", series_index = 3 })
    local other = book("/b/other.epub", { title = "Unrelated", authors = "Someone Else" })

    it("picks the exact next unread volume", function()
        local m = Finished.buildModel(dune, nil, { dune, children, messiah, other })
        eq(m.next_book.path, "/b/messiah.epub")
        eq(m.next_label, "Book 2 — Dune Messiah")
    end)

    it("skips volumes already finished", function()
        local done2 = book("/b/messiah.epub",
            { title = "Dune Messiah", series = "Dune", series_index = 2, status = "complete" })
        local m = Finished.buildModel(dune, nil, { dune, done2, children })
        eq(m.next_book.path, "/b/children.epub")
    end)

    it("ignores copies of the finished volume and other series", function()
        local copy = book("/b/dune.pdf",
            { title = "Dune (PDF)", series = "Dune", series_index = 1 })
        local m = Finished.buildModel(dune, nil, { dune, copy, other })
        eq(m.next_book, nil)
    end)

    it("an explicit next_in_series argument wins over the computed one", function()
        local m = Finished.buildModel(dune, nil, { dune, messiah, children }, nil, children)
        eq(m.next_book.path, "/b/children.epub")
    end)

    it("series priority: the next volume is not repeated as a suggestion", function()
        local want = { messiah }
        local m = Finished.buildModel(dune, nil, { dune, messiah, children }, want)
        eq(m.next_book.path, "/b/messiah.epub")
        for _, s in ipairs(m.suggestions) do
            if s.path == "/b/messiah.epub" then error("next book repeated in suggestions") end
        end
    end)
end)

describe("finished: want-to-read fallback", function()
    local solo = book("/b/solo.epub", { title = "Solo", authors = "Ann Author", status = "complete" })

    it("uses Want to Read when there is no series next", function()
        local w1 = book("/b/w1.epub", { title = "Wanted One", authors = "Bob" })
        local w2 = book("/b/w2.epub", { title = "Wanted Two", authors = "Cid" })
        local m = Finished.buildModel(solo, nil, { solo, w1, w2 }, { w1, w2 })
        eq(m.next_book, nil)
        eq(#m.suggestions, 2)
        eq(m.suggestions[1].path, "/b/w1.epub")
        eq(m.suggestions[2].path, "/b/w2.epub")
    end)

    it("resolves Want to Read paths against all_books", function()
        local w1 = book("/b/w1.epub", { title = "Wanted One" })
        local m = Finished.buildModel(solo, nil, { solo, w1 }, { "/b/w1.epub", "/b/gone.epub" })
        eq(#m.suggestions, 1)
        eq(m.suggestions[1].path, "/b/w1.epub")
    end)

    it("fills remaining slots with same-author books, capped at three", function()
        local mine = {}
        for i = 1, 5 do
            mine[#mine + 1] = book("/b/a" .. i .. ".epub",
                { title = "Book " .. i, authors = "Ann Author" })
        end
        local done = book("/b/done.epub",
            { title = "Done", authors = "Ann Author", status = "complete" })
        local all = { solo, done }
        for _, b in ipairs(mine) do all[#all + 1] = b end
        local m = Finished.buildModel(solo, nil, all, { mine[5] })
        eq(#m.suggestions, 3)
        eq(m.suggestions[1].path, "/b/a5.epub") -- Want to Read first
        eq(m.suggestions[2].path, "/b/a1.epub") -- then same author, by title
    end)

    it("never suggests the finished book or a finished book", function()
        local done = book("/b/done.epub", { title = "Done", authors = "Ann Author", status = "complete" })
        local m = Finished.buildModel(solo, nil, { solo, done }, { solo, done })
        eq(#m.suggestions, 0)
    end)
end)

describe("finished: star rating", function()
    it("tap a star sets it, tap the active star clears to 0", function()
        eq(Finished.toggleRating(0, 4), 4)
        eq(Finished.toggleRating(4, 4), 0)
        eq(Finished.toggleRating(4, 2), 2)
        eq(Finished.toggleRating(2, 5), 5)
        eq(Finished.toggleRating(5, 5), 0)
    end)

    it("ignores out-of-range taps and clamps stored ratings", function()
        eq(Finished.toggleRating(3, 0), 3)
        eq(Finished.toggleRating(3, 6), 3)
        eq(Finished.toggleRating(3, nil), 3)
        eq(Finished.clampRating(7), 5)
        eq(Finished.clampRating(-2), 0)
        eq(Finished.clampRating(3.6), 3)
        eq(Finished.clampRating(nil), 0)
    end)

    it("the model carries the book's rating, clamped", function()
        eq(Finished.buildModel(book("/b/a.epub", { rating = 4 })).rating, 4)
        eq(Finished.buildModel(book("/b/a.epub", { rating = 9 })).rating, 5)
        eq(Finished.buildModel(book("/b/a.epub", {})).rating, 0)
    end)
end)

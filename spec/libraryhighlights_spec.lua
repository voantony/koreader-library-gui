local Highlights = require("libraryhighlights")

local BOOK = { path = "/books/dune.epub", title = "Dune", authors = { "Frank Herbert" } }
local BOOK2 = { path = "/books/hobbit.epub", title = "The Hobbit", authors = "J.R.R. Tolkien" }

local function anns()
    return {
        { text = "  Fear is the mind-killer. ", note = " mantra ", color = "yellow",
          drawer = "lighten", chapter = "Chapter 1", page = "/body/p[1]", pageno = 12,
          pos0 = "/body/p[1]/text().0", datetime = "2026-01-02 10:00:00" },
        { text = "The sleeper has awakened.", color = "red", drawer = "lighten",
          chapter = "Chapter 2", pageno = 40, datetime = "2026-01-03 09:00:00" },
        { text = "", note = "no text here", color = "blue" }, -- skipped: no text
        { note = "note only", color = "blue" },               -- skipped: no text
        "not a table",                                        -- skipped
    }
end

describe("libraryhighlights extraction", function()
    it("normalizes a sidecar annotation", function()
        local recs = Highlights.fromAnnotations(BOOK, anns())
        eq(#recs, 2)
        local r = recs[1]
        eq(r.book_path, "/books/dune.epub")
        eq(r.book_title, "Dune")
        eq(r.book_authors, "Frank Herbert")
        eq(r.text, "Fear is the mind-killer.")
        eq(r.note, "mantra")
        eq(r.color, "yellow")
        eq(r.drawer, "lighten")
        eq(r.chapter, "Chapter 1")
        eq(r.page, "/body/p[1]")
        eq(r.pageno, 12)
        eq(r.pos0, "/body/p[1]/text().0")
        eq(r.datetime, "2026-01-02 10:00:00")
    end)

    it("derives pageno from a numeric page and defaults missing fields", function()
        local recs = Highlights.fromAnnotations(BOOK2, { { text = "In a hole", page = 3 } })
        eq(#recs, 1)
        eq(recs[1].pageno, 3)
        eq(recs[1].page, 3)
        eq(recs[1].note, "")
        eq(recs[1].chapter, "")
        eq(recs[1].color, "gray")
        eq(recs[1].book_authors, "J.R.R. Tolkien")
    end)

    it("reads a whole sidecar table or a bare annotations list", function()
        eq(#Highlights.fromSidecar(BOOK, { annotations = anns(), summary = {} }), 2)
        eq(#Highlights.fromSidecar(BOOK, anns()), 2)
        eq(#Highlights.fromSidecar(BOOK, nil), 0)
        eq(#Highlights.fromSidecar(BOOK, {}), 0)
    end)

    it("sorts newest first, undated last in page order", function()
        local items = Highlights.sortItems({
            { text = "old", datetime = "2025-01-01 00:00:00", pageno = 1 },
            { text = "new", datetime = "2026-06-01 00:00:00", pageno = 9 },
            { text = "undated-b", datetime = "", pageno = 5 },
            { text = "undated-a", datetime = "", pageno = 2 },
        })
        eq(items[1].text, "new")
        eq(items[2].text, "old")
        eq(items[3].text, "undated-a")
        eq(items[4].text, "undated-b")
    end)
end)

describe("libraryhighlights colors", function()
    it("maps KOReader colors to canonical names", function()
        eq(Highlights.normalizeColor("yellow"), "yellow")
        eq(Highlights.normalizeColor("red"), "pink")
        eq(Highlights.normalizeColor("pink"), "pink")
        eq(Highlights.normalizeColor("BLUE"), "blue")
        eq(Highlights.normalizeColor("grey"), "gray")
        eq(Highlights.normalizeColor("chartreuse"), "gray")
        eq(Highlights.normalizeColor(nil), "gray")
    end)

    it("gives every color a Kaleido hex and a distinct B&W label", function()
        local labels = {}
        for _, name in ipairs({ "yellow", "pink", "blue", "green", "orange", "purple", "gray" }) do
            local info = Highlights.colorInfo(name)
            eq(info.name, name)
            assert(info.hex:match("^#%x%x%x%x%x%x$"), info.hex)
            assert(not labels[info.label], "duplicate label " .. info.label)
            labels[info.label] = true
        end
        eq(Highlights.colorInfo("red").hex, Highlights.colorInfo("pink").hex)
        eq(Highlights.colorInfo("red").label, "Pink")
    end)
end)

describe("libraryhighlights filter", function()
    local items = Highlights.fromAnnotations(BOOK, anns())
    items[#items + 1] = Highlights.fromAnnotations(BOOK2, {
        { text = "Not all those who wander are lost", color = "blue", note = "poem", pageno = 99 },
    })[1]

    it("filters by color, with red stored as pink", function()
        eq(#Highlights.filter(items, { color = "yellow" }), 1)
        eq(#Highlights.filter(items, { color = "pink" }), 1)
        eq(#Highlights.filter(items, { color = "red" }), 1)
        eq(#Highlights.filter(items, { color = "all" }), 3)
        eq(#Highlights.filter(items, {}), 3)
    end)

    it("filters to notes only, by flag and by the Notes chip", function()
        eq(#Highlights.filter(items, { has_note = true }), 2)
        eq(#Highlights.filter(items, { has_note = false }), 1)
        eq(#Highlights.filter(items, { color = "notes" }), 2)
    end)

    it("filters by book", function()
        local only = Highlights.filter(items, { book_path = "/books/hobbit.epub" })
        eq(#only, 1)
        eq(only[1].book_title, "The Hobbit")
    end)

    it("searches text, notes, titles and chapters", function()
        eq(#Highlights.filter(items, { query = "mind-killer" }), 1)
        eq(#Highlights.filter(items, { query = "mantra" }), 1)
        eq(#Highlights.filter(items, { query = "hobbit" }), 1)
        eq(#Highlights.filter(items, { query = "wander lost" }), 1)
        eq(#Highlights.filter(items, { query = "nothing matches this" }), 0)
        eq(#Highlights.filter(items, { query = "" }), 3)
    end)

    it("forgives typos the way the library search does", function()
        -- "sleepr" is one edit from "sleeper" (budget 1 for 6 letters)
        eq(#Highlights.filter(items, { query = "sleepr" }), 1)
        eq(#Highlights.filter(items, { query = "mind-killer" }), 1)
    end)
end)

describe("libraryhighlights markdown", function()
    it("groups by book, then chapter, with notes and attribution", function()
        local items = Highlights.fromAnnotations(BOOK, anns())
        items[#items + 1] = Highlights.fromAnnotations(BOOK2, {
            { text = "Not all those who wander are lost", color = "blue", note = "poem", pageno = 99 },
        })[1]
        local md = Highlights.toMarkdown(items, "My Highlights")
        assert(md:find("# My Highlights", 1, true))
        assert(md:find("## Dune", 1, true))
        assert(md:find("*Frank Herbert*", 1, true))
        assert(md:find("### Chapter 1", 1, true))
        assert(md:find("> Fear is the mind-killer.", 1, true))
        assert(md:find("**Note:** mantra", 1, true))
        assert(md:find("— Yellow · p. 12 · 2026-01-02", 1, true))
        assert(md:find("## The Hobbit", 1, true))
        assert(md:find("— Blue · p. 99", 1, true))
        -- Dune (first seen) comes before The Hobbit.
        assert(md:find("## Dune", 1, true) < md:find("## The Hobbit", 1, true))
        -- Chapter 1 before Chapter 2.
        assert(md:find("### Chapter 1", 1, true) < md:find("### Chapter 2", 1, true))
    end)

    it("quotes multi-line text line by line and defaults the title", function()
        local md = Highlights.toMarkdown({ { book_path = "/b", book_title = "B", text = "one\ntwo", color = "green" } })
        assert(md:find("# Highlights", 1, true))
        assert(md:find("> one\n> two", 1, true))
        assert(md:find("— Green", 1, true))
    end)
end)

describe("libraryhighlights cache", function()
    it("only re-reads sidecars whose mtime changed", function()
        local cache = Highlights.newCache()
        local reads = {}
        local store = {
            ["/a.epub"] = { annotations = { { text = "A1", color = "yellow" } } },
            ["/b.epub"] = { annotations = { { text = "B1", color = "blue" } } },
        }
        local function read(book)
            reads[book.path] = (reads[book.path] or 0) + 1
            return store[book.path]
        end
        local books = {
            { path = "/a.epub", sc_mtime = 10, title = "A" },
            { path = "/b.epub", sc_mtime = 20, title = "B" },
        }
        local items, stats = Highlights.collect(cache, books, read)
        eq(#items, 2)
        eq(stats.read, 2)
        eq(stats.reused, 0)

        items, stats = Highlights.collect(cache, books, read)
        eq(#items, 2)
        eq(stats.read, 0)
        eq(stats.reused, 2)
        eq(reads["/a.epub"], 1)

        -- /a changes, /b is dropped from the library.
        store["/a.epub"] = { annotations = { { text = "A2", color = "green" }, { text = "A3" } } }
        items, stats = Highlights.collect(cache, { { path = "/a.epub", sc_mtime = 11, title = "A" } }, read)
        eq(stats.read, 1)
        eq(stats.dropped, 1)
        eq(#items, 2)
        eq(items[1].text, "A2")
        eq(reads["/b.epub"], 1)
    end)

    it("survives a failing reader", function()
        local cache = Highlights.newCache()
        local items, stats = Highlights.collect(cache,
            { { path = "/x.epub", sc_mtime = 1 } },
            function() error("boom") end)
        eq(#items, 0)
        eq(stats.read, 1)
    end)
end)

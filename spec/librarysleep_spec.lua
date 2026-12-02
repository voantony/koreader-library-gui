-- Sleep Screen Studio (librarysleep.lua): modes, snapshot/restore.
local Sleep = require("librarysleep")

local function store(init)
    local t = {}
    for k, v in pairs(init or {}) do t[k] = v end
    return t, {
        read = function(k) return t[k] end,
        save = function(k, v) t[k] = v end,
        del = function(k) t[k] = nil end,
    }
end

local PNG = "/cache/library_sleep.png"

describe("sleep screen studio modes", function()
    it("normalizes modes and reads legacy settings", function()
        eq(Sleep.normalizeMode("cover"), "cover")
        eq(Sleep.normalizeMode("cover_progress"), "cover_progress")
        eq(Sleep.normalizeMode("stats_card"), "stats_card")
        eq(Sleep.normalizeMode("bogus"), "off")
        eq(Sleep.normalizeMode(nil), "off")
        eq(Sleep.modeFromSettings(nil), "off")
        eq(Sleep.modeFromSettings({}), "off")
        eq(Sleep.modeFromSettings({ sleep_cover_prev = {} }), "cover")
        eq(Sleep.modeFromSettings({ sleep_mode = "stats_card" }), "stats_card")
        eq(Sleep.modeFromSettings({ sleep_mode = "nope" }), "off")
    end)

    it("cover mode is full-bleed and snapshots every touched key", function()
        local t, gs = store{
            screensaver_type = "random_image",
            screensaver_dir = "/pics",
            screensaver_message = "old message",
            screensaver_show_message = false,
        }
        local prev = Sleep.applyMode(gs, "cover")
        eq(t.screensaver_type, "cover")
        eq(t.screensaver_stretch_images, true)
        eq(t.screensaver_show_message, false)
        eq(Sleep.currentMode(gs, PNG), "cover")
        eq(Sleep.isOn(gs, PNG), true)
        -- the snapshot holds every key in Sleep.KEYS, set or not
        for _, k in ipairs(Sleep.KEYS) do
            eq(type(prev[k]), "table", k)
        end
        eq(prev.screensaver_type.value, "random_image")
        eq(prev.screensaver_message.value, "old message")
        eq(prev.screensaver_document_cover.value, nil)
        eq(t[Sleep.SNAPSHOT_KEY], prev)
    end)

    it("off restores the snapshot exactly, deleting unset keys", function()
        local t, gs = store{
            screensaver_type = "random_image",
            screensaver_hide_cover_in_filemanager = true,
            screensaver_message = "keep me",
        }
        Sleep.applyMode(gs, "cover_progress", { message = "Emma — 42%" })
        eq(t.screensaver_type, "cover")
        eq(t.screensaver_hide_cover_in_filemanager, false)
        eq(t.screensaver_show_message, true)
        eq(t.screensaver_message, "Emma — 42%")
        eq(Sleep.currentMode(gs, PNG), "cover_progress")
        Sleep.applyMode(gs, "off")
        eq(t.screensaver_type, "random_image")
        eq(t.screensaver_hide_cover_in_filemanager, true)
        eq(t.screensaver_message, "keep me")
        eq(t.screensaver_stretch_images, nil)
        eq(t.screensaver_show_message, nil)
        eq(t.screensaver_document_cover, nil)
        eq(t[Sleep.SNAPSHOT_KEY], nil)
        eq(Sleep.currentMode(gs, PNG), "off")
    end)

    it("switching modes never re-snapshots; re-enabling after off does", function()
        local t, gs = store{ screensaver_type = "disable" }
        local first = Sleep.applyMode(gs, "cover")
        Sleep.applyMode(gs, "stats_card", { image_path = PNG })
        eq(t.screensaver_type, "document_cover")
        eq(t.screensaver_document_cover, PNG)
        eq(Sleep.currentMode(gs, PNG), "stats_card")
        eq(t[Sleep.SNAPSHOT_KEY], first, "mode switch keeps the first snapshot")
        Sleep.applyMode(gs, "off")
        eq(t.screensaver_type, "disable")
        eq(t.screensaver_document_cover, nil)
        -- change KOReader's own setting, then turn a mode on again:
        -- the new snapshot must capture the new value, not the old one
        t.screensaver_type = "random_image"
        local second = Sleep.applyMode(gs, "cover")
        eq(second.screensaver_type.value, "random_image")
        Sleep.applyMode(gs, "off")
        eq(t.screensaver_type, "random_image")
    end)

    it("a document_cover pointing elsewhere is not claimed as stats_card", function()
        local _, gs = store{
            screensaver_type = "document_cover",
            screensaver_document_cover = "/someone/elses.png",
        }
        eq(Sleep.currentMode(gs, PNG), "off")
        eq(Sleep.isOn(gs, PNG), false)
    end)

    it("cover hidden in the file manager reads as off, like Core", function()
        local _, gs = store{
            screensaver_type = "cover",
            screensaver_hide_cover_in_filemanager = true,
        }
        eq(Sleep.currentMode(gs, PNG), "off")
    end)

    it("disable with no snapshot falls back to KOReader's default", function()
        local t, gs = store{ screensaver_type = "cover" }
        Sleep.disable(gs)
        eq(t.screensaver_type, "disable")
        local t2, gs2 = store{ screensaver_type = "random_image" }
        Sleep.disable(gs2)
        eq(t2.screensaver_type, "random_image", "an unrelated sleep screen is left alone")
    end)

    it("progress message joins title, percent and time left", function()
        eq(Sleep.progressMessage({ title = "Emma", percent = 0.42, time_left = 11400 }),
            "Emma — 42% · about 3 h left")
        eq(Sleep.progressMessage({ title = "Emma", percent = 0.5, time_left = 1500 }),
            "Emma — 50% · about 25 min left")
        eq(Sleep.progressMessage({ title = "Emma" }), "Emma")
        eq(Sleep.progressMessage({ percent = 1 }), "100%")
        eq(Sleep.progressMessage({}), nil)
        eq(Sleep.progressMessage(nil), nil)
    end)

    it("stats card lines carry cover book, week totals and streak", function()
        local summary = {
            week = { seconds = 7380, pages = 121 },
            streak = 4,
            today = { seconds = 1800, pages = 30 },
        }
        local lines = Sleep.statsCardLines(summary,
            { title = "Emma", authors = "Jane Austen", percent = 0.42 })
        eq(lines[1], "Emma")
        eq(lines[2], "Jane Austen")
        eq(lines[3], "42% read")
        eq(lines[4], "This week: 2 h 3 min · 121 pages")
        eq(lines[5], "Reading streak: 4 days")
        eq(lines[6], "Today: 30 min")
        local bare = Sleep.statsCardLines(nil, nil)
        eq(#bare, 1)
        eq(Sleep.pngPath("/data/cache"), "/data/cache/library_sleep.png")
        eq(Sleep.pngPath("/data/cache/"), "/data/cache/library_sleep.png")
        eq(Sleep.pngPath(nil), nil)
    end)

    it("cover_progress sets bottom message position and restores previous value on off", function()
        local t, gs = store{
            screensaver_type = "disable",
            screensaver_message_position = "middle",
        }
        Sleep.applyMode(gs, "cover_progress", { message = "Dune — 25%" })
        eq(t.screensaver_message_position, "bottom")
        Sleep.applyMode(gs, "off")
        eq(t.screensaver_message_position, "middle")

        local t2, gs2 = store{ screensaver_type = "disable" }
        Sleep.applyMode(gs2, "cover_progress", { message = "Dune — 25%" })
        eq(t2.screensaver_message_position, "bottom")
        Sleep.applyMode(gs2, "off")
        eq(t2.screensaver_message_position, nil)
    end)

    it("refreshProgressMessage updates cover_progress pill without touching snapshot", function()
        local t, gs = store{ screensaver_type = "random_image", screensaver_message = "orig" }
        local snap = Sleep.applyMode(gs, "cover_progress", { message = "Dune — 10%" })
        eq(Sleep.refreshProgressMessage(gs, { title = "Dune", percent = 0.65, time_left = 3600 }), true)
        eq(t.screensaver_message, "Dune — 65% · about 60 min left")
        eq(t.screensaver_message_position, "bottom")
        eq(t[Sleep.SNAPSHOT_KEY], snap)

        Sleep.applyMode(gs, "cover")
        eq(Sleep.refreshProgressMessage(gs, { title = "Dune", percent = 0.7 }), false)
    end)

    it("applyMode off disables KOReader-enabled cover sleep even without a snapshot", function()
        local t, gs = store{ screensaver_type = "cover" }
        Sleep.applyMode(gs, "off")
        eq(t.screensaver_type, "disable")
        eq(Sleep.currentMode(gs, PNG), "off")
    end)

    it("findBookForPath resolves by_path, books list, open_path, and file_key", function()
        local b1 = { path = "/mnt/us/books/dune.epub", title = "Dune", percent = 0.42 }
        local b2 = { path = "/mnt/base-us/books/emma.epub", open_path = "/mnt/us/books/emma.epub", title = "Emma" }
        local by_path = { [b1.path] = b1 }
        eq(Sleep.findBookForPath({ b1, b2 }, by_path, "/mnt/us/books/dune.epub"), b1)
        eq(Sleep.findBookForPath({ b1, b2 }, {}, "/mnt/us/books/emma.epub"), b2)
        local key = function(p) return p:gsub("^/mnt/base%-us/", "/mnt/us/"):lower() end
        eq(Sleep.findBookForPath({ b1, b2 }, {}, "/mnt/base-us/books/DUNE.EPUB", key), b1)
        eq(Sleep.findBookForPath({ b1, b2 }, {}, "/missing.epub", key), nil)
    end)
end)

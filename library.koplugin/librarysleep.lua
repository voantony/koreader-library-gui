--[[--
Sleep Screen Studio: more than the shipped "cover of last book" toggle.

Modes:
  off            KOReader's own sleep screen, exactly as it was before
                 the Library touched it (snapshot restored).
  cover          Full-bleed cover of the last book
                 (screensaver_type = "cover", screensaver_stretch_images).
  cover_progress Cover plus KOReader's sleep-screen message as a bottom
                 progress pill (screensaver_show_message /
                 screensaver_message): title, percent, time left.
  stats_card     A rendered PNG card (current cover + this week's reading
                 stats and streak, from librarystats.lua) shown through
                 KOReader's document_cover screensaver
                 (screensaver_document_cover = <cache>/library_sleep.png),
                 re-rendered on suspend by the glue below.

Everything the modes touch is snapshotted first (all screensaver_* keys in
Sleep.KEYS) into the `library_sleep_prev` setting; choosing Off restores
that snapshot exactly, deleting keys that were unset. Switching between
non-off modes never re-snapshots, so the original values survive. Turning
a mode on again after Off takes a fresh snapshot.

The parts above the "KOReader glue" line are plain Lua over a small
settings view `gs` ({ read, save, del }, the same shape Core.sleepCover*
uses) and are covered by spec/librarysleep_spec.lua. Core.sleepCoverOn /
Enable / Disable keep their exact v0.8.1 behaviour; this module is the
mode-aware layer on top of the same keys.
--]]

local Sleep = {}

Sleep.MODES = { "off", "cover", "cover_progress", "stats_card" }

Sleep.MODE_LABELS = {
    off = "Off (KOReader's sleep screen)",
    cover = "Book cover",
    cover_progress = "Book cover + progress",
    stats_card = "Stats card",
}

--- Every screensaver_* key any mode writes. Snapshot/restore covers all
-- of them, so Off is a perfect undo.
Sleep.KEYS = {
    "screensaver_type",
    "screensaver_hide_cover_in_filemanager",
    "screensaver_stretch_images",
    "screensaver_show_message",
    "screensaver_message",
    "screensaver_message_position",
    "screensaver_document_cover",
}

--- Where the pre-Library values live while a mode is on.
Sleep.SNAPSHOT_KEY = "library_sleep_prev"

--- File name of the rendered stats card inside the cache folder.
Sleep.PNG_NAME = "library_sleep.png"

local VALID = {}
for _, m in ipairs(Sleep.MODES) do VALID[m] = true end

--- A stored/given mode, or "off" for anything unknown.
function Sleep.normalizeMode(mode)
    if type(mode) == "string" and VALID[mode] then return mode end
    return "off"
end

--- The mode a plugin settings table asks for (settings.sleep_mode).
-- A v0.8.1 settings table has no sleep_mode: the old boolean cover toggle
-- (sleep_cover_prev present, set by toggleSleepCover) reads as "cover".
function Sleep.modeFromSettings(settings)
    if type(settings) ~= "table" then return "off" end
    if settings.sleep_mode ~= nil then return Sleep.normalizeMode(settings.sleep_mode) end
    if settings.sleep_cover_prev ~= nil then return "cover" end
    return "off"
end

--- Snapshot of every touched key: prev[key] = { value = v }, with
-- value nil when the key was unset (the Core.sleepCover* shape).
function Sleep.snapshot(gs)
    local prev = {}
    for _, k in ipairs(Sleep.KEYS) do prev[k] = { value = gs.read(k) } end
    return prev
end

--- Put a snapshot back exactly: unset keys are deleted again.
function Sleep.restore(gs, prev)
    if type(prev) ~= "table" then return false end
    for _, k in ipairs(Sleep.KEYS) do
        local v = prev[k] and prev[k].value
        if v == nil then gs.del(k) else gs.save(k, v) end
    end
    return true
end

--- The snapshot currently stored in gs, or nil.
function Sleep.storedSnapshot(gs)
    local prev = gs.read(Sleep.SNAPSHOT_KEY)
    if type(prev) == "table" then return prev end
    return nil
end

--- Which mode the live screensaver settings describe. `image_path` is
-- the stats-card PNG path; a document_cover pointing anywhere else is
-- the reader's own choice and reads as "off" (not ours to claim).
function Sleep.currentMode(gs, image_path)
    local t = gs.read("screensaver_type")
    if t == "document_cover" then
        if image_path and gs.read("screensaver_document_cover") == image_path then
            return "stats_card"
        end
        return "off"
    end
    if t ~= "cover" then return "off" end
    if gs.read("screensaver_hide_cover_in_filemanager") == true then return "off" end
    if gs.read("screensaver_show_message") == true then return "cover_progress" end
    return "cover"
end

--- True for any mode that shows something of ours.
function Sleep.isOn(gs, image_path)
    return Sleep.currentMode(gs, image_path) ~= "off"
end

--- "Emma — 42% · about 3 h left" style pill text for cover_progress.
-- Parts that are unknown are left out; nil when nothing is known.
function Sleep.progressMessage(book)
    if type(book) ~= "table" then return nil end
    local parts = {}
    local title = book.title or book.name
    if type(title) == "string" and title ~= "" then parts[#parts + 1] = title end
    local pct = tonumber(book.percent)
    if pct and pct > 0 and pct < 1 then
        parts[#parts + 1] = string.format("%d%%", math.floor(pct * 100 + 0.5))
    elseif pct and pct >= 1 then
        parts[#parts + 1] = "100%"
    end
    local left = tonumber(book.time_left)
    if left and left > 0 then
        local mins = math.floor(left / 60 + 0.5)
        if mins >= 120 then
            parts[#parts + 1] = string.format("about %d h left", math.floor(mins / 60 + 0.5))
        elseif mins >= 1 then
            parts[#parts + 1] = string.format("about %d min left", mins)
        end
    end
    if #parts == 0 then return nil end
    if #parts == 1 then return parts[1] end
    local rest = {}
    for i = 2, #parts do rest[#rest + 1] = parts[i] end
    return parts[1] .. " — " .. table.concat(rest, " · ")
end

--- Lines of the stats card, top to bottom. `summary` is a
-- librarystats Stats.summarize result (or Stats.missing); `book` is the
-- current/last book record. Pure text: the glue draws exactly these.
function Sleep.statsCardLines(summary, book)
    local lines = {}
    if type(book) == "table" then
        local title = book.title or book.name
        if type(title) == "string" and title ~= "" then lines[#lines + 1] = title end
        if type(book.authors) == "string" and book.authors ~= "" then
            lines[#lines + 1] = (book.authors:gsub("\n", ", "))
        end
        local pct = tonumber(book.percent)
        if pct and pct > 0 then
            lines[#lines + 1] = string.format("%d%% read", math.floor(math.min(pct, 1) * 100 + 0.5))
        end
    end
    if type(summary) == "table" and summary.week then
        local secs = tonumber(summary.week.seconds) or 0
        local h = math.floor(secs / 3600)
        local m = math.floor((secs % 3600) / 60 + 0.5)
        local time = h > 0 and string.format("%d h %d min", h, m)
            or string.format("%d min", m)
        lines[#lines + 1] = string.format("This week: %s · %d pages",
            time, math.floor(tonumber(summary.week.pages) or 0))
        local streak = math.floor(tonumber(summary.streak) or 0)
        if streak == 1 then
            lines[#lines + 1] = "Reading streak: 1 day"
        elseif streak > 1 then
            lines[#lines + 1] = string.format("Reading streak: %d days", streak)
        end
        local today = summary.today and tonumber(summary.today.seconds) or 0
        if today > 0 then
            lines[#lines + 1] = string.format("Today: %d min", math.floor(today / 60 + 0.5))
        end
    end
    if #lines == 0 then lines[1] = "Happy reading" end
    return lines
end

--- Apply `mode`. Returns the snapshot in force (the stored one when a
-- mode was already on, a fresh one when this call turned a mode on from
-- Off), or nil when the result is Off with nothing stored.
-- opts: { image_path = stats PNG path, message = cover_progress pill }.
function Sleep.applyMode(gs, mode, opts)
    mode = Sleep.normalizeMode(mode)
    opts = opts or {}
    if mode == "off" then
        local prev = Sleep.storedSnapshot(gs)
        if prev then
            Sleep.restore(gs, prev)
            gs.del(Sleep.SNAPSHOT_KEY)
        elseif Sleep.currentMode(gs, opts.image_path) ~= "off" then
            -- Cover sleep chosen in KOReader's own menus (no Library snapshot):
            -- turn it off to KOReader's default, matching Core.sleepCoverDisable.
            gs.save("screensaver_type", "disable")
        end
        return nil
    end
    local prev = Sleep.storedSnapshot(gs)
    if not prev then
        prev = Sleep.snapshot(gs)
        gs.save(Sleep.SNAPSHOT_KEY, prev)
    end
    if mode == "cover" or mode == "cover_progress" then
        gs.save("screensaver_type", "cover")
        if gs.read("screensaver_hide_cover_in_filemanager") == true then
            gs.save("screensaver_hide_cover_in_filemanager", false)
        end
        gs.save("screensaver_stretch_images", true)
    end
    if mode == "cover_progress" then
        gs.save("screensaver_show_message", true)
        gs.save("screensaver_message_position", "bottom")
        gs.save("screensaver_message", opts.message or "Reading in progress")
    else
        gs.save("screensaver_show_message", false)
    end
    if mode == "stats_card" then
        gs.save("screensaver_type", "document_cover")
        if opts.image_path then gs.save("screensaver_document_cover", opts.image_path) end
        gs.save("screensaver_stretch_images", true)
    end
    return prev
end

--- Refresh the cover_progress bottom pill right before suspend without
-- touching the stored snapshot. No-op when another sleep mode is active.
function Sleep.refreshProgressMessage(gs, book, fallback)
    if Sleep.currentMode(gs) ~= "cover_progress" then return false end
    local msg = Sleep.progressMessage(book) or fallback or "Reading in progress"
    gs.save("screensaver_message", msg)
    gs.save("screensaver_message_position", "bottom")
    return true
end

--- Match `last_path` against an index's `by_path` map or `books` list
-- (checking path, open_path, and optional `file_key` normalizer).
function Sleep.findBookForPath(books, by_path, last_path, file_key)
    if type(last_path) ~= "string" or last_path == "" then return nil end
    if type(by_path) == "table" and by_path[last_path] then
        return by_path[last_path]
    end
    if type(books) ~= "table" then return nil end
    local want_key = type(file_key) == "function" and file_key(last_path) or nil
    for _, b in ipairs(books) do
        if type(b) == "table" then
            if b.path == last_path or b.open_path == last_path then return b end
            if want_key and type(b.path) == "string" and file_key(b.path) == want_key then
                return b
            end
        end
    end
    return nil
end

--- Off via applyMode, for call sites that think in toggles. The old
-- Core.sleepCoverDisable fallback (no snapshot -> "disable") is kept:
-- a cover sleep screen chosen in KOReader's own menus, with no Library
-- snapshot behind it, turns off to KOReader's default.
function Sleep.disable(gs)
    if Sleep.storedSnapshot(gs) then
        return Sleep.applyMode(gs, "off")
    end
    if gs.read("screensaver_type") == "cover"
        or gs.read("screensaver_type") == "document_cover" then
        gs.save("screensaver_type", "disable")
    end
    return nil
end

----------------------------------------------------------------------------
-- KOReader glue
----------------------------------------------------------------------------

--- Full path of the stats-card PNG: <cache>/library_sleep.png, where
-- <cache> is KOReader's cache folder (the cover cache lives there too).
function Sleep.pngPath(cache_dir)
    if type(cache_dir) ~= "string" or cache_dir == "" then return nil end
    if cache_dir:sub(-1) == "/" then return cache_dir .. Sleep.PNG_NAME end
    return cache_dir .. "/" .. Sleep.PNG_NAME
end

--- Render the stats card PNG at `path`: white page, the book's cover on
-- top (when `cover_bb` is given), then Sleep.statsCardLines in a large
-- face so the card stays crisp on a 300 dpi screen. Does not free
-- `cover_bb`; caller owns it. Returns true on success.
function Sleep.renderStatsCard(path, lines, cover_bb, screen_w, screen_h)
    local ok, err = pcall(function()
        local Blitbuffer = require("ffi/blitbuffer")
        local Font = require("ui/font")
        local RenderText = require("ui/rendertext")
        local Screen = require("device").screen
        local w = screen_w or Screen:getWidth()
        local h = screen_h or Screen:getHeight()
        local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
        bb:fill(Blitbuffer.COLOR_WHITE)
        local y = math.floor(h * 0.06)
        if cover_bb then
            local cw, ch = cover_bb:getWidth(), cover_bb:getHeight()
            local max_h = math.floor(h * 0.52)
            local scale = math.min(w * 0.72 / cw, max_h / ch)
            local src, scaled = cover_bb, nil
            if scale < 1 then
                local RenderImage = require("ui/renderimage")
                scaled = RenderImage:scaleBlitBuffer(cover_bb,
                    math.max(1, math.floor(cw * scale)), math.max(1, math.floor(ch * scale)), false)
                src = scaled
                cw, ch = src:getWidth(), src:getHeight()
            end
            bb:blitFrom(src, math.floor((w - cw) / 2), y, 0, 0, cw, ch)
            if scaled then scaled:free() end
            y = y + ch + math.floor(h * 0.05)
        end
        local face = Font:getFace("cfont", math.max(28, math.floor(w / 22)))
        for i, line in ipairs(lines or {}) do
            local f = i == 1 and Font:getFace("cfont", math.max(36, math.floor(w / 16))) or face
            local size = RenderText:sizeUtf8Text(0, w, f, line, true, false)
            local x = math.max(0, math.floor((w - (size.x or 0)) / 2))
            RenderText:renderUtf8Text(bb, x, y + (f.size or 32), f, line, true, false, false)
            y = y + math.floor((f.size or 32) * 1.7)
            if y > h - 40 then break end
        end
        bb:writePNG(path)
        bb:free()
    end)
    if not ok then
        local logger = require("logger")
        logger.warn("Library sleep: stats card render failed:", err)
        return false
    end
    return true
end

return Sleep

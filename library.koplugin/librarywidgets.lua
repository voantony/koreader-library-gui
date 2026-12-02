--- Home-screen widgets above the book grid (#1).
-- At most two sit side by side. The default, when the reader has not
-- chosen, is the single Continue reading strip the library already had.
-- Long-pressing a widget title switches that slot. "None" removes it.
-- With no widgets left, the books use the full area, as when
-- "Show Continue Reading" is unchecked.
local Core = require("librarycore")
local Widgets = {}

Widgets.MAX = 2

-- Menu order matches the issue: Continue Reading, Favorites, then a
-- series, a collection, or a folder. None hides the slot.
Widgets.CHOICES = {
    { kind = "continue", label = "Continue Reading" },
    { kind = "favorites", label = "Favorites" },
    { kind = "added", label = "Recently added" },
    { kind = "next_in_series", label = "Next in series" },
    { kind = "finish_tonight", label = "Finish tonight" },
    { kind = "dusty", label = "Dusty shelf" },
    { kind = "series", label = "A series", pick = true },
    { kind = "collection", label = "A collection", pick = true },
    { kind = "folder", label = "A folder", pick = true },
    { kind = "none", label = "None" },
}

local function copySpec(spec)
    if type(spec) ~= "table" or type(spec.kind) ~= "string" or spec.kind == "none" or spec.kind == "" then
        return nil
    end
    return {
        kind = spec.kind,
        name = type(spec.name) == "string" and spec.name or nil,
        path = type(spec.path) == "string" and spec.path or nil,
    }
end

--- 0–2 widgets. Drops empty slots. Ignores anything past the second.
function Widgets.normalize(list)
    local out = {}
    if type(list) ~= "table" then return out end
    for _, spec in ipairs(list) do
        local item = copySpec(spec)
        if item then out[#out + 1] = item end
        if #out >= Widgets.MAX then break end
    end
    return out
end

--- What the library shows before the reader has saved a choice.
-- Continue reading on (the shipped default) is one Continue Reading widget.
-- The old toggle off is no widgets.
function Widgets.defaultFromContinue(show_continue)
    if show_continue == false then return {} end
    return { { kind = "continue" } }
end

--- The configured slots. A saved list, even an empty one, wins over the
-- old Show Continue Reading toggle.
function Widgets.slots(settings)
    if type(settings) == "table" and settings.home_widgets ~= nil then
        return Widgets.normalize(settings.home_widgets)
    end
    local show = not (type(settings) == "table" and settings.show_continue == false)
    return Widgets.defaultFromContinue(show)
end

--- True when the saved list is in use. Nil means "keep today's strip".
function Widgets.customized(settings)
    return type(settings) == "table" and settings.home_widgets ~= nil
end

--- Same gates as the Continue reading strip: Books tab, no open shelf,
-- no search, keyboard down. A filter hides the widgets unless
-- `filter_expands` is false (#11). An empty slot list is hidden.
function Widgets.areaVisible(slots, state)
    state = state or {}
    if type(slots) ~= "table" or #slots < 1 then return false end
    if state.tab ~= "books" or state.group then return false end
    if state.query and tostring(state.query):match("%S") then return false end
    if state.keyboard then return false end
    if state.filter_expands ~= false and state.filter and state.filter ~= "all" then return false end
    return true
end

--- "compact" (the shipped 120px cap) unless the reader picked "fill".
-- A v0.7.7 settings table has no widget_covers key, so it stays compact.
function Widgets.coverMode(settings)
    if type(settings) == "table" and settings.widget_covers == "fill" then return "fill" end
    return "compact"
end

--- Cover height for one tile in a home widget.
-- "compact" (the default) is the old cap of 120 pixels, so a tile cannot
-- paint over the grid. "fill" uses the band under the title and stays 2:3
-- inside the slot (#12).
function Widgets.coverHeight(slot_w, body_h, label_h, mode)
    slot_w = math.max(1, math.floor(tonumber(slot_w) or 1))
    body_h = math.max(0, math.floor(tonumber(body_h) or 0))
    label_h = math.max(0, math.floor(tonumber(label_h) or 0))
    local room = math.max(48, body_h - label_h)
    local by_ratio = math.floor(slot_w * 3 / 2)
    if by_ratio < 1 then by_ratio = 1 end
    local fitted = room < by_ratio and room or by_ratio
    if mode == "fill" then return fitted end
    if fitted > 120 then return 120 end
    return fitted
end

function Widgets.label(spec)
    if type(spec) ~= "table" then return "" end
    if spec.kind == "continue" then return "Continue Reading" end
    if spec.kind == "favorites" then return "Favorites" end
    if spec.kind == "added" then return "Recently added" end
    if spec.kind == "next_in_series" then return "Next in series" end
    if spec.kind == "finish_tonight" then return "Finish tonight" end
    if spec.kind == "dusty" then return "Dusty shelf" end
    if spec.kind == "series" then return spec.name or "Series" end
    if spec.kind == "collection" then return spec.name or "Collection" end
    if spec.kind == "folder" then
        local path = spec.path or ""
        return path:match("([^/]+)$") or path
    end
    return spec.kind or ""
end

local function byName(groups, name)
    if type(name) ~= "string" or name == "" then return {} end
    for _, g in ipairs(groups or {}) do
        if g.name == name then return g.books or {} end
    end
    return {}
end

--- Books for one widget. `ctx.favorites` is the Favorites collection.
-- `ctx.series` and `ctx.collections` are { name, books } lists.
-- A folder is the directory of indexed books, matched by path prefix.
function Widgets.books(spec, ctx)
    ctx = ctx or {}
    if type(spec) ~= "table" then return {} end
    if spec.kind == "continue" then return ctx.continue or {} end
    if spec.kind == "favorites" then return ctx.favorites or {} end
    -- Newest file first. modification is the file mtime, the same clock
    -- the Date added sort uses.
    if spec.kind == "added" then return Core.sortBooks(ctx.all or {}, "added") end
    if spec.kind == "next_in_series" then return Widgets.nextInSeries(ctx.all or {}) end
    if spec.kind == "finish_tonight" then return Widgets.finishTonight(ctx.all or {}) end
    if spec.kind == "dusty" then return Widgets.dustyShelf(ctx.all or {}, ctx.now) end
    if spec.kind == "series" then return byName(ctx.series, spec.name) end
    if spec.kind == "collection" then return byName(ctx.collections, spec.name) end
    if spec.kind == "folder" then
        local prefix = spec.path
        if type(prefix) ~= "string" or prefix == "" then return {} end
        if prefix:sub(-1) ~= "/" then prefix = prefix .. "/" end
        local out = {}
        for _, book in ipairs(ctx.all or {}) do
            local path = type(book) == "table" and book.path or nil
            if type(path) == "string" and (path:sub(1, #prefix) == prefix or path == spec.path) then
                out[#out + 1] = book
            end
        end
        return out
    end
    return {}
end

----------------------------------------------------------------------------
-- Smart discovery (v0.10.0): shelves picked from the books themselves.
----------------------------------------------------------------------------

local function isUnread(book)
    if type(book) ~= "table" then return false end
    if book.status == "complete" or book.status == "reading" then return false end
    local pct = tonumber(book.percent)
    return not (pct and pct > 0)
end

local function startedOrFinished(book)
    if type(book) ~= "table" then return false end
    if book.status == "complete" or book.status == "reading" then return true end
    local pct = tonumber(book.percent)
    return pct ~= nil and pct > 0
end

--- The first unread volume of every series where an earlier volume is
-- started or finished: "you liked book 1, book 2 is waiting". One book
-- per series, in reading order inside the series; the shelf itself is
-- ordered by series name, then volume. A series nobody has started, and
-- a series that is finished to the end, contribute nothing.
function Widgets.nextInSeries(books)
    local by_series = {}
    for _, book in ipairs(books or {}) do
        if type(book) == "table" and type(book.series) == "string" and book.series ~= "" then
            local list = by_series[book.series]
            if not list then list = {}; by_series[book.series] = list end
            list[#list + 1] = book
        end
    end
    local out = {}
    for _, list in pairs(by_series) do
        local ordered = Core.seriesOrder(list)
        local seen_started = false
        for _, book in ipairs(ordered) do
            if seen_started and isUnread(book) then
                out[#out + 1] = book
                break
            end
            if startedOrFinished(book) then seen_started = true end
        end
    end
    table.sort(out, function(a, b)
        if a.series ~= b.series then return a.series < b.series end
        local ai, bi = tonumber(a.series_index) or 0, tonumber(b.series_index) or 0
        if ai ~= bi then return ai < bi end
        return (a.path or "") < (b.path or "")
    end)
    return out
end

--- In-progress books that can be finished tonight: reading now, with a
-- known time left of at most two hours. Soonest finish first.
function Widgets.finishTonight(books)
    local out = {}
    for _, book in ipairs(books or {}) do
        if type(book) == "table" and book.status == "reading" then
            local left = tonumber(book.time_left)
            if left and left > 0 and left <= 7200 then out[#out + 1] = book end
        end
    end
    table.sort(out, function(a, b)
        local al, bl = tonumber(a.time_left) or 0, tonumber(b.time_left) or 0
        if al ~= bl then return al < bl end
        return (a.path or "") < (b.path or "")
    end)
    return out
end

Widgets.DUSTY_DAYS = 30

--- In-progress books untouched for more than DUSTY_DAYS days: started,
-- then left on the shelf. Oldest-opened first, so the most forgotten
-- book leads. `now` is seconds since the epoch (passed in for tests).
function Widgets.dustyShelf(books, now)
    now = tonumber(now) or os.time()
    local cutoff = now - Widgets.DUSTY_DAYS * 86400
    local out = {}
    for _, book in ipairs(books or {}) do
        if type(book) == "table" and book.status == "reading" then
            local opened = tonumber(book.last_opened)
            if opened and opened > 0 and opened < cutoff then out[#out + 1] = book end
        end
    end
    table.sort(out, function(a, b)
        local ao, bo = tonumber(a.last_opened) or 0, tonumber(b.last_opened) or 0
        if ao ~= bo then return ao < bo end
        return (a.path or "") < (b.path or "")
    end)
    return out
end

--- Replace slot `index` (1 or 2). "none" removes it and closes the gap.
-- Returns the new list. Does not mutate `slots`.
function Widgets.setSlot(slots, index, spec)
    local list = Widgets.normalize(slots)
    index = math.floor(tonumber(index) or 1)
    if index < 1 then index = 1 end
    if index > Widgets.MAX then index = Widgets.MAX end
    local item = copySpec(spec)
    if not item then
        table.remove(list, index)
        return list
    end
    if index > #list + 1 then index = #list + 1 end
    list[index] = item
    return Widgets.normalize(list)
end

--- Parent directories of indexed books, for the folder picker.
function Widgets.folderChoices(books)
    local seen, out = {}, {}
    for _, book in ipairs(books or {}) do
        local path = type(book) == "table" and book.path or nil
        local dir = type(path) == "string" and path:match("^(.*)/[^/]+$") or nil
        if dir and dir ~= "" and not seen[dir] then
            seen[dir] = true
            out[#out + 1] = dir
        end
    end
    table.sort(out)
    return out
end

--- Accordion (#2). With two widgets, tapping a title expands that one
-- and the other becomes the tab. Tapping the expanded title again, or
-- the tab, returns to the side-by-side pair. One widget does not expand.
-- `tapped` nil means the tab (collapse).
function Widgets.accordion(n_slots, expanded, tapped)
    n_slots = math.floor(tonumber(n_slots) or 0)
    if n_slots < 2 then return nil end
    if tapped == nil then return nil end
    tapped = math.floor(tonumber(tapped) or 0)
    if tapped < 1 or tapped > n_slots then return nil end
    if expanded == tapped then return nil end
    return tapped
end

--- Stable key for one widget's saved page. Two folders do not share a page;
-- two slots showing the same series do.
function Widgets.pageKey(spec)
    if type(spec) ~= "table" or type(spec.kind) ~= "string" or spec.kind == "" or spec.kind == "none" then
        return nil
    end
    if spec.kind == "series" or spec.kind == "collection" then
        return spec.kind .. "\0" .. (type(spec.name) == "string" and spec.name or "")
    end
    if spec.kind == "folder" then
        return "folder\0" .. (type(spec.path) == "string" and spec.path or "")
    end
    return spec.kind
end

--- Page last shown for this widget, or nil when nothing was saved.
function Widgets.storedPage(pages, spec)
    if type(pages) ~= "table" then return nil end
    local key = Widgets.pageKey(spec)
    local n = key and tonumber(pages[key])
    if not n then return nil end
    n = math.floor(n)
    if n < 1 then return nil end
    return n
end

--- A new page map with this widget's page set. Does not mutate `pages`.
function Widgets.rememberPage(pages, spec, page)
    local out = {}
    if type(pages) == "table" then
        for k, v in pairs(pages) do out[k] = v end
    end
    local key = Widgets.pageKey(spec)
    if not key then return out end
    page = math.floor(tonumber(page) or 1)
    if page < 1 then page = 1 end
    out[key] = page
    return out
end

function Widgets.names(groups)
    local out = {}
    for _, g in ipairs(groups or {}) do
        if type(g.name) == "string" and g.name ~= "" then out[#out + 1] = g.name end
    end
    return out
end

return Widgets

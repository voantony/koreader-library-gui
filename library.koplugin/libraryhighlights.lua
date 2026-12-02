--[[--
Color Highlights & Notes Hub.

Every highlight and note a reader makes lives in the book's KOReader
sidecar (`annotations`), one table per book, invisible until the book is
opened again. This module gathers them into one place: quote cards grouped
across the whole library, filterable by highlight color, searchable with
the Library's own typo-tolerant search, exportable as Markdown, and
tappable to jump straight back to the passage.

The parts above the "KOReader glue" line are plain Lua and covered by
spec/libraryhighlights_spec.lua. The sidecar cache is keyed by each
sidecar's mtime (`sc_mtime`), so an unchanged sidecar is never re-read.
--]]

local Core = require("librarycore")

local M = {}

----------------------------------------------------------------------------
-- Highlight colors
----------------------------------------------------------------------------

-- KOReader highlight colors -> a Kaleido 3 accent (muted, high enough
-- contrast to read on color e-ink) plus a plain label. On a monochrome
-- screen the label is the distinction: the hub prints it on every card,
-- so a "pink" and a "yellow" highlight never look the same in B&W.
-- `red` is KOReader's older name for the pink/red drawer color.
M.COLORS = {
    yellow = { hex = "#B98A1D", label = "Yellow" },
    pink   = { hex = "#B84A5E", label = "Pink" },
    red    = { hex = "#B84A5E", label = "Pink", alias_of = "pink" },
    blue   = { hex = "#3E6FA3", label = "Blue" },
    green  = { hex = "#4E7D4A", label = "Green" },
    orange = { hex = "#C06B2A", label = "Orange" },
    purple = { hex = "#7A5FA0", label = "Purple" },
    gray   = { hex = "#6E6E6E", label = "Gray" },
    grey   = { hex = "#6E6E6E", label = "Gray", alias_of = "gray" },
}

M.DEFAULT_COLOR = "gray"

--- Canonical color name for a KOReader color string ("red" -> "pink",
-- "grey" -> "gray", unknown -> "gray"), lower-cased.
function M.normalizeColor(color)
    if type(color) ~= "string" then return M.DEFAULT_COLOR end
    local name = color:lower():gsub("%s+", "")
    local info = M.COLORS[name]
    if not info then return M.DEFAULT_COLOR end
    return info.alias_of or name
end

--- { hex =, label =, name = canonical } for any KOReader color string.
function M.colorInfo(color)
    local name = M.normalizeColor(color)
    local info = M.COLORS[name] or M.COLORS[M.DEFAULT_COLOR]
    return { hex = info.hex, label = info.label, name = name }
end

--- The filter chip bar, in order. `notes` is a pseudo-color: cards that
-- carry a note, whatever their highlight color.
M.CHIPS = {
    { id = "all", label = "All" },
    { id = "yellow", label = "Yellow" },
    { id = "blue", label = "Blue" },
    { id = "pink", label = "Pink" },
    { id = "orange", label = "Orange" },
    { id = "green", label = "Green" },
    { id = "notes", label = "Notes" },
}

----------------------------------------------------------------------------
-- Extraction: sidecar annotations -> normalized records
----------------------------------------------------------------------------

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function authorsText(authors)
    if type(authors) == "table" then
        local parts = {}
        for _, a in ipairs(authors) do
            if type(a) == "string" and a ~= "" then parts[#parts + 1] = a end
        end
        return table.concat(parts, ", ")
    end
    return type(authors) == "string" and authors or ""
end

--- One normalized record from one raw sidecar annotation, or nil when the
-- entry has no highlighted text (a bare bookmark or an empty note shell).
-- KOReader annotation fields: text, note, color, drawer, chapter, page
-- (page number, or an xpointer string on reflowable documents), pageno,
-- pos0 / pos1 (xpointers), datetime ("YYYY-MM-DD HH:MM:SS").
function M.normalizeAnnotation(book, ann)
    if type(ann) ~= "table" then return nil end
    local text = trim(ann.text)
    if text == "" then return nil end
    local pageno = tonumber(ann.pageno)
    if not pageno and type(ann.page) == "number" then pageno = ann.page end
    local page = ann.page
    if page == nil then page = pageno end
    return {
        book_path = book and book.path or "",
        book_title = (book and (book.title or book.name)) or "",
        book_authors = authorsText(book and book.authors),
        text = text,
        note = trim(ann.note),
        color = M.normalizeColor(ann.color),
        drawer = type(ann.drawer) == "string" and ann.drawer or "",
        chapter = type(ann.chapter) == "string" and ann.chapter or "",
        page = page,
        pageno = pageno,
        pos0 = ann.pos0,
        datetime = type(ann.datetime) == "string" and ann.datetime or "",
    }
end

--- All records from one book's annotations table (order kept).
-- `book` = { path =, title =, authors = string or list }.
function M.fromAnnotations(book, annotations)
    local out = {}
    if type(annotations) ~= "table" then return out end
    for _, ann in ipairs(annotations) do
        local rec = M.normalizeAnnotation(book, ann)
        if rec then out[#out + 1] = rec end
    end
    return out
end

--- All records from a book's whole sidecar settings table (its `data`,
-- as Index:readSidecar returns), or from a bare annotations list.
function M.fromSidecar(book, data)
    if type(data) ~= "table" then return {} end
    if data.annotations then return M.fromAnnotations(book, data.annotations) end
    if data[1] and type(data[1]) == "table" then return M.fromAnnotations(book, data) end
    return {}
end

--- Newest first (sidecar datetimes are ISO-like, so they sort as text);
-- undated records keep their relative order after the dated ones, and
-- equal keys fall back to page order. Returns a new list.
function M.sortItems(items)
    local decorated = {}
    for i, it in ipairs(items or {}) do decorated[i] = { it = it, i = i } end
    table.sort(decorated, function(a, b)
        local da, db = a.it.datetime or "", b.it.datetime or ""
        if da ~= db then return da > db end
        local pa, pb = a.it.pageno or 0, b.it.pageno or 0
        if pa ~= pb then return pa < pb end
        return a.i < b.i
    end)
    local out = {}
    for i, d in ipairs(decorated) do out[i] = d.it end
    return out
end

----------------------------------------------------------------------------
-- Search and filtering
----------------------------------------------------------------------------

local norm_cache = setmetatable({}, { __mode = "k" })

local function searchText(item)
    local cached = norm_cache[item]
    if cached then return cached end
    local parts = { item.text, item.note, item.book_title, item.book_authors, item.chapter }
    local norm = Core.normalizeText(table.concat(parts, "\n"))
    local tokens = {}
    for w in norm:gmatch("%S+") do tokens[#tokens + 1] = w end
    cached = { norm = norm, tokens = tokens }
    norm_cache[item] = cached
    return cached
end

--- True when every query word appears in the record (quote, note, title,
-- authors, chapter) after Core.normalizeText folding, or is within the
-- search's typo budget of a word that does (Core.typoBudget /
-- Core.prefixDistance, the same forgiveness as the Library search).
function M.matchesQuery(item, query, lower)
    if type(query) ~= "string" or query == "" then return true end
    local st = searchText(item)
    local words = {}
    for w in Core.normalizeText(query, lower):gmatch("%S+") do words[#words + 1] = w end
    if #words == 0 then return true end
    for _, w in ipairs(words) do
        if not st.norm:find(w, 1, true) then
            local budget = Core.typoBudget(#w)
            if budget == 0 then return false end
            local ok = false
            for _, t in ipairs(st.tokens) do
                if Core.prefixDistance(w, t, budget) then ok = true break end
            end
            if not ok then return false end
        end
    end
    return true
end

--- Filter records. `opts` = { color = canonical name | "notes" | "all",
-- has_note = boolean, book_path =, query = string, lower = fn }.
-- Input order is kept; a new list is returned.
function M.filter(items, opts)
    opts = type(opts) == "table" and opts or {}
    local color = opts.color
    if color and color ~= "all" and color ~= "notes" then color = M.normalizeColor(color) end
    local out = {}
    for _, it in ipairs(items or {}) do
        local keep = true
        if color == "notes" then
            if not (it.note and it.note ~= "") then keep = false end
        elseif color and color ~= "all" then
            if it.color ~= color then keep = false end
        end
        if keep and opts.has_note ~= nil then
            local has = it.note ~= nil and it.note ~= ""
            if has ~= opts.has_note then keep = false end
        end
        if keep and opts.book_path and it.book_path ~= opts.book_path then keep = false end
        if keep and opts.query and not M.matchesQuery(it, opts.query, opts.lower) then keep = false end
        if keep then out[#out + 1] = it end
    end
    return out
end

----------------------------------------------------------------------------
-- Markdown export
----------------------------------------------------------------------------

local function quoteBlock(text)
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do
        lines[#lines + 1] = "> " .. line
    end
    return table.concat(lines, "\n")
end

--- Clean Markdown for `items`, grouped by book (first-seen order) and,
-- inside a book, by chapter (first-seen order; chapterless records sit
-- directly under the book). Each quote is followed by its note when it
-- has one, and a small attribution line (color label, page, date).
function M.toMarkdown(items, title)
    local out = { "# " .. (type(title) == "string" and title ~= "" and title or "Highlights") }
    local book_order, by_book = {}, {}
    for _, it in ipairs(items or {}) do
        local key = it.book_path or ""
        if not by_book[key] then
            by_book[key] = { title = it.book_title, authors = it.book_authors, items = {} }
            book_order[#book_order + 1] = key
        end
        local list = by_book[key].items
        list[#list + 1] = it
    end
    for _, key in ipairs(book_order) do
        local book = by_book[key]
        out[#out + 1] = ""
        out[#out + 1] = "## " .. (book.title ~= "" and book.title or key)
        if book.authors and book.authors ~= "" then
            out[#out + 1] = ""
            out[#out + 1] = "*" .. book.authors .. "*"
        end
        local chapter_order, by_chapter = {}, {}
        for _, it in ipairs(book.items) do
            local ch = it.chapter or ""
            if not by_chapter[ch] then by_chapter[ch] = {} chapter_order[#chapter_order + 1] = ch end
            local list = by_chapter[ch]
            list[#list + 1] = it
        end
        for _, ch in ipairs(chapter_order) do
            if ch ~= "" then
                out[#out + 1] = ""
                out[#out + 1] = "### " .. ch
            end
            for _, it in ipairs(by_chapter[ch]) do
                out[#out + 1] = ""
                out[#out + 1] = quoteBlock(it.text)
                if it.note and it.note ~= "" then
                    out[#out + 1] = ""
                    out[#out + 1] = "**Note:** " .. it.note
                end
                local meta = { M.colorInfo(it.color).label }
                if it.pageno then meta[#meta + 1] = "p. " .. it.pageno end
                if it.datetime and it.datetime ~= "" then meta[#meta + 1] = it.datetime:sub(1, 10) end
                out[#out + 1] = ""
                out[#out + 1] = "— " .. table.concat(meta, " · ")
            end
        end
    end
    out[#out + 1] = ""
    return table.concat(out, "\n")
end

----------------------------------------------------------------------------
-- Incremental sidecar cache
----------------------------------------------------------------------------

--- A cache is a plain table: { entries = { [path] = { sc_mtime =, records = } } }.
function M.newCache()
    return { entries = {} }
end

--- Refresh `cache` from `books` = { { path =, sc_mtime =, title =, authors = } }
-- and `read(book)` -> sidecar data or annotations (see M.fromSidecar).
-- A book whose sc_mtime matches its cache entry is NOT re-read. Books
-- that vanished from the list are dropped. Returns all records (newest
-- first) and stats { read =, reused =, dropped = }.
function M.collect(cache, books, read)
    cache.entries = cache.entries or {}
    local stats = { read = 0, reused = 0, dropped = 0 }
    local seen, all = {}, {}
    for _, book in ipairs(books or {}) do
        if book and book.path then
            seen[book.path] = true
            local entry = cache.entries[book.path]
            if entry and entry.sc_mtime == book.sc_mtime then
                stats.reused = stats.reused + 1
            else
                local ok, data = pcall(read, book)
                local records = ok and M.fromSidecar(book, data) or {}
                entry = { sc_mtime = book.sc_mtime, records = records }
                cache.entries[book.path] = entry
                stats.read = stats.read + 1
            end
            for _, rec in ipairs(entry.records) do all[#all + 1] = rec end
        end
    end
    for path in pairs(cache.entries) do
        if not seen[path] then cache.entries[path] = nil stats.dropped = stats.dropped + 1 end
    end
    return M.sortItems(all), stats
end

----------------------------------------------------------------------------
-- KOReader glue (not loaded by the specs)
----------------------------------------------------------------------------

--- Optional Phase 1 theme tokens, monochrome Blitbuffer fallback.
local function themeColor(hex)
    local ok, Theme = pcall(require, "librarytheme")
    if ok and type(Theme) == "table" and type(Theme.color) == "function" then
        local okc, c = pcall(Theme.color, hex)
        if okc and not rawequal(c, nil) then return c end
    end
    local Blitbuffer = require("ffi/blitbuffer")
    local okc, c = pcall(Blitbuffer.colorFromString, hex)
    if okc and not rawequal(c, nil) then return c end
    return Blitbuffer.COLOR_BLACK
end

local function paintColorRect(bb, x, y, w, h, color, r)
    local Blitbuffer = require("ffi/blitbuffer")
    local is_gray = Blitbuffer.isColor8 and Blitbuffer.isColor8(color)
    if r and r > 0 then
        if bb.paintRoundedRectRGB32 and not is_gray then
            bb:paintRoundedRectRGB32(x, y, w, h, color, r)
        elseif bb.paintRoundedRect then
            bb:paintRoundedRect(x, y, w, h, color, r)
        else
            bb:paintRect(x, y, w, h, color)
        end
    else
        if bb.paintRectRGB32 and not is_gray then
            bb:paintRectRGB32(x, y, w, h, color)
        else
            bb:paintRect(x, y, w, h, color)
        end
    end
end

--- The bar color for a record: its Kaleido accent on a color screen,
-- solid black on monochrome (the printed label carries the distinction).
function M.cardColor(item)
    local Device = require("device")
    local Blitbuffer = require("ffi/blitbuffer")
    if Device.screen and Device.screen.isColorScreen and Device.screen:isColorScreen() then
        return themeColor(M.colorInfo(item and item.color).hex)
    end
    return Blitbuffer.COLOR_BLACK
end

--- Gather every record in the plugin's library, using the index's own
-- sidecar lookup (mtime-cached on the plugin between opens).
function M.collectFromPlugin(plugin)
    local index = plugin:ensureIndex()
    local entries = {}
    for _, book in ipairs(index.books or {}) do
        local sidecar = index:sidecarFile(book.path, book.alt_paths)
        local mtime = false
        if sidecar and index.opts and index.opts.fs then
            mtime = index.opts.fs.attributes(sidecar, "modification") or false
        end
        entries[#entries + 1] = {
            path = book.path, title = book.title, authors = book.authors,
            sc_mtime = sidecar and mtime or false, _sidecar = sidecar,
        }
    end
    plugin._highlights_cache = plugin._highlights_cache or M.newCache()
    local items = M.collect(plugin._highlights_cache, entries, function(entry)
        return index:readSidecar(entry._sidecar)
    end)
    return items
end

--- Write `items` as Markdown into KOReader's clipboard folder (inside the
-- data dir; "clipboard" is on librarycore's skip list, so exports never
-- show up as books in the grid). Returns the path, or nil + error.
function M.exportMarkdown(items, title)
    local DataStorage = require("datastorage")
    local lfs = require("libs/libkoreader-lfs")
    local dir = DataStorage:getDataDir() .. "/clipboard"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    local path = dir .. "/library-highlights.md"
    local f, err = io.open(path, "wb")
    if not f then return nil, err end
    f:write(M.toMarkdown(items, title))
    f:close()
    return path
end

--- Open the record's book and jump to the passage: GotoXPointer with
-- pos0 on reflowable documents, GotoPage with pageno otherwise. When the
-- book first has to be opened, the jump is retried until the reader is up.
function M.jumpTo(plugin, item, view)
    if not (plugin and item and item.book_path) then return end
    local Event = require("ui/event")
    local UIManager = require("ui/uimanager")
    local function dispatch(ui)
        if not (ui and ui.document) then return false end
        local sent = false
        if type(item.pos0) == "string" and item.pos0 ~= "" then
            local ok = pcall(function() ui:handleEvent(Event:new("GotoXPointer", item.pos0)) end)
            sent = ok
        end
        if not sent and item.pageno then
            pcall(function() ui:handleEvent(Event:new("GotoPage", item.pageno)) end)
            sent = true
        end
        return sent
    end
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local ui = ReaderUI and ReaderUI.instance
    if ui and ui.document and ui.document.file == item.book_path and dispatch(ui) then return end
    plugin:openBook(item.book_path, view)
    local tries = 0
    local function retry()
        tries = tries + 1
        local R = package.loaded["apps/reader/readerui"]
        local instance = R and R.instance
        if instance and instance.document and instance.document.file == item.book_path then
            if dispatch(instance) then return end
        end
        if tries < 20 then UIManager:scheduleIn(0.5, retry) end
    end
    UIManager:scheduleIn(0.5, retry)
end

--- The hub itself: chip bar, search row, paginated quote cards.
function M.show(plugin)
    local Blitbuffer = require("ffi/blitbuffer")
    local Button = require("ui/widget/button")
    local Device = require("device")
    local Font = require("ui/font")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local InputDialog = require("ui/widget/inputdialog")
    local Size = require("ui/size")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local TextWidget = require("ui/widget/textwidget")
    local TopContainer = require("ui/widget/container/topcontainer")
    local UIManager = require("ui/uimanager")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local Screen = Device.screen
    local _ = require("gettext")

    local items = M.collectFromPlugin(plugin)
    local state = { color = "all", query = "", page = 1 }
    local PER_PAGE = 4
    local lib_view = plugin.shared and plugin.shared.view

    local function accentColor()
        local ok, Theme = pcall(require, "librarytheme")
        if ok and type(Theme) == "table" and type(Theme.current) == "function" and type(Theme.colorOr) == "function" then
            local okc, t = pcall(Theme.current)
            if okc and type(t) == "table" then
                return Theme.colorOr(t, t.accent, Blitbuffer.COLOR_GRAY_2)
            end
        end
        if Device.screen and Device.screen.isColorScreen and Device.screen:isColorScreen() then
            return themeColor("#1F5F6B")
        end
        return Blitbuffer.COLOR_GRAY_2
    end

    local Widget = require("ui/widget/widget")
    local BAR_W = math.max(8, Screen:scaleBySize(6))
    local Bar = Widget:extend{}
    function Bar:getSize()
        return Geom:new{ w = BAR_W, h = self.height or 10 }
    end
    function Bar:paintTo(bb, x, y)
        paintColorRect(bb, x, y, BAR_W, self.height or 10, self.color or Blitbuffer.COLOR_BLACK, math.floor(BAR_W / 2))
    end

    local Card = InputContainer:extend{}
    function Card:init()
        local sz = self[1] and self[1]:getSize() or Geom:new{ w = 0, h = 0 }
        self.dimen = Geom:new{ x = 0, y = 0, w = sz.w, h = sz.h }
        self.ges_events = {
            TapCard = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        }
    end
    function Card:paintTo(bb, x, y)
        self.dimen.x, self.dimen.y = x, y
        InputContainer.paintTo(self, bb, x, y)
    end
    function Card:onTapCard()
        if self.callback then self.callback() end
        return true
    end

    local ChipBtn = InputContainer:extend{}
    function ChipBtn:init()
        local fg = self.active and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
        local bg = self.active and (self.fill or Blitbuffer.COLOR_GRAY_2) or Blitbuffer.COLOR_WHITE
        local border = self.active and bg or Blitbuffer.COLOR_GRAY_7
        local label = TextWidget:new{
            text = self.text or "",
            face = Font:getFace("cfont", 17),
            bold = self.active,
            fgcolor = fg,
            bgcolor = bg,
        }
        local pad_x = Size.padding.default + 4
        local pad_y = Size.padding.small + 2
        local radius = math.floor((label:getSize().h + 2 * pad_y) / 2)
        self[1] = FrameContainer:new{
            padding = 0,
            padding_left = pad_x,
            padding_right = pad_x,
            padding_top = pad_y,
            padding_bottom = pad_y,
            margin = 0,
            bordersize = Size.border.thin,
            color = border,
            background = bg,
            radius = radius,
            label,
        }
        local sz = self[1]:getSize()
        self.dimen = Geom:new{ x = 0, y = 0, w = sz.w, h = sz.h }
        self.ges_events = {
            TapChip = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        }
    end
    function ChipBtn:paintTo(bb, x, y)
        self.dimen.x, self.dimen.y = x, y
        InputContainer.paintTo(self, bb, x, y)
    end
    function ChipBtn:onTapChip()
        if self.callback then self.callback() end
        return true
    end

    local View = InputContainer:extend{ name = "library_highlights", covers_fullscreen = true }
    local view

    local function closeView()
        if plugin and plugin.closeOverLibrary then
            plugin:closeOverLibrary(view, lib_view)
        else
            UIManager:close(view)
        end
    end

    local function filtered()
        return M.filter(items, { color = state.color, query = state.query })
    end

    local function textRow(text, size, bold, width, fg)
        return TextBoxWidget:new{
            text = text, face = Font:getFace(bold and "cfont" or "smallinfofont", size),
            fgcolor = fg or Blitbuffer.COLOR_BLACK,
            width = width, alignment = "left",
        }
    end

    local function build()
        local width = Screen:getWidth()
        local height = Screen:getHeight()
        local margin = Size.padding.large * 2
        local inner = width - 2 * margin
        local list = filtered()
        local pages = math.max(1, math.ceil(#list / PER_PAGE))
        if state.page > pages then state.page = pages end
        local group = VerticalGroup:new{ align = "left" }
        local accent = accentColor()
        local is_color = Device.screen and Device.screen.isColorScreen and Device.screen:isColorScreen()

        local title = HorizontalGroup:new{
            align = "center",
            TextWidget:new{ text = _("Highlights"), face = Font:getFace("cfont", 28), bold = true },
            HorizontalSpan:new{ width = Size.padding.default },
            TextWidget:new{
                text = tostring(#list), face = Font:getFace("smallinfofont", 20),
                fgcolor = Blitbuffer.COLOR_GRAY_5,
            },
        }
        group[#group + 1] = title
        group[#group + 1] = VerticalSpan:new{ width = Size.padding.default }

        -- Filter chips (filled pill when active, subtle outline when inactive).
        local chips = HorizontalGroup:new{ align = "center" }
        for _, chip in ipairs(M.CHIPS) do
            local active = state.color == chip.id
            local chip_fill = accent
            if is_color and chip.id ~= "all" and chip.id ~= "notes" then
                chip_fill = themeColor(M.colorInfo(chip.id).hex)
            end
            chips[#chips + 1] = ChipBtn:new{
                text = chip.label,
                active = active,
                fill = chip_fill,
                callback = function() state.color = chip.id state.page = 1 view:rebuild() end,
            }
            chips[#chips + 1] = HorizontalSpan:new{ width = Size.padding.small }
        end
        group[#group + 1] = chips
        group[#group + 1] = VerticalSpan:new{ width = Size.padding.default }

        -- Search row (matches exact card width).
        group[#group + 1] = Button:new{
            text = state.query ~= "" and (_("Search: ") .. state.query) or _("Search highlights…"),
            width = inner,
            margin = 0,
            radius = Size.radius.window or 10,
            padding = Size.padding.default,
            bordersize = Size.border.thin,
            text_justified = false,
            callback = function()
                local dialog
                dialog = InputDialog:new{
                    title = _("Search highlights"),
                    input = state.query,
                    buttons = { {
                        {
                            text = _("Cancel"),
                            callback = function() UIManager:close(dialog) end,
                        },
                        {
                            text = _("Search"), is_enter_default = true,
                            callback = function()
                                state.query = dialog:getInputText() or ""
                                state.page = 1
                                UIManager:close(dialog)
                                view:rebuild()
                            end,
                        },
                    } },
                }
                UIManager:show(dialog)
                dialog:onShowKeyboard()
            end,
        }
        group[#group + 1] = VerticalSpan:new{ width = Size.padding.default }

        if #list == 0 then
            group[#group + 1] = textRow(_("No highlights yet. Highlight a passage in a book and it will appear here."), 20, false, inner, Blitbuffer.COLOR_GRAY_4)
        end
        local first = (state.page - 1) * PER_PAGE + 1
        local last = math.min(#list, first + PER_PAGE - 1)
        for i = first, last do
            local item = list[i]
            local info = M.colorInfo(item.color)
            local card_inner = inner - 3 * Size.padding.default - BAR_W - 4
            local body = VerticalGroup:new{ align = "left" }
            body[#body + 1] = textRow(item.text, 20, false, card_inner)
            if item.note and item.note ~= "" then
                body[#body + 1] = VerticalSpan:new{ width = Size.padding.small }
                body[#body + 1] = textRow(_("Note: ") .. item.note, 18, false, card_inner, Blitbuffer.COLOR_GRAY_3)
            end
            body[#body + 1] = VerticalSpan:new{ width = Size.padding.small }
            local meta = info.label
            if item.book_title ~= "" then meta = meta .. " · " .. item.book_title end
            if item.chapter ~= "" then meta = meta .. " · " .. item.chapter end
            if item.pageno then meta = meta .. " · p. " .. item.pageno end
            if item.datetime ~= "" then meta = meta .. " · " .. item.datetime:sub(1, 10) end
            body[#body + 1] = textRow(meta, 16, false, card_inner, Blitbuffer.COLOR_GRAY_5)
            local bar = Bar:new{ height = body:getSize().h, color = M.cardColor(item) }
            local row = HorizontalGroup:new{
                align = "center",
                bar,
                HorizontalSpan:new{ width = Size.padding.default },
                body,
            }
            local card = Card:new{
                callback = function()
                    closeView()
                    UIManager:nextTick(function() M.jumpTo(plugin, item, lib_view) end)
                end,
                FrameContainer:new{
                    width = inner,
                    bordersize = Size.border.thin,
                    color = Blitbuffer.COLOR_GRAY_7,
                    radius = Size.radius.window or 10,
                    padding = Size.padding.default,
                    margin = 0,
                    background = Blitbuffer.COLOR_WHITE,
                    row,
                },
            }
            group[#group + 1] = card
            group[#group + 1] = VerticalSpan:new{ width = Size.padding.default }
        end

        -- Footer: paging, export, close.
        local btn_r = Size.radius.window or 10
        local footer = HorizontalGroup:new{ align = "center" }
        footer[#footer + 1] = Button:new{
            text = _("‹ Prev"), enabled = state.page > 1, radius = btn_r, padding = Size.padding.default,
            callback = function() state.page = state.page - 1 view:rebuild() end,
        }
        footer[#footer + 1] = HorizontalSpan:new{ width = Size.padding.default }
        footer[#footer + 1] = TextWidget:new{
            text = string.format("%d / %d", state.page, pages),
            face = Font:getFace("smallinfofont", 19),
        }
        footer[#footer + 1] = HorizontalSpan:new{ width = Size.padding.default }
        footer[#footer + 1] = Button:new{
            text = _("Next ›"), enabled = state.page < pages, radius = btn_r, padding = Size.padding.default,
            callback = function() state.page = state.page + 1 view:rebuild() end,
        }
        footer[#footer + 1] = HorizontalSpan:new{ width = Size.padding.large }
        footer[#footer + 1] = Button:new{
            text = _("Export"), radius = btn_r, padding = Size.padding.default,
            callback = function()
                local InfoMessage = require("ui/widget/infomessage")
                local path, err = M.exportMarkdown(filtered(), _("Highlights"))
                UIManager:show(InfoMessage:new{
                    text = path and (_("Exported to ") .. path) or tostring(err),
                    timeout = 3,
                })
            end,
        }
        footer[#footer + 1] = HorizontalSpan:new{ width = Size.padding.default }
        footer[#footer + 1] = Button:new{
            text = _("Close"), radius = btn_r, padding = Size.padding.default,
            callback = closeView,
        }
        group[#group + 1] = footer

        return FrameContainer:new{
            width = width,
            height = height,
            bordersize = 0,
            padding = margin,
            margin = 0,
            background = Blitbuffer.COLOR_WHITE,
            TopContainer:new{ dimen = Geom:new{ w = inner, h = height - 2 * margin }, group },
        }
    end

    function View:init()
        self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
        self[1] = build()
    end
    function View:rebuild()
        self:init()
        UIManager:setDirty(self, "ui")
    end
    function View:onClose()
        closeView()
        return true
    end

    view = View:new{}
    plugin:showOverLibrary(view, lib_view)
    return view
end

return M

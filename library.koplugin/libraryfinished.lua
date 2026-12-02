--[[--
"Book Finished" celebration and next-up modal.

Shown when a book is finished (KOReader's EndOfBook event, handled in
main.lua). A rounded card with the cover, the reading stats for the book
just finished (time, pages, pace), an interactive 1-5 star rating row,
and one prominent next step: the exact next unread volume of the series,
or up to three Want to Read / same-author suggestions.

The parts above the "KOReader glue" line are plain Lua and covered by
spec/libraryfinished_spec.lua. The dialog itself is built below it.
--]]

local Finished = {}

----------------------------------------------------------------------------
-- Small helpers
----------------------------------------------------------------------------

local function num(x)
    x = tonumber(x)
    if x and x == x and x ~= math.huge and x ~= -math.huge then return x end
    return nil
end

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- "3", "2.5" or nil, the way Core.seriesNumber formats a series index.
function Finished.seriesNumber(idx)
    idx = num(idx)
    if not idx then return nil end
    if idx == math.floor(idx) then return string.format("%d", idx) end
    return (string.format("%.2f", idx):gsub("0+$", ""):gsub("%.$", ""))
end

--- Authors of a book record as a list. KOReader joins several authors
-- with newlines; Calibre and some EPUBs use ";" or " & " instead.
function Finished.authorList(book)
    local out, seen = {}, {}
    local raw = book and book.authors
    if type(raw) == "table" then
        for _, a in ipairs(raw) do
            a = trim(a)
            if a ~= "" and not seen[a:lower()] then seen[a:lower()] = true; out[#out + 1] = a end
        end
        return out
    end
    if type(raw) ~= "string" then return out end
    local normalized = raw:gsub("\r", ""):gsub(";", "\n"):gsub(" & ", "\n")
    for part in normalized:gmatch("[^\n]+") do
        part = trim(part)
        if part ~= "" and not seen[part:lower()] then seen[part:lower()] = true; out[#out + 1] = part end
    end
    return out
end

local function sharesAuthor(a, b)
    local mine = {}
    for _, name in ipairs(Finished.authorList(a)) do mine[name:lower()] = true end
    for _, name in ipairs(Finished.authorList(b)) do
        if mine[name:lower()] then return true end
    end
    return false
end

local function titleOf(book)
    return (book and (book.title or book.name)) or ""
end

----------------------------------------------------------------------------
-- Labels
----------------------------------------------------------------------------

--- "7h 25m", "45m", "2h" or "0m" for a number of seconds.
function Finished.formatDuration(seconds)
    seconds = num(seconds) or 0
    if seconds < 0 then seconds = 0 end
    local mins = math.floor(seconds / 60 + 0.5)
    local h, m = math.floor(mins / 60), mins % 60
    if h > 0 and m > 0 then return string.format("%dh %dm", h, m) end
    if h > 0 then return string.format("%dh", h) end
    return string.format("%dm", m)
end

--- "312 pages" / "1 page" / "0 pages".
function Finished.formatPages(n)
    n = math.floor(num(n) or 0)
    if n == 1 then return "1 page" end
    return string.format("%d pages", n)
end

--- Pace label from a model: "42 pages/hr" when fast enough to say so,
-- otherwise "3.2 min/page"; nil when there is nothing to measure.
function Finished.formatPace(model)
    if not model then return nil end
    local pph = num(model.pages_per_hour)
    if pph and pph >= 1 then
        return string.format("%d pages/hr", math.floor(pph + 0.5))
    end
    local mpp = num(model.minutes_per_page)
    if mpp and mpp > 0 then
        if mpp == math.floor(mpp) then return string.format("%d min/page", mpp) end
        return string.format("%.1f min/page", mpp)
    end
    return nil
end

----------------------------------------------------------------------------
-- Star rating
----------------------------------------------------------------------------

--- Tap star `tapped` (1..5): sets the rating to it, unless it already is
-- the rating, in which case the rating clears to 0.
function Finished.toggleRating(current, tapped)
    tapped = num(tapped)
    if not tapped then return math.floor(num(current) or 0) end
    tapped = math.floor(tapped)
    if tapped < 1 or tapped > 5 then return math.floor(num(current) or 0) end
    current = math.floor(num(current) or 0)
    if tapped == current then return 0 end
    return tapped
end

--- Clamp any value to a stored rating: an integer 0..5.
function Finished.clampRating(rating)
    rating = math.floor(num(rating) or 0)
    if rating < 0 then return 0 end
    if rating > 5 then return 5 end
    return rating
end

----------------------------------------------------------------------------
-- Next in series
----------------------------------------------------------------------------

local function bySeriesOrder(a, b)
    local ai, bi = num(a.series_index), num(b.series_index)
    if ai and bi and ai ~= bi then return ai < bi end
    if ai and not bi then return true end
    if bi and not ai then return false end
    local at, bt = titleOf(a), titleOf(b)
    if at ~= bt then return at < bt end
    return (a.path or "") < (b.path or "")
end

--- The exact next unread volume of `book`'s series in `all_books`:
-- the lowest series_index above the finished book's that is not already
-- complete. When the finished book has no series_index, the first unread
-- volume of the series (in series order) other than itself. Copies of
-- the finished volume (same series_index) never count. nil when none.
function Finished.nextInSeries(book, all_books)
    if not book or type(book.series) ~= "string" or book.series == "" then return nil end
    if type(all_books) ~= "table" then return nil end
    local cur = num(book.series_index)
    local candidates = {}
    for _, b in ipairs(all_books) do
        if type(b) == "table" and b.series == book.series and b.path ~= book.path
            and b.status ~= "complete" then
            local idx = num(b.series_index)
            if cur == nil then
                candidates[#candidates + 1] = b
            elseif idx == nil or idx > cur then
                -- a volume with no number cannot be proven to be "next"
                -- when the finished book has one; skip it
                if idx ~= nil then candidates[#candidates + 1] = b end
            end
        end
    end
    if #candidates == 0 then return nil end
    table.sort(candidates, bySeriesOrder)
    return candidates[1]
end

----------------------------------------------------------------------------
-- The model
----------------------------------------------------------------------------

--- Build the celebration model.
-- book:        the finished book record (title, authors, series,
--              series_index, status, pages, percent, rating).
-- book_stats:  optional { total_time|seconds|duration|time_read (seconds),
--              pages_read|pages, total_pages }; missing pieces fall back
--              to the book record, then to zero.
-- all_books:   optional list of book records (the whole library).
-- want_to_read: optional list of book records, or of paths into all_books.
-- next_in_series: optional book record; wins over the computed one.
-- Returns a plain table:
--   { book, title, total_time, time_label, pages_read, total_pages,
--     pages_label, pages_per_hour, minutes_per_page, pace_label,
--     rating, next_book, next_label, suggestions = { book, ... } (<= 3) }
function Finished.buildModel(book, book_stats, all_books, want_to_read, next_in_series)
    book = type(book) == "table" and book or {}
    local stats = type(book_stats) == "table" and book_stats or {}
    all_books = type(all_books) == "table" and all_books or {}

    local total_time = num(stats.total_time) or num(stats.seconds)
        or num(stats.duration) or num(stats.time_read) or num(book.total_time) or 0
    if total_time < 0 then total_time = 0 end

    local total_pages = num(stats.total_pages) or num(book.pages)
    local pages_read = num(stats.pages_read) or num(stats.pages)
    if not pages_read then
        local pct = num(book.percent)
        if pct and total_pages then
            pages_read = math.floor(pct * total_pages + 0.5)
        elseif total_pages then
            pages_read = total_pages -- the book is finished: every page read
        else
            pages_read = 0
        end
    end
    pages_read = math.max(0, math.floor(pages_read))
    if total_pages and pages_read > total_pages then pages_read = total_pages end

    local model = {
        book = book,
        title = titleOf(book),
        total_time = total_time,
        time_label = Finished.formatDuration(total_time),
        pages_read = pages_read,
        total_pages = total_pages,
        pages_label = Finished.formatPages(pages_read),
        rating = Finished.clampRating(book.rating),
    }
    if total_time > 0 and pages_read > 0 then
        model.pages_per_hour = pages_read / (total_time / 3600)
        model.minutes_per_page = (total_time / 60) / pages_read
    end
    model.pace_label = Finished.formatPace(model) or "—"

    -- Next up: an explicit next volume wins, then the computed one.
    local nxt = type(next_in_series) == "table" and next_in_series or nil
    if not nxt then nxt = Finished.nextInSeries(book, all_books) end
    if nxt and nxt.path == book.path then nxt = nil end
    model.next_book = nxt
    if nxt then
        local n = Finished.seriesNumber(nxt.series_index)
        model.next_label = n and ("Book " .. n .. " — " .. titleOf(nxt)) or titleOf(nxt)
    end

    -- Suggestions: Want to Read first (in its own order), then other
    -- books by the same author(s). Never the finished book, never the
    -- series next (it has its own CTA), never a finished book.
    local suggestions, seen = {}, {}
    if book.path then seen[book.path] = true end
    if nxt and nxt.path then seen[nxt.path] = true end
    local by_path = {}
    for _, b in ipairs(all_books) do
        if type(b) == "table" and b.path then by_path[b.path] = b end
    end
    local function offer(b)
        if #suggestions >= 3 then return end
        if type(b) ~= "table" or not b.path or seen[b.path] then return end
        if b.status == "complete" then return end
        seen[b.path] = true
        suggestions[#suggestions + 1] = b
    end
    for _, entry in ipairs(type(want_to_read) == "table" and want_to_read or {}) do
        if type(entry) == "table" then offer(entry)
        elseif type(entry) == "string" then offer(by_path[entry]) end
    end
    if #suggestions < 3 then
        local same_author = {}
        for _, b in ipairs(all_books) do
            if type(b) == "table" and b.path and not seen[b.path]
                and b.status ~= "complete" and sharesAuthor(book, b) then
                same_author[#same_author + 1] = b
            end
        end
        table.sort(same_author, function(a, b)
            local at, bt = titleOf(a), titleOf(b)
            if at ~= bt then return at < bt end
            return (a.path or "") < (b.path or "")
        end)
        for _, b in ipairs(same_author) do offer(b) end
    end
    model.suggestions = suggestions

    return model
end

----------------------------------------------------------------------------
-- KOReader glue (not loaded by the specs)
----------------------------------------------------------------------------

--- Theme tokens: the Phase 1 theme module when it is there, monochrome
-- Blitbuffer colours otherwise (B&W screens keep the exact old look).
function Finished.theme()
    local Blitbuffer = require("ffi/blitbuffer")
    local fallback = {
        accent = Blitbuffer.COLOR_BLACK,
        accent_text = Blitbuffer.COLOR_BLACK,
        surface = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY,
        badge = Blitbuffer.COLOR_BLACK,
    }
    local ok, Theme = pcall(require, "librarytheme")
    if ok and type(Theme) == "table" and type(Theme.current) == "function" and type(Theme.colorOr) == "function" then
        local okc, tokens = pcall(Theme.current)
        if okc and type(tokens) == "table" then
            return {
                accent = Theme.colorOr(tokens, tokens.accent, fallback.accent),
                accent_text = Theme.colorOr(tokens, tokens.accent, fallback.accent_text),
                surface = Theme.colorOr(tokens, tokens.soft_surface, fallback.surface),
                badge = Theme.colorOr(tokens, tokens.read_badge or tokens.accent, fallback.badge),
            }
        end
    end
    return fallback
end

--- Build the celebration dialog. opts:
--   model        a Finished.buildModel result
--   covers       { store =, bim = } for Tiles.getCover (optional)
--   cover_cache  a Tiles cover cache (optional)
--   on_rate(rating)          the star row was tapped
--   on_start_next(book)      the Start Next CTA was tapped
--   on_open(book)            a Want to Read mini-card was tapped
--   on_return()              "Return to Library" was tapped
--   on_close()               "Close" was tapped
-- The caller shows and closes it (main.lua uses showOverLibrary /
-- closeOverLibrary); the dialog only reports taps.
function Finished.newDialog(opts)
    opts = opts or {}
    local model = opts.model or Finished.buildModel(opts.book)

    local Blitbuffer = require("ffi/blitbuffer")
    local Button = require("ui/widget/button")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local Device = require("device")
    local Font = require("ui/font")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local ImageWidget = require("ui/widget/imagewidget")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local Size = require("ui/size")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local TextWidget = require("ui/widget/textwidget")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local WidgetContainer = require("ui/widget/container/widgetcontainer")
    local _ = require("gettext")
    local T = require("ffi/util").template

    local Screen = Device.screen
    local theme = Finished.theme()
    local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE

    local function face(name, size)
        local f = Font:getFace(name, size)
        if f then return f end
        return Font:getFace("cfont", size)
    end
    local function vgap(px) return VerticalSpan:new{ width = px } end
    local function hgap(px) return HorizontalSpan:new{ width = px } end

    --------------------------------------------------------------------
    -- One tappable star
    --------------------------------------------------------------------
    local Star = InputContainer:extend{ index = 1, filled = false, on_tap = nil }
    function Star:init()
        self.label = TextWidget:new{
            text = self.filled and "\u{2605}" or "\u{2606}",
            face = face("cfont", 44),
            fgcolor = theme.accent_text,
        }
        self[1] = self.label
        local sz = self.label:getSize()
        self.dimen = Geom:new{ x = 0, y = 0, w = sz.w, h = sz.h }
        self.ges_events = {
            TapStar = {
                GestureRange:new{ ges = "tap", range = function() return self.dimen end },
            },
        }
    end
    function Star:paintTo(bb, x, y)
        self.dimen.x, self.dimen.y = x, y
        InputContainer.paintTo(self, bb, x, y)
    end
    function Star:onTapStar()
        if self.on_tap then self.on_tap(self.index) end
        return true
    end
    function Star:setFilled(filled)
        self.filled = filled and true or false
        self.label:setText(self.filled and "\u{2605}" or "\u{2606}")
    end

    --------------------------------------------------------------------
    -- One stat pill: "Time · 7h 25m"
    --------------------------------------------------------------------
    local function pill(label, value)
        local bg = theme.surface or WHITE
        local text = TextWidget:new{
            text = label .. "  " .. value,
            face = face("cfont", 19),
            fgcolor = BLACK,
            bgcolor = bg,
        }
        local h = text:getSize().h
        return FrameContainer:new{
            padding = 0,
            padding_left = Size.padding.default,
            padding_right = Size.padding.default,
            padding_top = Size.padding.small,
            padding_bottom = Size.padding.small,
            bordersize = Size.border.thin,
            color = Blitbuffer.COLOR_GRAY_7 or BLACK,
            background = bg,
            radius = math.floor((h + 2 * Size.padding.small) / 2),
            text,
        }
    end

    --------------------------------------------------------------------
    -- The dialog
    --------------------------------------------------------------------
    local Dialog = WidgetContainer:extend{
        name = "library_finished_dialog",
        is_doc_only = false,
    }

    function Dialog:init()
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local book = model.book or {}
        self.model = model
        self.rating = model.rating or 0

        local rows = VerticalGroup:new{ align = "center" }

        -- Cover (best effort: the tile cache, else a framed title).
        local cover_w, cover_h = math.floor(sw * 0.22), math.floor(sw * 0.22 * 1.5)
        local cover_widget
        if opts.covers or opts.cover_cache then
            local ok, Tiles = pcall(require, "librarytile")
            if ok and Tiles and Tiles.getCover and opts.cover_cache then
                local bb = Tiles.getCover(opts.cover_cache, opts.covers or {}, book, cover_w, cover_h)
                if bb then
                    -- cover_cache owns `bb`: never dispose it when this dialog closes
                    cover_widget = ImageWidget:new{ image = bb, image_disposable = false, width = cover_w, height = cover_h }
                end
            end
        end
        if not cover_widget then
            local bg = theme.surface or WHITE
            cover_widget = FrameContainer:new{
                bordersize = Size.border.thin,
                color = Blitbuffer.COLOR_GRAY_7 or BLACK,
                background = bg,
                width = cover_w,
                height = cover_h,
                CenterContainer:new{
                    dimen = Geom:new{ w = cover_w, h = cover_h },
                    TextBoxWidget:new{
                        text = model.title,
                        face = face("cfont", 20),
                        width = math.floor(cover_w * 0.78),
                        alignment = "center",
                        bgcolor = bg,
                    },
                },
            }
        end
        rows[#rows + 1] = cover_widget
        rows[#rows + 1] = vgap(Size.padding.large)

        rows[#rows + 1] = TextWidget:new{
            text = _("Finished!"),
            face = face("tfont", 34),
            fgcolor = theme.accent_text,
            bold = true,
        }
        rows[#rows + 1] = vgap(Size.padding.small)
        if model.title ~= "" then
            rows[#rows + 1] = TextBoxWidget:new{
                text = model.title,
                face = face("cfont", 22),
                width = math.floor(sw * 0.78),
                alignment = "center",
            }
            rows[#rows + 1] = vgap(Size.padding.default)
        end

        -- Stat pills: Time · Pages · Pace.
        local pills = HorizontalGroup:new{ align = "center" }
        pills[#pills + 1] = pill(_("Time"), model.time_label)
        pills[#pills + 1] = hgap(Size.padding.default)
        pills[#pills + 1] = pill(_("Pages"), tostring(model.pages_read))
        pills[#pills + 1] = hgap(Size.padding.default)
        pills[#pills + 1] = pill(_("Pace"), model.pace_label)
        rows[#rows + 1] = pills
        rows[#rows + 1] = vgap(Size.padding.large)

        -- Star rating row.
        local stars = HorizontalGroup:new{ align = "center" }
        self._stars = {}
        for i = 1, 5 do
            local star = Star:new{
                index = i,
                filled = i <= self.rating,
                on_tap = function(idx)
                    self.rating = Finished.toggleRating(self.rating, idx)
                    self:refreshStars()
                    if opts.on_rate then opts.on_rate(self.rating) end
                end,
            }
            self._stars[i] = star
            stars[#stars + 1] = star
            if i < 5 then stars[#stars + 1] = hgap(Size.padding.small) end
        end
        rows[#rows + 1] = stars
        rows[#rows + 1] = vgap(Size.padding.large)

        -- Next up: the series CTA, or Want to Read mini-cards.
        local content_w = math.floor(sw * 0.78)
        local btn_radius = Size.radius.window or 10
        if model.next_book then
            rows[#rows + 1] = Button:new{
                text = T(_("Start Next: %1"), model.next_label),
                width = content_w,
                radius = btn_radius,
                padding = Size.padding.default,
                callback = function()
                    if opts.on_start_next then opts.on_start_next(model.next_book) end
                end,
            }
            rows[#rows + 1] = vgap(Size.padding.default)
        elseif #model.suggestions > 0 then
            rows[#rows + 1] = TextWidget:new{
                text = _("Next from your Want to Read"),
                face = face("cfont", 20),
                fgcolor = BLACK,
            }
            rows[#rows + 1] = vgap(Size.padding.small)
            for _, b in ipairs(model.suggestions) do
                local suggestion = b
                rows[#rows + 1] = Button:new{
                    text = titleOf(suggestion),
                    width = content_w,
                    radius = btn_radius,
                    padding = Size.padding.default,
                    callback = function()
                        if opts.on_open then opts.on_open(suggestion) end
                    end,
                }
                rows[#rows + 1] = vgap(Size.padding.small)
            end
            rows[#rows + 1] = vgap(Size.padding.small)
        end

        -- Return / Close.
        local buttons = HorizontalGroup:new{ align = "center" }
        buttons[#buttons + 1] = Button:new{
            text = _("Return to Library"),
            radius = btn_radius,
            padding = Size.padding.default,
            callback = function()
                if opts.on_return then opts.on_return()
                elseif opts.on_close then opts.on_close() end
            end,
        }
        buttons[#buttons + 1] = hgap(Size.padding.default)
        buttons[#buttons + 1] = Button:new{
            text = _("Close"),
            radius = btn_radius,
            padding = Size.padding.default,
            callback = function()
                if opts.on_close then opts.on_close() end
            end,
        }
        rows[#rows + 1] = buttons

        local card = FrameContainer:new{
            padding = Size.padding.large,
            margin = 0,
            bordersize = Size.border.default,
            color = BLACK,
            background = WHITE,
            radius = Screen:scaleBySize(14),
            rows,
        }
        self[1] = CenterContainer:new{
            dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh },
            card,
        }
        self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    end

    function Dialog:refreshStars()
        for i, star in ipairs(self._stars or {}) do
            star:setFilled(i <= self.rating)
        end
        local UIManager = require("ui/uimanager")
        UIManager:setDirty(self, "ui")
    end

    function Dialog:onTapClose() return true end
    function Dialog:onCloseWidget()
        local UIManager = require("ui/uimanager")
        UIManager:setDirty(nil, "full")
    end

    return Dialog:new{}
end

return Finished

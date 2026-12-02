--[[--
Editorial book details card (v0.9.0, Phase 1B).

Long-press a book, or choose Book details in the reader menu. The same card
either way. A normal tap still opens the book. Description text is passed in
already loaded; this module does not scan the library.

Layout:
  - Rounded outer card matching Controls and the Home screen.
  - Top hero (2 columns on wide screens, stacked on narrow screens):
      Left:  cover with soft drop shadow, themed progress bar, and a filled
             accent pill CTA (Open / Continue).
      Right: title, accent author/series links, interactive 1–5 star rating,
             compact metadata pills (format, pages, size, last read), genre &
             collection chips, and other copies.
  - Subtle hairline divider.
  - Full-width synopsis/description pager (tap or vertical swipe; no scrollbar).
  - Rounded bottom action bar: Want to Read, Mark finished / unread, More, Close.

On colour e-ink (Kindle Colorsoft / Kobo Colour), the card samples an adaptive
accent from the book's cover (clamped for e-ink legibility), falling back to
the active palette accent; monochrome e-ink stays pure crisp grayscale.
--]]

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
local LineWidget = require("ui/widget/linewidget")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Core = require("librarycore")
local Covers = require("librarycovers")
local Theme = require("librarytheme")
local Tiles = require("librarytile")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE

local OPEN_LABEL = { open = _("Open"), continue = _("Continue") }
local STATUS_LABEL = { mark_finished = _("Mark finished"), mark_unread = _("Mark unread") }

local function face(name, size)
    local f = Font:getFace(name, size)
    if f then return f end
    return Font:getFace("cfont", size)
end

local function progressText(book)
    local pct, left = Core.progressParts(book)
    if left then return T(_("%1% · %2 left"), pct, left) end
    return T(_("%1%"), pct)
end

local function vgap(px)
    return VerticalSpan:new{ width = px }
end

local function hgap(px)
    return HorizontalSpan:new{ width = px }
end

local ColorLine = Widget:extend{ width = 0, height = 1, color = BLACK }
function ColorLine:getSize() return Geom:new{ w = self.width, h = self.height } end
function ColorLine:paintTo(bb, x, y) Theme.paintRect(bb, x, y, self.width, self.height, self.color) end

----------------------------------------------------------------------------
-- Tappable name (author or series): accent text + accent underline
----------------------------------------------------------------------------

local Link = InputContainer:extend{
    text = "",
    size = 18,
    italic = false,
    color = nil,
    max_width = nil,
    on_tap = nil,
}

function Link:init()
    local c = self.color or BLACK
    local f = self.italic and face("NotoSans-Italic.ttf", self.size) or face("cfont", self.size)
    local label = TextWidget:new{
        text = self.text, face = f, fgcolor = c,
        max_width = self.max_width,
    }
    local w = label:getSize().w
    local rule = ColorLine:new{
        color = c,
        width = math.max(1, w),
        height = math.max(1, Size.line.thin),
    }
    self[1] = VerticalGroup:new{ align = "left", label, rule }
    local s = self[1]:getSize()
    self.dimen = Geom:new{ x = 0, y = 0, w = s.w, h = s.h }
    self.ges_events = {
        TapLink = { GestureRange:new{ ges = "tap", range = function() return Core.gestureRect(self.dimen) end } },
    }
end

function Link:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    InputContainer.paintTo(self, bb, x, y)
end

function Link:onTapLink()
    if self.on_tap then self.on_tap() end
    return true
end

--- A name with nothing to open (its shelf holds only this book): plain
-- text, the same height as a Link so rows stay aligned.
local function plainName(text, size, italic, max_width)
    local f = italic and face("NotoSans-Italic.ttf", size) or face("cfont", size)
    return VerticalGroup:new{
        align = "left",
        TextWidget:new{ text = text, face = f, fgcolor = Blitbuffer.COLOR_GRAY_3, max_width = max_width },
        VerticalSpan:new{ width = math.max(1, Size.line.thin) },
    }
end

----------------------------------------------------------------------------
-- Filled primary CTA pill (Open / Continue) with RGB32 accent fill
----------------------------------------------------------------------------

local PrimaryPill = InputContainer:extend{
    text = "",
    width = 160,
    fill = nil,
    on_tap = nil,
}

function PrimaryPill:init()
    local bg = self.fill or BLACK
    local label = TextWidget:new{
        text = self.text,
        face = face("cfont", 20),
        bold = true,
        fgcolor = WHITE,
        bgcolor = bg,
        max_width = math.max(24, self.width - 2 * Size.padding.large),
    }
    local h = math.max(Screen:scaleBySize(44), label:getSize().h + 2 * Size.padding.default + 4)
    local radius = math.floor(h / 2)
    self[1] = FrameContainer:new{
        width = self.width,
        height = h,
        padding = 0,
        margin = 0,
        bordersize = 0,
        background = bg,
        radius = radius,
        CenterContainer:new{
            dimen = Geom:new{ w = self.width, h = h },
            label,
        },
    }
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = h }
    self.ges_events = {
        TapCta = { GestureRange:new{ ges = "tap", range = function() return Core.gestureRect(self.dimen) end } },
    }
end

function PrimaryPill:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    InputContainer.paintTo(self, bb, x, y)
end

function PrimaryPill:onTapCta()
    if self.on_tap then self.on_tap() end
    return true
end

----------------------------------------------------------------------------
-- Interactive 1–5 star rating widget
----------------------------------------------------------------------------

local Star = InputContainer:extend{
    index = 1,
    filled = false,
    fill_color = nil,
    empty_color = nil,
    on_tap = nil,
}

function Star:init()
    self.label = TextWidget:new{
        text = self.filled and "\u{2605}" or "\u{2606}",
        face = face("cfont", 26),
        fgcolor = self.filled and (self.fill_color or BLACK) or (self.empty_color or Blitbuffer.COLOR_GRAY_7),
    }
    self[1] = self.label
    local s = self.label:getSize()
    self.dimen = Geom:new{ x = 0, y = 0, w = s.w, h = s.h }
    self.ges_events = {
        TapStar = { GestureRange:new{ ges = "tap", range = function() return Core.gestureRect(self.dimen) end } },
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
    self.label.fgcolor = self.filled and (self.fill_color or BLACK) or (self.empty_color or Blitbuffer.COLOR_GRAY_7)
    self.label:setText(self.filled and "\u{2605}" or "\u{2606}")
end

----------------------------------------------------------------------------
-- Compact metadata pill (non-tappable) & genre/collection chip (tappable)
----------------------------------------------------------------------------

local function metaPill(text, bg, max_w)
    local pad_x = Size.padding.default
    local pad_y = math.max(3, Size.padding.tiny or 3)
    local label = TextWidget:new{
        text = text,
        face = face("cfont", 13),
        fgcolor = Blitbuffer.COLOR_GRAY_3,
        bgcolor = bg,
        max_width = math.max(24, (max_w or 240) - 2 * pad_x),
    }
    local radius = math.floor((label:getSize().h + 2 * pad_y) / 2)
    return FrameContainer:new{
        padding = 0,
        padding_left = pad_x,
        padding_right = pad_x,
        padding_top = pad_y,
        padding_bottom = pad_y,
        margin = 0,
        bordersize = 0,
        background = bg,
        radius = radius,
        label,
    }
end

local Chip = InputContainer:extend{
    kind = nil,
    name = "",
    border_color = nil,
    text_color = nil,
    max_width = nil,
    on_tap = nil,
}

function Chip:init()
    local pad_x = Size.padding.default
    local pad_y = Size.padding.small
    local label = TextWidget:new{
        text = self.name,
        face = face("cfont", 14),
        fgcolor = self.text_color or BLACK,
        max_width = math.max(24, (self.max_width or 200) - 2 * pad_x - 4),
    }
    local radius = math.floor((label:getSize().h + 2 * pad_y) / 2)
    self[1] = FrameContainer:new{
        padding = 0,
        padding_left = pad_x,
        padding_right = pad_x,
        padding_top = pad_y,
        padding_bottom = pad_y,
        bordersize = self.plain and 0 or Size.border.thin, -- plain: only this book, nothing to open
        color = self.border_color or Blitbuffer.COLOR_GRAY_7,
        background = WHITE,
        radius = radius,
        label,
    }
    local s = self[1]:getSize()
    self.dimen = Geom:new{ x = 0, y = 0, w = s.w, h = s.h }
    if self.plain then return end
    self.ges_events = {
        TapChip = { GestureRange:new{ ges = "tap", range = function() return Core.gestureRect(self.dimen) end } },
    }
end

function Chip:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    InputContainer.paintTo(self, bb, x, y)
end

function Chip:onTapChip()
    if self.plain then return false end
    if self.on_tap then self.on_tap(self.kind, self.name) end
    return true
end

----------------------------------------------------------------------------
-- Description: whole pages, tap or swipe. No scrollbar.
----------------------------------------------------------------------------

local Pager = InputContainer:extend{
    box = nil,
    label = nil,
    width = nil,
    height = nil,
    dialog = nil,
}

function Pager:init()
    local group = VerticalGroup:new{ align = "left", self.box }
    if self.label then
        table.insert(group, vgap(4))
        table.insert(group, self.label)
    end
    self[1] = group
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.ges_events = {
        SwipePage = { GestureRange:new{ ges = "swipe", range = function() return Core.gestureRect(self.dimen) end } },
        TapPage = { GestureRange:new{ ges = "tap", range = function() return Core.gestureRect(self.dimen) end } },
    }
    self:refreshLabel()
end

function Pager:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    InputContainer.paintTo(self, bb, x, y)
end

function Pager:pageCount()
    local vis = self.box:getVisLineCount() or 1
    local all = self.box:getAllLineCount() or 1
    if vis < 1 then vis = 1 end
    return math.max(1, math.ceil(all / vis))
end

function Pager:currentPage()
    local vis = self.box:getVisLineCount() or 1
    if vis < 1 then vis = 1 end
    local top = self.box.virtual_line_num or 1
    return math.min(self:pageCount(), math.floor((top - 1) / vis) + 1)
end

function Pager:refreshLabel()
    if not self.label then return end
    self.label:setText(string.format("%d / %d", self:currentPage(), self:pageCount()))
end

function Pager:turn(delta)
    local cur = self:currentPage()
    local count = self:pageCount()
    local target = Core.detailsNextPage(cur, count, delta)
    if target == cur then return end
    local vis = self.box:getVisLineCount() or 1
    self.box:scrollToRatio((target - 1) * vis / math.max(1, self.box:getAllLineCount() or 1))
    self:refreshLabel()
    UIManager:setDirty(self.dialog, function() return "ui", Core.gestureRect(self.dimen) end)
end

function Pager:onTapPage(_, ges)
    local p = ges and ges.pos
    if not p then return false end
    local rect = Core.gestureRect(self.dimen)
    local delta = Core.detailsTapDelta(p.x, rect.x, rect.w)
    self:turn(delta)
    return true
end

function Pager:onSwipePage(_, ges)
    local dir = ges and ges.direction
    if dir == "north" or dir == "west" then self:turn(1); return true end
    if dir == "south" or dir == "east" then self:turn(-1); return true end
    return false
end

local function makePager(w, h, text, dialog)
    w, h = math.max(1, w), math.max(1, h)
    local body = face("cfont", 17)
    local function box(height)
        return TextBoxWidget:new{
            text = text,
            face = body,
            width = w,
            height = math.max(1, height),
            fgcolor = Blitbuffer.COLOR_GRAY_2,
            bgcolor = WHITE,
            dialog = dialog,
            alignment = "left",
            justified = false,
        }
    end
    local widget = box(h)
    local label
    local overflows = (widget:getAllLineCount() or 1) > (widget:getVisLineCount() or 1)
    if overflows then
        local sample = TextWidget:new{ text = "0 / 0", face = face("cfont", 14), fgcolor = Blitbuffer.COLOR_GRAY_5 }
        local label_h = sample:getSize().h + 4
        sample:free()
        widget:free()
        widget = box(math.max(1, h - label_h))
        label = TextWidget:new{ text = "", face = face("cfont", 14), fgcolor = Blitbuffer.COLOR_GRAY_5 }
    end
    return Pager:new{
        box = widget,
        label = label,
        width = w,
        height = h,
        dialog = dialog,
    }
end

----------------------------------------------------------------------------
-- Card
----------------------------------------------------------------------------

local Details = InputContainer:extend{
    name = "LibraryBookDetails",
    modal = true, -- above the reader (and the search keyboard, if it is still up)
    book = nil,
    info = nil,
    already_open = false,
    covers = nil,
    cover_cache = nil,
    on_continue = nil,
    on_status = nil,
    on_rating = nil,
    on_close = nil,
    on_more = nil,
    on_shelf = nil,
    on_want = nil,
    want_in = false,
    covers_fullscreen = true,
}

function Details:init()
    local sw = Screen:getWidth()
    local sh = Screen:getHeight()
    local L = Core.detailsLayout(sw, sh)
    local info = self.info or {}
    self.info = info
    local gap = L.gap

    self.status_button = nil
    self.progress_widget = nil
    self.pager = nil
    self._stars = nil
    self.rating = math.floor(tonumber(info.rating or (self.book and self.book.rating)) or 0)
    if self.rating < 0 then self.rating = 0 elseif self.rating > 5 then self.rating = 5 end

    self._tokens = Theme.current()
    self._accent = Theme.colorOr(self._tokens, self._tokens.accent, BLACK)
    self._surface = Theme.colorOr(self._tokens, self._tokens.soft_surface, Blitbuffer.COLOR_GRAY_E)
    self._bar_track = Theme.colorOr(self._tokens, self._tokens.bar_track, Blitbuffer.COLOR_GRAY_D)
    self._star_color = Theme.colorOr(self._tokens, self._tokens.secondary, BLACK)

    local buttons = self:buildBottom(L.inner_w)
    local buttons_h = buttons:getSize().h
    local body_h = math.max(1, L.inner_h - buttons_h - gap)

    local body
    if L.columns == 2 then
        body = self:buildEditorial(L, body_h)
    else
        body = self:buildStack(L, body_h)
    end

    local content = VerticalGroup:new{ align = "left", body, vgap(gap), buttons }
    local card_radius = Screen:scaleBySize(16)
    local card = FrameContainer:new{
        padding = L.pad,
        margin = 0,
        bordersize = L.border,
        color = Blitbuffer.COLOR_GRAY_7,
        background = WHITE,
        radius = card_radius,
        content,
    }
    self[1] = FrameContainer:new{
        padding = L.margin,
        margin = 0,
        bordersize = 0,
        background = WHITE,
        width = sw,
        height = sh,
        card,
    }
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.frame_box = Geom:new{
        x = L.margin, y = L.margin,
        w = sw - 2 * L.margin, h = sh - 2 * L.margin,
    }
    self.ges_events = {
        TapCard = { GestureRange:new{ ges = "tap", range = function() return Core.gestureRect(self.dimen) end } },
        SwipeCard = { GestureRange:new{ ges = "swipe", range = function() return Core.gestureRect(self.dimen) end } },
    }
    if Device:hasKeys() and Device.input and Device.input.group then
        local back = Core.detailsCloseKeys(Device.input.group.Back, Device:hasFewKeys())
        self.key_events = {
            Close = { { back } },
            NextPage = { { Device.input.group.PgFwd } },
            PrevPage = { { Device.input.group.PgBack } },
        }
    end
end

function Details:getSize()
    return Geom:new{ w = self.dimen.w, h = self.dimen.h }
end

function Details:progressBook()
    return {
        status = self.book and self.book.status,
        percent = self.book and self.book.percent,
        time_left = self.info and self.info.time_left,
    }
end

function Details:setProgress()
    if self.progress_widget and self.progress_widget.setText then
        self.progress_widget:setText(progressText(self:progressBook()))
        UIManager:setDirty(self, function() return "ui", self.dimen end)
    end
end

function Details:setRating(r)
    self.rating = math.floor(tonumber(r) or 0)
    if self.rating < 0 then self.rating = 0 elseif self.rating > 5 then self.rating = 5 end
    for i, star in ipairs(self._stars or {}) do
        star:setFilled(i <= self.rating)
    end
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

function Details:wantText()
    return _(Core.wantToReadLabel(self.want_in))
end

function Details:setWantLabel(in_collection)
    self.want_in = in_collection and true or false
    if self.want_button and self.want_button.setText then
        self.want_button:setText(self:wantText(), self.want_button.width)
        UIManager:setDirty(self, function() return "ui", self.dimen end)
    end
end

function Details:setStatusLabel()
    if not self.status_button then return end
    local id = Core.detailsStatusAction(self.book)
    self.status_button:setText(STATUS_LABEL[id], self.status_button.width)
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

function Details:takeCover(w, h)
    if not (self.covers and self.cover_cache and self.book) then return nil end
    local ok, bb = pcall(Tiles.getCover, self.cover_cache, self.covers, self.book, w, h)
    if not ok or not bb then return nil end
    -- Sample adaptive cover accent while colour theme is enabled.
    if self._tokens and self._tokens.color_enabled and Covers.sampleAccent then
        local ok_a, hex = pcall(Covers.sampleAccent, bb, self.book.path)
        if ok_a and type(hex) == "string" then
            local c = Theme.color(hex)
            if not rawequal(c, nil) then self._accent = c end
        end
    end
    if not bb.copy then return nil end
    local copied, copy = pcall(function() return bb:copy() end)
    if copied and copy then return copy end
    return nil
end

function Details:buildCover(w, h)
    w, h = math.max(1, w), math.max(1, h)
    local b = Size.border.thin
    local sh = Tiles.shadowSize and Tiles.shadowSize() or 2
    local box_w, box_h = math.max(1, w - sh), math.max(1, h - sh)
    local copy = self:takeCover(math.max(1, box_w - 2 * b), math.max(1, box_h - 2 * b))
    local framed
    if copy then
        framed = FrameContainer:new{
            padding = 0,
            margin = 0,
            bordersize = b,
            color = Blitbuffer.COLOR_GRAY_7,
            background = WHITE,
            ImageWidget:new{
                image = copy,
                width = math.max(1, box_w - 2 * b),
                height = math.max(1, box_h - 2 * b),
                image_disposable = true,
            },
        }
    else
        local pad = Size.padding.default
        local inner_w = math.max(1, box_w - 2 * pad - 2 * b)
        local inner_h = math.max(1, box_h - 2 * pad - 2 * b)
        local title = self.info.title
        if type(title) ~= "string" or title == "" then title = _("Book") end
        framed = FrameContainer:new{
            padding = pad,
            margin = 0,
            bordersize = b,
            color = Blitbuffer.COLOR_GRAY_7,
            background = self._surface,
            width = box_w,
            height = box_h,
            CenterContainer:new{
                dimen = Geom:new{ w = inner_w, h = inner_h },
                TextBoxWidget:new{
                    text = title,
                    face = face("cfont", 15),
                    bold = true,
                    width = inner_w,
                    height = inner_h,
                    alignment = "center",
                    fgcolor = BLACK,
                    bgcolor = self._surface,
                    height_overflow_show_ellipsis = true,
                },
            },
        }
    end
    if Tiles.Shadow then
        return Tiles.Shadow:new{ framed }
    end
    return framed
end

function Details:buildProgress(width)
    local pb = self:progressBook()
    local pct = Core.progressPercent(pb) or 0
    local frac = math.max(0, math.min(1, pct / 100))
    local label = TextWidget:new{
        text = progressText(pb),
        face = face("cfont", 14),
        bold = true,
        fgcolor = Blitbuffer.COLOR_GRAY_3,
        max_width = math.max(1, width),
    }
    self.progress_widget = label
    if Tiles.Bar then
        local bar = Tiles.Bar:new{
            width = math.max(1, width),
            height = math.max(5, Screen:scaleBySize(4)),
            fraction = frac,
            fill = self._accent,
            track = self._bar_track,
        }
        return VerticalGroup:new{ align = "left", bar, vgap(6), label }
    end
    return label
end

function Details:buildContinue(width)
    local id = Core.detailsOpenAction(self.book)
    return PrimaryPill:new{
        text = OPEN_LABEL[id],
        width = math.max(1, width),
        fill = self._accent,
        on_tap = function()
            if self.on_continue then self.on_continue() end
        end,
    }
end

function Details:buildStars()
    local row = HorizontalGroup:new{ align = "center" }
    self._stars = {}
    for i = 1, 5 do
        local star = Star:new{
            index = i,
            filled = i <= self.rating,
            fill_color = self._star_color,
            empty_color = Blitbuffer.COLOR_GRAY_9,
            on_tap = function(idx)
                local next_r = Core.toggleRating(self.rating, idx)
                self:setRating(next_r)
                if self.on_rating then self.on_rating(next_r) end
            end,
        }
        self._stars[i] = star
        table.insert(row, star)
        if i < 5 then table.insert(row, hgap(Size.padding.small)) end
    end
    return row
end

function Details:buildMetaPills(max_w)
    local pills = self.info.meta_pills
    if type(pills) ~= "table" or #pills == 0 then
        pills = Core.detailsMetaPills(self.book)
    end
    if #pills == 0 then return nil end
    local gap = Size.padding.small
    local widgets, widths = {}, {}
    for i, label in ipairs(pills) do
        local p = metaPill(label, self._surface, max_w)
        widgets[i] = p
        widths[i] = p:getSize().w
    end
    local packed = Core.packRows(widths, max_w, gap)
    local col = VerticalGroup:new{ align = "left" }
    for r, idxs in ipairs(packed) do
        if r > 1 then table.insert(col, vgap(gap)) end
        local row = HorizontalGroup:new{ align = "center" }
        for j, i in ipairs(idxs) do
            if j > 1 then table.insert(row, hgap(gap)) end
            table.insert(row, widgets[i])
        end
        table.insert(col, row)
    end
    return col
end

function Details:buildChips(max_w, max_h)
    local items = {}
    local gl, cl = self.info.genre_links or {}, self.info.collection_links or {}
    for i, name in ipairs(self.info.genres or {}) do
        if type(name) == "string" and name ~= "" then
            items[#items + 1] = { kind = "genres", name = name, plain = gl[i] == false }
        end
    end
    for i, name in ipairs(self.info.collections or {}) do
        if type(name) == "string" and name ~= "" then
            items[#items + 1] = { kind = "collections", name = name, plain = cl[i] == false }
        end
    end
    if #items == 0 then return nil end
    local gap = Size.padding.small
    local widgets, widths = {}, {}
    local is_color = self._tokens and self._tokens.color_enabled
    for i, item in ipairs(items) do
        local chip = Chip:new{
            kind = item.kind,
            name = item.name,
            border_color = is_color and self._accent or Blitbuffer.COLOR_GRAY_7,
            text_color = is_color and self._accent or BLACK,
            max_width = max_w,
            plain = item.plain,
            on_tap = not item.plain and self.on_shelf or nil,
        }
        widgets[i] = chip
        widths[i] = chip:getSize().w
    end
    local packed = Core.packRows(widths, max_w, gap)
    local col = VerticalGroup:new{ align = "left" }
    local used = 0
    for _r, idxs in ipairs(packed) do
        local row = HorizontalGroup:new{ align = "center" }
        for j, i in ipairs(idxs) do
            if j > 1 then table.insert(row, hgap(gap)) end
            table.insert(row, widgets[i])
        end
        local row_h = row:getSize().h
        local add = row_h + (used > 0 and gap or 0)
        if max_h and used > 0 and used + add > max_h then break end
        if used > 0 then table.insert(col, vgap(gap)) end
        table.insert(col, row)
        used = used + add
    end
    if used == 0 then return nil end
    return col
end

function Details:buildAuthors(max_w)
    local names = self.info.authors or {}
    if #names == 0 then return nil end
    local gap = Size.padding.default
    local pieces, widths = {}, {}
    local links = self.info.author_links
    for i, name in ipairs(names) do
        local link
        if links and links[i] == false then
            link = plainName(name, 17, true, math.max(1, max_w - 16))
        else
            link = Link:new{
                text = name,
                italic = true,
                size = 17,
                color = self._accent,
                max_width = math.max(1, max_w - 16),
                on_tap = function()
                    if self.on_shelf then self.on_shelf("authors", name) end
                end,
            }
        end
        local piece = link
        if i < #names then
            local comma = TextWidget:new{
                text = ",",
                face = face("cfont", 17),
                fgcolor = BLACK,
            }
            piece = HorizontalGroup:new{ align = "bottom", link, comma }
        end
        pieces[i] = piece
        widths[i] = piece:getSize().w
    end
    local packed = Core.packRows(widths, max_w, gap)
    local col = VerticalGroup:new{ align = "left" }
    for r, idxs in ipairs(packed) do
        if r > 1 then table.insert(col, vgap(Size.padding.small)) end
        local row = HorizontalGroup:new{ align = "bottom" }
        for j, i in ipairs(idxs) do
            if j > 1 then table.insert(row, hgap(gap)) end
            table.insert(row, pieces[i])
        end
        table.insert(col, row)
    end
    return col
end

function Details:buildSeries(max_w)
    local line = self.info.series_line
    if type(line) ~= "string" or line == "" then return nil end
    local series = self.info.series
    if self.info.series_link == false then return plainName(line, 15, false, max_w) end
    return Link:new{
        text = line,
        size = 15,
        color = self._accent,
        max_width = max_w,
        on_tap = function()
            if series and self.on_shelf then self.on_shelf("series", series) end
        end,
    }
end

function Details:buildTitle(max_w)
    local title = self.info.title
    if type(title) ~= "string" or title == "" then title = _("Book") end
    return TextBoxWidget:new{
        text = title,
        face = face("cfont", 23),
        bold = true,
        width = math.max(1, max_w),
        fgcolor = BLACK,
        bgcolor = WHITE,
        alignment = "left",
    }
end

function Details:buildCopies(max_w)
    local copies = self.info and self.info.copies
    if type(copies) ~= "table" or #copies == 0 then return nil end
    local col = VerticalGroup:new{ align = "left" }
    table.insert(col, TextWidget:new{
        text = _("Other copies"),
        face = face("cfont", 14),
        fgcolor = Blitbuffer.COLOR_GRAY_4,
        max_width = math.max(1, max_w),
    })
    for _, c in ipairs(copies) do
        if type(c) == "table" and type(c.path) == "string" and c.path ~= "" then
            local path = c.path
            table.insert(col, vgap(Size.padding.small))
            table.insert(col, Link:new{
                text = type(c.label) == "string" and c.label ~= "" and c.label or path,
                size = 14,
                color = self._accent,
                max_width = math.max(1, max_w),
                on_tap = function()
                    if self.on_open_copy then self.on_open_copy(path) end
                end,
            })
        end
    end
    if #col <= 1 then return nil end
    return col
end

local FACT_SKIP = { title = true, author = true, series = true, progress = true }

function Details:buildFacts(max_w)
    local facts = self.info and self.info.facts
    if type(facts) ~= "table" or #facts == 0 then return nil end
    local col = VerticalGroup:new{ align = "left" }
    local f = face("cfont", 15)
    for _i, fact in ipairs(facts) do
        if type(fact) == "table" and not FACT_SKIP[fact.id]
                and type(fact.label) == "string" and type(fact.value) == "string" and fact.value ~= "" then
            local value = fact.value
            if fact.id == "last_read" and value == "Never" then value = _("Never") end
            if #col > 0 then table.insert(col, vgap(Size.padding.small)) end
            table.insert(col, TextWidget:new{
                text = _(fact.label) .. "  " .. value,
                face = f,
                fgcolor = BLACK,
                max_width = math.max(1, max_w),
            })
        end
    end
    if #col == 0 then return nil end
    return col
end

function Details:buildHeroRight(max_w, chip_max_h)
    local col = VerticalGroup:new{ align = "left", self:buildTitle(max_w) }
    local authors = self:buildAuthors(max_w)
    if authors then
        table.insert(col, vgap(Size.padding.small))
        table.insert(col, authors)
    end
    local series = self:buildSeries(max_w)
    if series then
        table.insert(col, vgap(Size.padding.small))
        table.insert(col, series)
    end
    table.insert(col, vgap(Size.padding.default))
    table.insert(col, self:buildStars())
    local meta = self:buildMetaPills(max_w)
    if meta then
        table.insert(col, vgap(Size.padding.default))
        table.insert(col, meta)
    end
    local chips = self:buildChips(max_w, chip_max_h)
    if chips then
        table.insert(col, vgap(Size.padding.default))
        table.insert(col, chips)
    end
    local copies = self:buildCopies(max_w)
    if copies then
        table.insert(col, vgap(Size.padding.default))
        table.insert(col, copies)
    end
    return col
end

function Details:descriptionText()
    local text = self.info.description
    if type(text) ~= "string" or text == "" then return _("No description") end
    return text
end

--- Editorial 2-column top hero + hairline divider + full-width synopsis below.
-- Eliminates the empty middle void under the left column and gives the
-- synopsis a wide, comfortable reading measure.
function Details:buildEditorial(L, body_h)
    local gap = L.gap
    local cover_w = L.cover_w
    local max_cover_h = math.min(L.cover_h, math.max(140, math.floor(body_h * 0.44)))
    -- Build cover first so adaptive accent is sampled before building progress/CTA/links!
    local cover = self:buildCover(cover_w, max_cover_h)
    local progress = self:buildProgress(cover_w)
    local cta = self:buildContinue(cover_w)
    local left = VerticalGroup:new{
        align = "left",
        cover,
        vgap(Size.padding.default),
        progress,
        vgap(Size.padding.default),
        cta,
    }
    local right = self:buildHeroRight(L.text_w, math.floor(body_h * 0.22))
    local hero = HorizontalGroup:new{ align = "top", left, hgap(gap), right }
    local divider = LineWidget:new{
        background = Blitbuffer.COLOR_GRAY_D,
        dimen = Geom:new{ w = L.inner_w, h = math.max(1, Size.line.thin) },
    }
    local hero_h = hero:getSize().h
    local desc_h = math.max(60, body_h - hero_h - gap * 2 - divider:getSize().h)
    self.pager = makePager(L.inner_w, desc_h, self:descriptionText(), self)
    return VerticalGroup:new{
        align = "left",
        hero,
        vgap(gap),
        divider,
        vgap(gap),
        self.pager,
    }
end

--- Narrow or short screens: cover, progress, CTA, metadata, then synopsis.
function Details:buildStack(L, body_h)
    local gap = L.gap
    local width = L.inner_w
    local cover = self:buildCover(L.cover_w, math.min(L.cover_h, math.floor(body_h * 0.30)))
    local progress = self:buildProgress(width)
    local cta = self:buildContinue(width)
    local right = self:buildHeroRight(width, math.floor(body_h * 0.16))
    local top_h = cover:getSize().h + progress:getSize().h + cta:getSize().h
        + right:getSize().h + gap * 4
    local desc_h = math.max(48, body_h - top_h)
    self.pager = makePager(width, desc_h, self:descriptionText(), self)
    return VerticalGroup:new{
        align = "left",
        cover,
        vgap(gap),
        progress,
        vgap(gap),
        cta,
        vgap(gap),
        right,
        vgap(gap),
        self.pager,
    }
end

function Details:buildBottom(width)
    local gap = Size.padding.small
    local n = 3
    local bw = math.max(1, math.floor((width - (n - 1) * gap) / n))
    local btn_radius = Size.radius.window or 10
    local status_id = Core.detailsStatusAction(self.book)
    local status = Button:new{
        text = STATUS_LABEL[status_id],
        width = bw,
        callback = function()
            if self.on_status then self.on_status() end
        end,
        margin = 0,
        bordersize = Size.border.thin,
        radius = btn_radius,
        padding = Size.padding.default,
        text_font_face = "cfont",
        text_font_size = 16,
        text_font_bold = false,
    }
    self.status_button = status
    local more = Button:new{
        text = _("More"),
        width = bw,
        callback = function()
            if self.on_more then self.on_more() end
        end,
        margin = 0,
        bordersize = Size.border.thin,
        radius = btn_radius,
        padding = Size.padding.default,
        text_font_face = "cfont",
        text_font_size = 16,
        text_font_bold = false,
    }
    local close = Button:new{
        text = _("Close"),
        width = bw,
        callback = function()
            if self.on_close then self.on_close() else UIManager:close(self) end
        end,
        margin = 0,
        bordersize = Size.border.thin,
        radius = btn_radius,
        padding = Size.padding.default,
        text_font_face = "cfont",
        text_font_size = 16,
        text_font_bold = false,
    }
    local row = HorizontalGroup:new{ align = "center", status, hgap(gap), more, hgap(gap), close }
    if not self.on_want then return row end
    local want = Button:new{
        text = self:wantText(),
        width = math.max(1, width),
        callback = function()
            if self.on_want then self.on_want() end
        end,
        margin = 0,
        bordersize = Size.border.thin,
        radius = btn_radius,
        padding = Size.padding.default,
        text_font_face = "cfont",
        text_font_size = 16,
        text_font_bold = false,
    }
    self.want_button = want
    return VerticalGroup:new{ align = "left", want, vgap(gap), row }
end

function Details:onTapCard(_, ges)
    local p = ges and ges.pos
    if p and Core.detailsTapOutside(p.x, p.y, self.frame_box) then
        if self.on_close then self.on_close() else UIManager:close(self) end
    end
    return true
end

function Details:onSwipeCard()
    return true
end

function Details:onClose()
    if self.on_close then self.on_close() else UIManager:close(self) end
    return true
end

function Details:onNextPage()
    if self.pager then self.pager:turn(1) end
    return true
end

function Details:onPrevPage()
    if self.pager then self.pager:turn(-1) end
    return true
end

return Details

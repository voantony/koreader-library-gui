--[[--
Read-only book details card.

Long-press a book, or choose Book details in the reader menu. The same card
either way. A normal tap still opens the book. Description text is passed in
already loaded; this module does not scan the library.

Editorial card (v0.9.0): a rounded card with a soft shadow. Two columns
when the screen is wide enough: cover (with its own subtle shadow), a
progress bar and a filled Continue (or Open) pill on the left; title,
tappable authors and series, the reader's 1-5 star rating, compact
metadata pills and genre/collection chips on the right. A hairline
divider, then the description full-width below the hero, then rounded
pills along the bottom: Want to Read, Mark finished / Mark unread, More
and Close. One column when two do not fit.

The description pages with a tap or a vertical swipe. There is no scrollbar.
On colour screens the links, stars and Continue pill take the theme or
cover accent; monochrome keeps the exact black-on-white rendering. The
only edit the card makes is the reader's own star rating.
--]]

local Blitbuffer = require("ffi/blitbuffer")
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
local OverlapGroup = require("ui/widget/overlapgroup")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Core = require("librarycore")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

-- Phase 1 theme tokens, when the theme module is there: accents on colour
-- screens, the plain grays below everywhere else.
local Theme
do
    local ok, t = pcall(require, "librarytheme")
    if ok and type(t) == "table" then Theme = t end
end

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE
local GRAY_3 = Blitbuffer.COLOR_GRAY_3
local GRAY_7 = Blitbuffer.COLOR_GRAY_7
local GRAY_9 = Blitbuffer.COLOR_GRAY_9
local GRAY_D = Blitbuffer.COLOR_GRAY_D

local function theme()
    if not Theme then return nil end
    local ok, t = pcall(Theme.current)
    if ok and type(t) == "table" then return t end
    return nil
end

--- Theme colour for `hex` when colour is enabled, else `fallback`.
local function themed(hex, fallback)
    local t = theme()
    if t and Theme then return Theme.colorOr(t, hex, fallback) end
    return fallback
end

local function accentColor(fallback)
    local t = theme()
    return themed(t and t.accent, fallback)
end

--- Card corner radius: the Controls panel's px(40) at Colorsoft scale.
local function cardRadius()
    local u = math.min(Screen:getWidth(), Screen:getHeight()) / 1264
    return math.max(12, math.floor(40 * u + 0.5))
end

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

----------------------------------------------------------------------------
-- Tappable name (author or series): black text, black underline
----------------------------------------------------------------------------

local Link = InputContainer:extend{
    text = "",
    size = 18,
    italic = false,
    max_width = nil,
    on_tap = nil,
}

function Link:init()
    local f = self.italic and face("NotoSans-Italic.ttf", self.size) or face("cfont", self.size)
    local accent = accentColor(BLACK)
    local label = TextWidget:new{
        text = self.text, face = f, fgcolor = accent,
        max_width = self.max_width,
    }
    local w = label:getSize().w
    local rule = LineWidget:new{
        background = accent,
        dimen = Geom:new{ w = math.max(1, w), h = math.max(1, Size.line.thin) },
    }
    self[1] = VerticalGroup:new{ align = "left", label, rule }
    local s = self[1]:getSize()
    self.dimen = Geom:new{ x = 0, y = 0, w = s.w, h = s.h }
    self.ges_events = {
        TapLink = { GestureRange:new{ ges = "tap", range = function() return Core.gestureRect(self.dimen) end } },
    }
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
        TextWidget:new{ text = text, face = f, fgcolor = BLACK, max_width = max_width },
        VerticalSpan:new{ width = math.max(1, Size.line.thin) },
    }
end

----------------------------------------------------------------------------
-- Genre or collection chip. No section heading.
----------------------------------------------------------------------------

local Chip = InputContainer:extend{
    kind = nil,
    name = "",
    max_width = nil,
    on_tap = nil,
}

function Chip:init()
    local pad_x = Size.padding.default
    local pad_y = Size.padding.small
    local label = TextWidget:new{
        text = self.name,
        face = face("cfont", 15),
        fgcolor = BLACK,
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
        color = GRAY_7,
        background = themed(theme() and theme().soft_surface, WHITE),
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

function Chip:onTapChip()
    if self.plain then return false end
    if self.on_tap then self.on_tap(self.kind, self.name) end
    return true
end

----------------------------------------------------------------------------
-- Small painted pieces: shadow sheet, progress bar, stars, pills
----------------------------------------------------------------------------

--- A rounded rectangle painted directly (a shadow sheet behind a cover
-- or behind the whole card).
local Sheet = Widget:extend{
    width = 0,
    height = 0,
    color = nil,
    radius = 0,
}

function Sheet:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
end

function Sheet:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function Sheet:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    if self.color then
        bb:paintRoundedRect(x, y, self.width, self.height, self.color, self.radius)
    end
end

--- Rounded progress bar: light track, filled portion in `fill`.
local ProgressBar = Widget:extend{
    width = 0,
    height = 8,
    fraction = 0,
    fill = nil,
    track = nil,
}

function ProgressBar:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
end

function ProgressBar:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function ProgressBar:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local r = math.floor(self.height / 2)
    bb:paintRoundedRect(x, y, self.width, self.height, self.track or GRAY_D, r)
    local fw = Core.barFill(self.width, self.fraction or 0, self.height)
    if fw >= self.height then
        bb:paintRoundedRect(x, y, fw, self.height, self.fill or GRAY_3, r)
    elseif fw > 0 then
        bb:paintRect(x, y, fw, self.height, self.fill or GRAY_3)
    end
end

--- The reader's 1-5 star rating: tap a star to set it, tap the lit star
-- that matches the current rating to clear it (Core.toggleRating).
local StarRow = InputContainer:extend{
    rating = 0,
    size = 30,
    on_rate = nil,
}

function StarRow:starColor(lit)
    if lit then
        local t = theme()
        return themed(t and t.secondary, BLACK)
    end
    return GRAY_7
end

function StarRow:init()
    self.rating = Core.clampRating(self.rating) or 0
    local row = HorizontalGroup:new{ align = "center" }
    self.stars = {}
    for i = 1, 5 do
        if i > 1 then table.insert(row, hgap(Size.padding.small)) end
        local star = TextWidget:new{
            text = i <= self.rating and "\u{2605}" or "\u{2606}",
            face = face("cfont", self.size),
            fgcolor = self:starColor(i <= self.rating),
        }
        self.stars[i] = star
        table.insert(row, star)
    end
    self[1] = row
    local sz = row:getSize()
    self.dimen = Geom:new{ x = 0, y = 0, w = sz.w, h = sz.h }
    self.ges_events = {
        TapStars = { GestureRange:new{ ges = "tap", range = function() return Core.gestureRect(self.dimen) end } },
    }
end

function StarRow:setRating(rating)
    self.rating = Core.clampRating(rating) or 0
    for i, star in ipairs(self.stars or {}) do
        if star.setText then
            star:setText(i <= self.rating and "\u{2605}" or "\u{2606}")
        end
    end
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

function StarRow:onTapStars(_, ges)
    local pos = ges and ges.pos
    if not pos or not self.dimen then return true end
    local cell = (self.dimen.w + Size.padding.small) / 5
    if cell < 1 then return true end
    local idx = math.floor((pos.x - self.dimen.x) / cell) + 1
    if idx < 1 then idx = 1 end
    if idx > 5 then idx = 5 end
    local next_rating = Core.toggleRating(self.rating, idx)
    self:setRating(next_rating)
    if self.on_rate then self.on_rate(next_rating) end
    return true
end

--- A rounded pill button: outlined, or filled when `fill` is a colour.
local Pill = InputContainer:extend{
    text = "",
    width = 0,
    height = nil,
    size = 16,
    bold = false,
    fill = nil,
    fg = nil,
    on_tap = nil,
}

function Pill:init()
    local label = TextWidget:new{
        text = self.text,
        face = face("cfont", self.size),
        bold = self.bold,
        fgcolor = self.fg or (self.fill and WHITE or BLACK),
    }
    self.label = label
    local h = self.height or (label:getSize().h + 2 * Size.padding.default)
    self.height = h
    local border = self.fill and 0 or Size.border.thin
    self[1] = FrameContainer:new{
        padding = 0,
        margin = 0,
        bordersize = border,
        color = GRAY_7,
        background = self.fill or WHITE,
        radius = math.floor(h / 2),
        CenterContainer:new{
            dimen = Geom:new{ w = math.max(1, self.width - 2 * border), h = h },
            label,
        },
    }
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = h }
    self.ges_events = {
        TapPill = { GestureRange:new{ ges = "tap", range = function() return Core.gestureRect(self.dimen) end } },
    }
end

function Pill:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function Pill:setText(text)
    self.text = text
    if self.label and self.label.setText then self.label:setText(text) end
end

function Pill:onTapPill()
    if self.on_tap then self.on_tap() end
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
    local pages = self:pageCount()
    if pages > 1 then
        self.label:setText(T(_("%1 / %2"), self:currentPage(), pages))
    end
end

function Pager:turn(dir)
    if dir > 0 then self.box:scrollDown()
    elseif dir < 0 then self.box:scrollUp()
    else return end
    self:refreshLabel()
    if self.dialog then
        UIManager:setDirty(self.dialog, function() return "ui", self.dimen end)
    end
end

function Pager:onSwipePage(_, ges)
    local pos = ges and ges.pos
    local dir = Core.descriptionPageTurn({
        kind = "swipe",
        direction = ges and ges.direction,
        x = pos and pos.x,
        y = pos and pos.y,
    }, self.dimen)
    if not dir then return false end
    self:turn(dir)
    return true
end

function Pager:onTapPage(_, ges)
    local pos = ges and ges.pos
    local dir = Core.descriptionPageTurn({
        kind = "tap",
        x = pos and pos.x,
        y = pos and pos.y,
    }, self.dimen)
    if dir then self:turn(dir) end
    return true
end

local function makePager(w, h, text, dialog)
    h = math.max(1, h)
    w = math.max(1, w)
    local body = face("cfont", 17)
    local function box(height)
        return TextBoxWidget:new{
            text = text,
            face = body,
            width = w,
            height = math.max(1, height),
            fgcolor = BLACK,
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
        local sample = TextWidget:new{ text = "0 / 0", face = face("cfont", 14), fgcolor = BLACK }
        local label_h = sample:getSize().h + 4
        sample:free()
        widget:free()
        widget = box(math.max(1, h - label_h))
        label = TextWidget:new{ text = "", face = face("cfont", 14), fgcolor = BLACK }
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
    on_close = nil,
    on_more = nil,
    on_shelf = nil,
    on_want = nil,
    on_rating = nil,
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
    self.progress_bar = nil
    self.star_row = nil
    self.pager = nil
    self.rating = Core.clampRating(self.book and self.book.rating)

    local buttons = self:buildBottom(L.inner_w)
    local buttons_h = buttons:getSize().h
    local divider = LineWidget:new{
        background = GRAY_D,
        dimen = Geom:new{ w = L.inner_w, h = math.max(1, Size.line.thin) },
    }
    local divider_h = divider:getSize().h
    -- Chrome below/above the hero: divider, the synopsis pager and the
    -- bottom bar, plus the gaps between the four bands.
    self._chrome_h = buttons_h + divider_h + gap * 3

    local hero
    if L.columns == 2 then
        hero = self:buildColumns(L)
    else
        hero = self:buildStack(L)
    end
    local pager_h = math.max(48, L.inner_h - hero:getSize().h - self._chrome_h)
    self.pager = makePager(L.inner_w, pager_h, self:descriptionText(), self)

    local content = VerticalGroup:new{
        align = "left",
        hero, vgap(gap), divider, vgap(gap), self.pager, vgap(gap), buttons,
    }
    local radius = cardRadius()
    local card = FrameContainer:new{
        padding = L.pad,
        margin = 0,
        bordersize = 0,
        color = BLACK,
        background = WHITE,
        radius = radius,
        content,
    }
    local card_w, card_h = sw - 2 * L.margin, sh - 2 * L.margin
    local shadow_off = math.max(4, math.floor(L.margin / 2))
    local shadow = Sheet:new{
        width = card_w, height = card_h, color = GRAY_9, radius = radius,
    }
    shadow.overlap_offset = { L.margin + shadow_off, L.margin + shadow_off }
    card.overlap_offset = { L.margin, L.margin }
    self[1] = OverlapGroup:new{
        dimen = Geom:new{ w = sw, h = sh },
        allow_mirroring = false,
        FrameContainer:new{
            padding = 0,
            margin = 0,
            bordersize = 0,
            background = WHITE,
            width = sw,
            height = sh,
            VerticalSpan:new{ width = 1 },
        },
        shadow,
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
    if self.progress_bar then
        self.progress_bar.fraction = (Core.progressPercent(self:progressBook()) or 0) / 100
    end
    if self.progress_widget and self.progress_widget.setText then
        self.progress_widget:setText(progressText(self:progressBook()))
        UIManager:setDirty(self, function() return "ui", self.dimen end)
    end
end

function Details:setRating(rating)
    self.rating = Core.clampRating(rating)
    if self.star_row then self.star_row:setRating(self.rating or 0) end
    UIManager:setDirty(self, function() return "ui", self.dimen end)
end

--- The cover's dominant accent colour (a Blitbuffer colour), or nil on
-- monochrome screens, without a cover, or when sampling fails. Memoised.
function Details:coverAccent()
    -- NOTE: _accent may hold a Blitbuffer colour, and a colour must never
    -- be compared with == / ~= (its __eq indexes the other operand and
    -- raises on nil) -- hence the separate _accent_done flag.
    if self._accent_done then return self._accent or nil end
    self._accent_done = true
    self._accent = false
    local t = theme()
    if not (t and t.color_enabled and Theme) then return nil end
    if not (self.covers and self.cover_cache and self.book) then return nil end
    local ok_c, Covers = pcall(require, "librarycovers")
    local ok_t, Tiles = pcall(require, "librarytile")
    if not (ok_c and ok_t and Covers.sampleAccent and Tiles.getCover) then return nil end
    local ok_b, bb = pcall(Tiles.getCover, self.cover_cache, self.covers, self.book, 48, 72)
    if not ok_b or not bb then return nil end
    local ok_a, hex = pcall(Covers.sampleAccent, bb, self.book.path)
    if not ok_a or type(hex) ~= "string" then return nil end
    local ok, c = pcall(Theme.color, hex)
    if ok and not rawequal(c, nil) then
        self._accent = c
        return c
    end
    return nil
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
    local Tiles = require("librarytile")
    local ok, bb = pcall(Tiles.getCover, self.cover_cache, self.covers, self.book, w, h)
    if not ok or not bb or not bb.copy then return nil end
    local copied, copy = pcall(function() return bb:copy() end)
    if copied and copy then return copy end
    return nil
end

function Details:buildCover(w, h)
    w, h = math.max(1, w), math.max(1, h)
    local depth = Size.padding.small
    if w <= depth * 3 or h <= depth * 3 then
        return self:buildCoverFrame(w, h)
    end
    local inner = self:buildCoverFrame(w - depth, h - depth)
    local shadow = Sheet:new{
        width = w - depth, height = h - depth, color = GRAY_9, radius = 6,
    }
    shadow.overlap_offset = { depth, depth }
    inner.overlap_offset = { 0, 0 }
    return OverlapGroup:new{
        dimen = Geom:new{ w = w, h = h },
        allow_mirroring = false,
        shadow,
        inner,
    }
end

function Details:buildCoverFrame(w, h)
    w, h = math.max(1, w), math.max(1, h)
    local b = Size.border.thin
    local copy = self:takeCover(math.max(1, w - 2 * b), math.max(1, h - 2 * b))
    if copy then
        return FrameContainer:new{
            padding = 0,
            margin = 0,
            bordersize = b,
            color = GRAY_7,
            background = WHITE,
            radius = 6,
            ImageWidget:new{
                image = copy,
                width = math.max(1, w - 2 * b),
                height = math.max(1, h - 2 * b),
                image_disposable = true,
            },
        }
    end
    local pad = Size.padding.default
    local inner_w = math.max(1, w - 2 * pad - 2 * b)
    local inner_h = math.max(1, h - 2 * pad - 2 * b)
    local title = self.info.title
    if type(title) ~= "string" or title == "" then title = _("Book") end
    return FrameContainer:new{
        padding = pad,
        margin = 0,
        bordersize = b,
        color = GRAY_7,
        background = WHITE,
        radius = 6,
        width = w,
        height = h,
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
                bgcolor = WHITE,
                height_overflow_show_ellipsis = true,
            },
        },
    }
end

function Details:buildProgress(width)
    width = math.max(1, width)
    local widget = TextWidget:new{
        text = progressText(self:progressBook()),
        face = face("cfont", 16),
        bold = true,
        fgcolor = BLACK,
        max_width = width,
    }
    self.progress_widget = widget
    local bar = ProgressBar:new{
        width = width,
        height = 8,
        fraction = (Core.progressPercent(self:progressBook()) or 0) / 100,
        fill = self:coverAccent() or accentColor(GRAY_3),
        track = themed(theme() and theme().soft_surface, GRAY_D),
    }
    self.progress_bar = bar
    return VerticalGroup:new{ align = "left", bar, vgap(4), widget }
end

function Details:buildContinue(width)
    local id = Core.detailsOpenAction(self.book)
    return Pill:new{
        text = OPEN_LABEL[id],
        width = math.max(1, width),
        size = 22,
        bold = true,
        fill = self:coverAccent() or accentColor(BLACK),
        fg = WHITE,
        on_tap = function()
            if self.on_continue then self.on_continue() end
        end,
    }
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
    for i, item in ipairs(items) do
        local chip = Chip:new{
            kind = item.kind,
            name = item.name,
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
    for r, idxs in ipairs(packed) do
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
            link = plainName(name, 18, true, math.max(1, max_w - 16))
        else
            link = Link:new{
                text = name,
                italic = true,
                size = 18,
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
                face = face("cfont", 18),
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
    if self.info.series_link == false then return plainName(line, 16, false, max_w) end
    return Link:new{
        text = line,
        size = 16,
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
        face = face("cfont", 22),
        bold = true,
        width = math.max(1, max_w),
        fgcolor = BLACK,
        bgcolor = WHITE,
        alignment = "left",
    }
end

--- The interactive star row, wired to the plugin's rating save.
function Details:buildStars(_max_w)
    local row = StarRow:new{
        rating = self.rating or 0,
        on_rate = function(rating)
            self.rating = Core.clampRating(rating)
            if self.on_rating then self.on_rating(rating) end
        end,
    }
    self.star_row = row
    return row
end

--- Compact metadata pills: one line ("EPUB \u{00B7} 312 pages \u{00B7} 420 KB")
-- in a soft rounded pill, plus the relative last-read line under it.
-- Never a raw filesystem path.
function Details:buildPills(max_w)
    local line = self.info.compact_line or Core.compactFactsLine(self.book)
    local last = self.info.last_read_label or Core.lastReadLabel(self.book and self.book.last_opened)
    if not line and not last then return nil end
    local col = VerticalGroup:new{ align = "left" }
    if line then
        local label = TextWidget:new{
            text = line,
            face = face("cfont", 15),
            fgcolor = BLACK,
            max_width = math.max(24, max_w - 2 * Size.padding.default),
        }
        local pad_x, pad_y = Size.padding.default, Size.padding.small
        table.insert(col, FrameContainer:new{
            padding = 0,
            padding_left = pad_x,
            padding_right = pad_x,
            padding_top = pad_y,
            padding_bottom = pad_y,
            bordersize = 0,
            background = themed(theme() and theme().soft_surface, Blitbuffer.COLOR_GRAY_E or WHITE),
            radius = math.floor((label:getSize().h + 2 * pad_y) / 2),
            label,
        })
    end
    if last then
        if #col > 0 then table.insert(col, vgap(Size.padding.small)) end
        table.insert(col, TextWidget:new{
            text = last,
            face = face("cfont", 15),
            fgcolor = GRAY_3,
            max_width = math.max(1, max_w),
        })
    end
    if #col == 0 then return nil end
    return col
end

function Details:buildHeader(max_w)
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
    table.insert(col, vgap(Size.padding.small))
    table.insert(col, self:buildStars(max_w))
    local pills = self:buildPills(max_w)
    if pills then
        table.insert(col, vgap(Size.padding.default))
        table.insert(col, pills)
    else
        local facts = self:buildFacts(max_w, true) -- hero fallback: no raw path
        if facts then
            table.insert(col, vgap(Size.padding.default))
            table.insert(col, facts)
        end
    end
    local chips = self:buildChips(max_w, 220)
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

--- Other formats and folders of this book. Each row opens that file.
function Details:buildCopies(max_w)
    local copies = self.info and self.info.copies
    if type(copies) ~= "table" or #copies == 0 then return nil end
    local col = VerticalGroup:new{ align = "left" }
    table.insert(col, TextWidget:new{
        text = _("Other copies"),
        face = face("cfont", 15),
        fgcolor = BLACK,
        max_width = math.max(1, max_w),
    })
    for _, c in ipairs(copies) do
        if type(c) == "table" and type(c.path) == "string" and c.path ~= "" then
            local path = c.path
            table.insert(col, vgap(Size.padding.small))
            table.insert(col, Link:new{
                text = type(c.label) == "string" and c.label ~= "" and c.label or path,
                size = 15,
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

--- Pages, last read, file size and path. Title, author, series and the
-- progress line are already on the card. Read-only: nothing here is edited.
function Details:buildFacts(max_w, skip_path)
    local facts = self.info.facts
    if type(facts) ~= "table" or #facts == 0 then return nil end
    local col = VerticalGroup:new{ align = "left" }
    local f = face("cfont", 15)
    for _i, fact in ipairs(facts) do
        if type(fact) == "table" and not FACT_SKIP[fact.id]
                and not (skip_path and fact.id == "path")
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

function Details:descriptionText()
    local text = self.info.description
    if type(text) ~= "string" or text == "" then return _("No description") end
    return text
end

--- Hero, two columns. Left: cover, progress bar, Continue. Right: title,
-- authors, series, stars, pills, chips. The synopsis sits below the
-- divider at full width (built in init), so the hero is sized to leave
-- it real room instead of a void in the middle of the right column.
function Details:buildColumns(L)
    local gap = L.gap
    local cover_w = L.cover_w
    local probe_progress = self:buildProgress(cover_w)
    local probe_button = self:buildContinue(cover_w)
    local fixed = probe_progress:getSize().h + probe_button:getSize().h + gap * 2
    -- Leave at least 120px for the synopsis under the divider.
    local budget = math.max(100, L.inner_h - (self._chrome_h or 0) - fixed - 120)
    local cover_h = math.min(L.cover_h, budget)
    -- The probes were built at cover_w; reuse them (same width).
    local left = VerticalGroup:new{
        align = "left",
        self:buildCover(cover_w, cover_h),
        vgap(gap),
        probe_progress,
        vgap(gap),
        probe_button,
    }
    local header = self:buildHeader(L.text_w)
    return HorizontalGroup:new{ align = "top", left, hgap(gap), header }
end

--- Narrow or short screens: cover, progress, Continue, then the header
-- down the page. The synopsis follows below the divider (built in init).
function Details:buildStack(L)
    local gap = L.gap
    local width = L.inner_w
    local cover = self:buildCover(L.cover_w, L.cover_h)
    local progress = self:buildProgress(width)
    local button = self:buildContinue(width)
    local header = self:buildHeader(width)
    return VerticalGroup:new{
        align = "left",
        cover,
        vgap(gap),
        progress,
        vgap(gap),
        button,
        vgap(gap),
        header,
    }
end

function Details:buildBottom(width)
    local gap = Size.padding.small
    local n = 3
    local bw = math.max(1, math.floor((width - (n - 1) * gap) / n))
    local status_id = Core.detailsStatusAction(self.book)
    local status = Pill:new{
        text = STATUS_LABEL[status_id],
        width = bw,
        on_tap = function()
            if self.on_status then self.on_status() end
        end,
    }
    self.status_button = status
    local more = Pill:new{
        text = _("More"),
        width = bw,
        on_tap = function()
            if self.on_more then self.on_more() end
        end,
    }
    local close = Pill:new{
        text = _("Close"),
        width = bw,
        on_tap = function()
            if self.on_close then self.on_close() else UIManager:close(self) end
        end,
    }
    local row = HorizontalGroup:new{ align = "center", status, hgap(gap), more, hgap(gap), close }
    if not self.on_want then return row end
    local want = Pill:new{
        text = self:wantText(),
        width = math.max(1, width),
        on_tap = function()
            if self.on_want then self.on_want() end
        end,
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

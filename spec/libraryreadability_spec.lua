-- Readability: one tap in the simple reader menu applies a preset to the
-- open book (darker, bolder, roomier text); tapping again puts back exactly
-- what the book had, saved per book.
local R = require("libraryreadability")

local function stub()
    return setmetatable({}, {
        __index = function() return stub() end,
        __call = function() return stub() end,
    })
end

local function cls()
    local base = {}
    base.__index = base
    function base:extend(o) o = o or {}; o.__index = o; return setmetatable(o, self) end
    function base:new(o) o = o or {}; return setmetatable(o, self) end
    return base
end

local refresh_rate, shown
local function mainLib()
    refresh_rate, shown = 12, {}
    local old_require = require
    local real = { librarycore = true, libraryindex = true, libraryreadermenu = true, libraryreadability = true,
        string = true, table = true, math = true }
    local extra = {
        ["ui/uimanager"] = {
            show = function(_, w) shown[#shown + 1] = w end,
            close = function() end, nextTick = function(_, f) f() end,
            getRefreshRate = function() return refresh_rate, refresh_rate end,
            setRefreshRate = function(_, r) refresh_rate = r end,
        },
        ["ui/widget/container/widgetcontainer"] = cls(),
        ["ui/widget/infomessage"] = { new = function(_, o) return o end },
        ["ui/event"] = { new = function(_, name, ...) return { name = name, args = { ... } } end },
        ["device"] = { hasFrontlight = function() return true end, isTouchDevice = function() return true end,
            screen = stub() },
    }
    _G.require = function(name)
        if extra[name] ~= nil then return extra[name] end
        if real[name] then return old_require(name) end
        if name == "gettext" then return function(s) return s end end
        if name == "ffi/util" then return { template = function(s) return s end } end
        return stub()
    end
    local ok, mod = pcall(dofile, "library.koplugin/main.lua")
    _G.require = old_require
    if not ok then error(mod, 0) end
    return mod
end

-- A reflowable book whose modules react to KOReader's events like the real ones.
local function fakeBook(log, opts)
    opts = opts or {}
    local c = {
        font_gamma = 15, font_base_weight = 0, line_spacing = 100,
        h_page_margins = { 10, 10 }, t_page_margin = 15, b_page_margin = 15, sync_t_b_page_margins = 0,
    }
    for k, v in pairs(opts.config or {}) do c[k] = v end
    local saved = {}
    local doc = { file = "/books/Emma.epub", configurable = c,
        setTextHyphenation = function(_, on) log[#log + 1] = "hyph " .. tostring(on) end }
    local ui = { document = doc, rolling = {}, font = {}, typeset = {}, typography = { hyphenation = opts.hyph or false },
        doc_settings = {
            readSetting = function(_, k) return saved[k] end,
            saveSetting = function(_, k, v) saved[k] = v end,
            delSetting = function(_, k) saved[k] = nil end,
        } }
    local handlers = {
        SetFontGamma = function(v) c.font_gamma = v end,
        SetFontBaseWeight = function(v) c.font_base_weight = v end,
        SetLineSpace = function(v) c.line_spacing = v end,
    }
    function ui:handleEvent(ev)
        local a = ev.args[1]
        local s = ev.name
        if type(a) == "table" then s = s .. " " .. table.concat(a, ",") elseif a ~= nil then s = s .. " " .. tostring(a) end
        log[#log + 1] = s
        if handlers[ev.name] then handlers[ev.name](a) end
    end
    return ui, saved
end

local function plugin(Library, ui)
    return setmetatable({ settings = { simple_reader_menu = true }, ui = ui }, { __index = Library })
end

describe("Readability: the preset", function()
    local base = { font_gamma = 15, font_base_weight = 0, line_spacing = 100, h_page_margins = { 10, 10 },
        t_page_margin = 15, b_page_margin = 15, sync_t_b_page_margins = 0, hyphenation = false, full_refresh_count = 12 }
    it("darker, +1 weight, 115 % lines, wider margins, hyphenation, refresh every 6 pages", function()
        same(R.target(base), { font_gamma = 30, font_base_weight = 1, line_spacing = 115, h_page_margins = { 15, 15 },
            t_page_margin = 15, b_page_margin = 15, sync_t_b_page_margins = 0, hyphenation = true, full_refresh_count = 6 })
    end)
    it("never makes a setting weaker than you had it", function()
        local t = R.target({ font_gamma = 43, font_base_weight = 1.5, line_spacing = 130, h_page_margins = { 30, 20 },
            t_page_margin = 50, b_page_margin = 20, hyphenation = true, full_refresh_count = 1 })
        same(t, { font_gamma = 43, font_base_weight = 1.5, line_spacing = 130, h_page_margins = { 30, 20 },
            t_page_margin = 50, b_page_margin = 20, hyphenation = true, full_refresh_count = 1 })
    end)
    it("turns 'never' full refresh into every 6 pages", function()
        eq(R.target({ full_refresh_count = 0 }).full_refresh_count, 6)
        eq(R.target({ full_refresh_count = 6 }).full_refresh_count, 6)
    end)
    it("leaves out settings the reader does not have", function()
        same(R.target({ line_spacing = 100 }), { line_spacing = 115 })
    end)
    it("turns top/bottom sync off only when the margins end up different", function()
        eq(R.target({ t_page_margin = 10, b_page_margin = 10, sync_t_b_page_margins = 1 }).sync_t_b_page_margins, 1)
        eq(R.target({ t_page_margin = 30, b_page_margin = 10, sync_t_b_page_margins = 1 }).sync_t_b_page_margins, 0)
    end)
    it("apply remembers only what it changes; nothing to do when already there", function()
        local ch, st = R.apply(base)
        same(ch, { font_gamma = 30, font_base_weight = 1, line_spacing = 115, h_page_margins = { 15, 15 },
            hyphenation = true, full_refresh_count = 6 })
        same(st.prev, { font_gamma = 15, font_base_weight = 0, line_spacing = 100, h_page_margins = { 10, 10 },
            hyphenation = false, full_refresh_count = 12 })
        eq(R.isOn(st), true)
        eq(R.apply(R.target(base)), nil)
        eq(R.isOn(nil), false)
        eq(R.isOn({ prev = {} }), false)
    end)
    it("undo puts back the old values, but keeps a setting you changed since", function()
        local _, st = R.apply(base)
        local now = R.target(base)
        same(R.restore(st, now), st.prev, "untouched: exactly the old values")
        now.line_spacing = 125
        local back = R.restore(st, now)
        eq(back.line_spacing, nil, "your own later change stays")
        eq(back.font_gamma, 15)
        eq(back.hyphenation, false, "false is put back too")
        same(R.restore(nil, now), {})
    end)
end)

describe("Readability: in the reader", function()
    it("is a button in the simple reader menu for reflowable books only", function()
        local Library = mainLib()
        local ui = fakeBook({})
        local ids = {}
        for _, a in ipairs(plugin(Library, ui):simpleMenuActions()) do ids[#ids + 1] = a.id end
        eq(table.concat(ids, ","), "library,goto,readability,light,details")
        ui.rolling = nil -- a PDF
        ids = {}
        for _, a in ipairs(plugin(Library, ui):simpleMenuActions()) do ids[#ids + 1] = a.id end
        eq(table.concat(ids, ","), "library,goto,light,details")
    end)
    it("one tap applies the preset with KOReader's events, batched into one re-layout", function()
        local Library = mainLib()
        local log = {}
        local ui, saved = fakeBook(log)
        local self = plugin(Library, ui)
        self:toggleReadability()
        eq(table.concat(log, ";"), "BatchedUpdate;SetFontGamma 30;SetFontBaseWeight 1;SetLineSpace 115;"
            .. "SetPageHorizMargins 15,15;SetPageTopAndBottomMargin 15,15;hyph true;UpdatePos;BatchedUpdateDone")
        local c = ui.document.configurable
        same(c.h_page_margins, { 15, 15 }, "saved with the book like the bottom menu does")
        eq(ui.typography.hyphenation, true)
        eq(refresh_rate, 6)
        assert(saved.library_readability, "remembered per book")
        eq(self:readabilityIsOn(), true)
        local a
        for _, x in ipairs(self:simpleMenuActions()) do if x.id == "readability" then a = x end end
        eq(a.on(), true, "button shows the Undo state")
        eq(a.label_on, "Undo")
    end)
    it("tapping again restores exactly the previous values", function()
        local Library = mainLib()
        local log = {}
        local ui, saved = fakeBook(log, { config = { line_spacing = 105, h_page_margins = { 5, 10 } }, hyph = false })
        local self = plugin(Library, ui)
        local before = self:readabilitySnapshot()
        self:toggleReadability()
        assert(not R.equal(self:readabilitySnapshot(), before), "changed")
        self:toggleReadability()
        same(self:readabilitySnapshot(), before)
        eq(saved.library_readability, nil, "nothing left to undo")
        eq(self:readabilityIsOn(), false)
        eq(refresh_rate, 12)
    end)
    it("a book that already reads that way changes nothing", function()
        local Library = mainLib()
        local log = {}
        local ui, saved = fakeBook(log, { config = { font_gamma = 36, font_base_weight = 1, line_spacing = 120,
            h_page_margins = { 20, 20 } }, hyph = true })
        local self = plugin(Library, ui)
        refresh_rate = 6
        self:toggleReadability()
        eq(#log, 0)
        eq(saved.library_readability, nil)
        eq(shown[#shown].text, "This book already reads that way.")
    end)
end)

describe("Readability: panel layout with nine buttons", function()
    it("nine buttons sit in two rows of five; landscape keeps one row", function()
        local RM = require("libraryreadermenu")
        same(RM.items({ toc = true, search = true, config = true, readability = true, light = true, bookmark = true }),
            { "library", "toc", "goto", "search", "font", "readability", "light", "bookmark", "details" })
        local L = RM.layout(1264, 1680, 9)
        eq(L.cols, 5); eq(L.rows, 2)
        assert(L.bottom < 1680 / 2, "still in the top half")
        eq(RM.layout(1680, 1264, 9).rows, 1)
    end)
end)

describe("Readability: multi-profile reading presets", function()
    local bounds = { fl_min = 0, fl_max = 24 }
    local full = {
        font_gamma = 15, font_base_weight = 0, line_spacing = 100,
        h_page_margins = { 10, 10 }, t_page_margin = 15, b_page_margin = 15,
        sync_t_b_page_margins = 0, hyphenation = false, full_refresh_count = 12,
        frontlight_intensity = 12, frontlight_warmth = 40, night_mode = false,
    }

    it("computes Daylight Crisp, Bedtime Warm and Comic / Manga targets", function()
        local day = R.profileTarget("daylight", full, nil, bounds)
        eq(day.font_gamma, 30)
        eq(day.font_base_weight, 1)
        eq(day.line_spacing, 115)
        eq(day.full_refresh_count, 6)
        eq(day.frontlight_intensity, 8)
        eq(day.frontlight_warmth, 15)
        eq(day.night_mode, false)

        local bed = R.profileTarget("bedtime", full, nil, bounds)
        eq(bed.font_gamma, 24)
        eq(bed.font_base_weight, 0.5)
        eq(bed.line_spacing, 120)
        same(bed.h_page_margins, { 18, 18 })
        eq(bed.full_refresh_count, 12)
        eq(bed.frontlight_intensity, 4)
        eq(bed.frontlight_warmth, 80)
        eq(bed.night_mode, true)

        local comic = R.profileTarget("comic", full, nil, bounds)
        eq(comic.full_refresh_count, 1)
        eq(comic.frontlight_intensity, 16)
        eq(comic.frontlight_warmth, 10)
        eq(comic.night_mode, false)
        same(comic.h_page_margins, { 5, 5 })
        eq(comic.hyphenation, false)
    end)

    it("works cleanly on fixed-layout PDF/comic snapshots with no typography keys", function()
        local pdf = { full_refresh_count = 12, frontlight_intensity = 10, frontlight_warmth = 50, night_mode = true }
        local ch, st = R.applyProfile("comic", pdf, nil, bounds)
        same(ch, { full_refresh_count = 1, frontlight_intensity = 16, frontlight_warmth = 10, night_mode = false })
        eq(R.activeProfile(st), "comic")
        local now = R.profileTarget("comic", pdf, nil, bounds)
        same(R.restoreProfile(st, now), pdf)
    end)

    it("switching presets preserves original pre-preset values for Undo and respects manual edits", function()
        local ch1, st1 = R.applyProfile("bedtime", full, nil, bounds)
        assert(ch1 and st1)
        eq(R.activeProfile(st1), "bedtime")
        local after_bed = R.profileTarget("bedtime", full, nil, bounds)

        local ch2, st2 = R.applyProfile("daylight", after_bed, nil, bounds, st1)
        assert(ch2 and st2)
        eq(R.activeProfile(st2), "daylight")
        eq(ch2.night_mode, false, "night mode switched off")
        eq(st2.prev.font_gamma, 15, "original font_gamma preserved across preset switch")
        eq(st2.prev.frontlight_warmth, 40, "original warmth preserved")

        local after_day = R.profileTarget("daylight", after_bed, nil, bounds)
        after_day.frontlight_intensity = 20 -- manual user override
        local back = R.restoreProfile(st2, after_day)
        eq(back.font_gamma, 15)
        eq(back.frontlight_warmth, 40)
        eq(back.frontlight_intensity, nil, "manual user override kept")
        eq(back.night_mode, nil, "night_mode is already back to original false, no redundant toggle")
    end)

    it("captures and applies a Custom preset with clamping", function()
        eq(R.profileTarget("custom", full, nil, bounds), nil, "unsaved custom returns nil")
        local snap = R.captureCustom({ font_gamma = 28, frontlight_intensity = 30, frontlight_warmth = 120, extra_ignored = 99 })
        eq(snap.extra_ignored, nil)
        local t = R.profileTarget("custom", full, snap, bounds)
        eq(t.font_gamma, 28)
        eq(t.frontlight_intensity, 24, "clamped to fl_max")
        eq(t.frontlight_warmth, 100, "clamped to 100")
    end)

    it("classifies activeProfile for classic readability vs named profiles", function()
        eq(R.activeProfile(nil), nil)
        local _, classic = R.apply(full)
        eq(R.activeProfile(classic), "readability")
    end)
end)

describe("Readability: multi-profile integration in the reader", function()
    local function fullMainLib()
        local power_state = { intensity = 12, warmth = 40, on = true, fl_min = 0, fl_max = 24 }
        local night = false
        local ui_events = {}
        local dialog_shown
        local powerd = {
            fl_min = 0, fl_max = 24,
            frontlightIntensity = function() return power_state.on and power_state.intensity or 0 end,
            frontlightWarmth = function() return power_state.warmth end,
            setIntensity = function(_, v) power_state.intensity = v end,
            setWarmth = function(_, v) power_state.warmth = v end,
            isFrontlightOff = function() return not power_state.on end,
            turnOnFrontlight = function() power_state.on = true end,
            turnOffFrontlight = function() power_state.on = false end,
            updateResumeFrontlightState = function() end,
        }
        refresh_rate, shown = 12, {}
        local old_require = require
        local old_gs = _G.G_reader_settings
        _G.G_reader_settings = {
            isTrue = function(_, k) return k == "night_mode" and night end,
            saveSetting = function() end,
        }
        local real = { librarycore = true, libraryindex = true, libraryreadermenu = true, libraryreadability = true,
            string = true, table = true, math = true }
        local extra = {
            ["ui/uimanager"] = {
                show = function(_, w) shown[#shown + 1] = w end,
                close = function() end, nextTick = function(_, f) f() end,
                getRefreshRate = function() return refresh_rate, refresh_rate end,
                setRefreshRate = function(_, r) refresh_rate = r end,
            },
            ["ui/widget/container/widgetcontainer"] = cls(),
            ["ui/widget/infomessage"] = { new = function(_, o) return o end },
            ["ui/widget/buttondialog"] = { new = function(_, o) dialog_shown = o; return o end },
            ["ui/event"] = { new = function(_, name, ...) return { name = name, args = { ... } } end },
            ["device"] = {
                hasFrontlight = function() return true end,
                hasNaturalLight = function() return true end,
                isTouchDevice = function() return true end,
                getPowerDevice = function() return powerd end,
                screen = stub(),
            },
        }
        _G.require = function(name)
            if extra[name] ~= nil then return extra[name] end
            if real[name] then return old_require(name) end
            if name == "gettext" then return function(s) return s end end
            if name == "ffi/util" then
                return { template = function(s, a) return (s:gsub("%%1", tostring(a))) end }
            end
            return stub()
        end
        local ok, mod = pcall(dofile, "library.koplugin/main.lua")
        _G.require = old_require
        if not ok then
            _G.G_reader_settings = old_gs
            error(mod, 0)
        end
        return mod, power_state, function() return night end, function(v) night = v end,
            function() return dialog_shown end, function() _G.G_reader_settings = old_gs end, ui_events
    end

    it("applies Bedtime Warm, switches to Daylight Crisp, and restores original values", function()
        local Library, pstate, getNight, setNight, getDialog, cleanup = fullMainLib()
        local log = {}
        local ui, saved = fakeBook(log)
        local self = plugin(Library, ui)
        self.sendUIEvent = function(_, ev)
            log[#log + 1] = "ui:" .. ev.name
            if ev.name == "ToggleNightMode" then setNight(not getNight()) end
        end

        eq(self:applyReadingPreset("bedtime"), true)
        eq(pstate.intensity, 4)
        eq(pstate.warmth, 80)
        eq(getNight(), true)
        eq(ui.document.configurable.font_gamma, 24)
        eq(saved.library_readability.profile, "bedtime")

        -- Dialog marks Bedtime Warm as active and offers Restore
        self:showReadingPresetsDialog()
        local dlg = getDialog()
        assert(dlg and dlg.title == "Reading presets", "dialog opened")
        local has_check, has_restore = false, false
        for _, row in ipairs(dlg.buttons) do
            if row[1].text:find("✓ Bedtime Warm", 1, true) then has_check = true end
            if row[1].text == "Restore original settings" then has_restore = true end
        end
        eq(has_check, true)
        eq(has_restore, true)

        -- Switch directly to Daylight Crisp
        eq(self:applyReadingPreset("daylight"), true)
        eq(pstate.intensity, 8)
        eq(pstate.warmth, 15)
        eq(getNight(), false)
        eq(refresh_rate, 6)
        eq(saved.library_readability.profile, "daylight")

        -- Restore original settings (or tap Undo on Readability)
        eq(self:restoreReadingPreset(), true)
        eq(pstate.intensity, 12)
        eq(pstate.warmth, 40)
        eq(getNight(), false)
        eq(refresh_rate, 12)
        eq(ui.document.configurable.font_gamma, 15)
        eq(saved.library_readability, nil)
        cleanup()
    end)

    it("applies Comic / Manga on a fixed-layout PDF without touching typography", function()
        local Library, pstate, getNight, setNight, _, cleanup = fullMainLib()
        local log = {}
        local ui, saved = fakeBook(log)
        ui.rolling = nil -- fixed-layout PDF/CBZ
        local self = plugin(Library, ui)
        self.sendUIEvent = function(_, ev)
            if ev.name == "ToggleNightMode" then setNight(not getNight()) end
        end
        eq(self:applyReadingPreset("comic"), true)
        eq(#log, 0, "no BatchedUpdate or typography events on fixed-layout doc")
        eq(refresh_rate, 1)
        eq(pstate.intensity, 16)
        eq(pstate.warmth, 10)
        eq(saved.library_readability.profile, "comic")
        cleanup()
    end)

    it("saves current settings as Custom and exposes hold on the Readability tile", function()
        local Library, pstate, _, _, getDialog, cleanup = fullMainLib()
        local ui = fakeBook({})
        local self = plugin(Library, ui)
        pstate.intensity = 18
        pstate.warmth = 65
        eq(self:saveCustomReadingPreset(), true)
        eq(self.settings.custom_reading_preset.frontlight_intensity, 18)
        eq(self.settings.custom_reading_preset.frontlight_warmth, 65)

        local read_tile
        for _, a in ipairs(self:simpleMenuActions()) do
            if a.id == "readability" then read_tile = a end
        end
        assert(read_tile and type(read_tile.hold) == "function", "readability tile has hold callback")
        read_tile.hold()
        local dlg = getDialog()
        assert(dlg and dlg.title == "Reading presets", "hold opens Reading presets dialog")
        local has_custom = false
        for _, row in ipairs(dlg.buttons) do
            if row[1].text:find("Custom", 1, true) then has_custom = true end
        end
        eq(has_custom, true, "saved Custom preset listed in dialog")
        cleanup()
    end)
end)

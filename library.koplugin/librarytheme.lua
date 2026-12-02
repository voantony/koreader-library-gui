--[[--
Colorsoft / Kaleido 3 theme engine (v0.9.0, PR 1).

Pure-Lua core: palettes, settings resolution, cover vivid boost maths and
dominant-accent sampling. Nothing at the top of this file imports KOReader,
so spec/librarytheme_spec.lua can load it under plain LuaJIT. The KOReader
glue (Blitbuffer colours, per-pixel boost, Theme.current) lazily requires
what it needs inside the functions and is pcall-guarded, so headless loads
never break.

Settings (in the `library_plugin` table):
    theme_mode    "auto" (default) | "color" | "mono"
    theme_palette "colorsoft" (default) | "forest" | "terracotta"
                  | "ocean" | "mono"
    cover_vivid   "auto" (default) | "off" | "subtle" | "vivid"

"auto" enables colour accents only on a colour screen; a B&W screen, night
mode, theme_mode == "mono" or the mono palette always resolve to the exact
grayscale tokens the plugin used before v0.9.0, so monochrome rendering is
unchanged.
--]]

local Theme = {}

Theme.MODES = { auto = true, color = true, mono = true }
Theme.VIVID_PROFILES = { off = true, subtle = true, vivid = true }

-- Boost curves per profile. "off" (and nil) is the identity.
Theme.BOOST = {
    subtle = { saturation = 1.18, contrast = 1.06, gamma = 0.96 },
    vivid  = { saturation = 1.32, contrast = 1.12, gamma = 0.93 },
}

-- A pixel whose channels differ by less than this is near-neutral gray:
-- the boost leaves it alone, so B&W covers gain no colour cast.
Theme.NEUTRAL_SPREAD = 12

----------------------------------------------------------------------------
-- Palettes (hex strings; tuned for Kaleido 3: muted jewel tones, no harsh
-- primaries that ghost on e-ink)
----------------------------------------------------------------------------

local function palette(accent, secondary, ring3, read, new, soft, track)
    return {
        accent = accent,
        secondary = secondary,
        ring3 = ring3,
        read_badge = read,
        new_badge = new,
        soft_surface = soft,
        bar_track = track,
        warmth = "#B86B2E", -- warm amber, shared by every colour palette
    }
end

Theme.PALETTES = {
    colorsoft = palette("#1F5F6B", "#B86B2E", "#A84452", "#2B6E4F", "#B86B2E", "#EDF4F5", "#C9DBDD"),
    forest    = palette("#2F5D3A", "#8A6D2F", "#7A4A5E", "#2F5D3A", "#8A6D2F", "#EAF2EA", "#CBDCCB"),
    terracotta = palette("#9C4A2F", "#2F5F6B", "#7A3A56", "#4F6E2B", "#9C4A2F", "#F7EDE7", "#E3CFC2"),
    ocean     = palette("#24507A", "#2E7D74", "#6B4A7A", "#2B6E4F", "#2E7D74", "#EAF0F7", "#C6D4E6"),
    -- Exact current grayscale tokens (as hex equivalents of the Blitbuffer
    -- grays the views used before v0.9.0). Views keep using the original
    -- Blitbuffer constants whenever the resolved theme is monochrome, so
    -- these values are documentation/fallback, never a rendering change.
    mono = {
        accent = "#333333",       -- COLOR_GRAY_3 (bar fill, selected chip)
        secondary = "#555555",    -- COLOR_GRAY_5
        ring3 = "#222222",        -- COLOR_GRAY_2
        read_badge = "#222222",   -- COLOR_GRAY_2 (inverted pill)
        new_badge = "#FFFFFF",    -- COLOR_WHITE pill
        soft_surface = "#EEEEEE", -- COLOR_GRAY_E
        bar_track = "#DDDDDD",    -- COLOR_GRAY_D
        warmth = "#333333",
    },
}

Theme.DEFAULT_PALETTE = "colorsoft"
Theme.DEFAULT_ACCENT = Theme.PALETTES.colorsoft.accent

----------------------------------------------------------------------------
-- Hex <-> RGB helpers
----------------------------------------------------------------------------

local function clamp255(v)
    v = tonumber(v) or 0
    if v < 0 then return 0 end
    if v > 255 then return 255 end
    return math.floor(v + 0.5)
end
Theme.clamp255 = clamp255

--- "#1F5F6B" (or "1F5F6B") -> r, g, b in 0..255; nil when unparseable.
function Theme.hexToRGB(hex)
    if type(hex) ~= "string" then return nil end
    local h = hex:gsub("^#", "")
    if #h == 3 then h = h:sub(1, 1) .. h:sub(1, 1) .. h:sub(2, 2) .. h:sub(2, 2) .. h:sub(3, 3) .. h:sub(3, 3) end
    if #h ~= 6 or h:find("[^%x]") then return nil end
    return tonumber(h:sub(1, 2), 16), tonumber(h:sub(3, 4), 16), tonumber(h:sub(5, 6), 16)
end

--- r, g, b in 0..255 -> "#RRGGBB" (clamped, rounded).
function Theme.rgbToHex(r, g, b)
    return string.format("#%02X%02X%02X", clamp255(r), clamp255(g), clamp255(b))
end

--- Normalised "#RRGGBB" for a hex string, or nil.
function Theme.normalizeHex(hex)
    local r, g, b = Theme.hexToRGB(hex)
    if not r then return nil end
    return Theme.rgbToHex(r, g, b)
end

--- Relative-ish luminance in 0..1 (Rec. 601 luma over gamma-encoded RGB).
function Theme.luminance(r, g, b)
    return (0.299 * (tonumber(r) or 0) + 0.587 * (tonumber(g) or 0) + 0.114 * (tonumber(b) or 0)) / 255
end

----------------------------------------------------------------------------
-- Settings resolution
----------------------------------------------------------------------------

local function settingsTable(settings)
    if type(settings) ~= "table" then return {} end
    if settings.theme_mode == nil and settings.theme_palette == nil and settings.cover_vivid == nil
            and settings.library_only_mode == nil and type(settings.library_plugin) == "table" then
        return settings.library_plugin
    end
    return settings
end

--- Resolve the semantic token table for a settings table.
-- settings: the `library_plugin` table (or a table wrapping it).
-- is_color: the screen can show colour (Screen:isColorScreen()).
-- night_mode: KOReader night mode is on.
-- Colour is enabled only when the screen is colour, night mode is off,
-- library_only_mode is off, theme_mode is not "mono" and the palette is not
-- "mono". Otherwise the mono palette is returned with color_enabled == false.
-- cover_vivid "auto" resolves to "subtle" on a colour screen (not in night
-- mode) and "off" on a B&W screen.
function Theme.resolve(settings, is_color, night_mode)
    local s = settingsTable(settings)
    local minimal = s.library_only_mode == true
    local mode = minimal and "mono" or (Theme.MODES[s.theme_mode] and s.theme_mode or "auto")
    local name = minimal and "mono" or (Theme.PALETTES[s.theme_palette] and s.theme_palette or Theme.DEFAULT_PALETTE)
    local color_screen = is_color and true or false
    local night = night_mode and true or false
    local color_enabled = color_screen and not night and not minimal and mode ~= "mono" and name ~= "mono"
    if not color_enabled then name = "mono" end
    local p = Theme.PALETTES[name]

    local vivid = minimal and "off" or s.cover_vivid
    if not Theme.VIVID_PROFILES[vivid] and vivid ~= "auto" then vivid = "auto" end
    if vivid == "auto" then
        vivid = (color_screen and not night) and "subtle" or "off"
    end

    local tokens = {
        mode = color_enabled and "color" or "mono",
        theme_mode = mode,
        palette = name,
        is_color = color_screen,
        night_mode = night,
        color_enabled = color_enabled,
        cover_vivid = vivid,
        accent = p.accent,
        secondary = p.secondary,
        ring3 = p.ring3,
        read_badge = p.read_badge,
        new_badge = p.new_badge,
        soft_surface = p.soft_surface,
        bar_track = p.bar_track,
        warmth = p.warmth,
        -- Semantic aliases the views paint with.
        bar_fill = p.accent,
        chip_fill = p.accent,
        tab_accent = p.accent,
        toggle_on = p.accent,
        ring_outer = p.accent,
        ring_mid = p.secondary,
        ring_inner = p.ring3,
        ring_arc = p.accent,
    }
    tokens.accent_rgb = { Theme.hexToRGB(p.accent) }
    return tokens
end

----------------------------------------------------------------------------
-- Cover vivid boost (pure maths)
----------------------------------------------------------------------------

--- Boost one pixel. profile: "subtle" | "vivid" | "off" | nil.
-- Saturation around the pixel's luma, then contrast around mid-gray, then
-- a gentle gamma. Near-neutral gray pixels are returned unchanged, so a
-- B&W cover gets zero colour cast. Channels are clamped to 0..255.
function Theme.boostRGB(r, g, b, profile)
    r, g, b = tonumber(r) or 0, tonumber(g) or 0, tonumber(b) or 0
    local curve = Theme.BOOST[profile]
    if not curve then return clamp255(r), clamp255(g), clamp255(b) end
    local hi = math.max(r, g, b)
    local lo = math.min(r, g, b)
    if hi - lo < Theme.NEUTRAL_SPREAD then
        return clamp255(r), clamp255(g), clamp255(b)
    end
    local luma = 0.299 * r + 0.587 * g + 0.114 * b
    local function apply(v)
        v = luma + (v - luma) * curve.saturation
        v = (v / 255 - 0.5) * curve.contrast + 0.5
        if v < 0 then v = 0 end
        if v > 1 then v = 1 end
        v = 255 * (v ^ curve.gamma)
        return clamp255(v)
    end
    return apply(r), apply(g), apply(b)
end

--- Saturation of a pixel as (max - min) / 255, for tests and sampling.
function Theme.chroma(r, g, b)
    return (math.max(r, g, b) - math.min(r, g, b)) / 255
end

----------------------------------------------------------------------------
-- Dominant cover accent
----------------------------------------------------------------------------

local function sampleRGB(sample)
    if type(sample) == "string" then return Theme.hexToRGB(sample) end
    if type(sample) == "number" then
        -- packed 0xRRGGBB
        return math.floor(sample / 65536) % 256, math.floor(sample / 256) % 256, sample % 256
    end
    if type(sample) == "table" or type(sample) == "userdata" then
        local r = sample.r or sample[1]
        local g = sample.g or sample[2]
        local b = sample.b or sample[3]
        if tonumber(r) and tonumber(g) and tonumber(b) then
            return tonumber(r), tonumber(g), tonumber(b)
        end
    end
    return nil
end
Theme.sampleRGB = sampleRGB

--- Pick an accent colour from sampled cover pixels.
-- rgb_samples: a list of samples (see sampleRGB for the accepted shapes).
-- Near-white, near-black and low-chroma samples are ignored. The average
-- of what remains has its luminance clamped to [0.22, 0.44] so it keeps
-- e-ink contrast against both white and the cover itself. When nothing
-- usable remains (a B&W cover, an empty list), fallback_hex is returned
-- (normalised), or the Colorsoft accent when no fallback is given.
function Theme.dominantAccent(rgb_samples, fallback_hex)
    local fallback = Theme.normalizeHex(fallback_hex) or Theme.DEFAULT_ACCENT
    if type(rgb_samples) ~= "table" then return fallback end
    local sr, sg, sb, n = 0, 0, 0, 0
    for _, sample in ipairs(rgb_samples) do
        local r, g, b = sampleRGB(sample)
        if r then
            local lum = Theme.luminance(r, g, b)
            if lum > 0.08 and lum < 0.92 and (math.max(r, g, b) - math.min(r, g, b)) >= 20 then
                sr, sg, sb, n = sr + r, sg + g, sb + b, n + 1
            end
        end
    end
    if n == 0 then return fallback end
    local r, g, b = sr / n, sg / n, sb / n
    local lum = Theme.luminance(r, g, b)
    if lum < 0.22 or lum > 0.44 then
        local target = lum < 0.22 and 0.22 or 0.44
        if lum <= 0.001 then
            r, g, b = target * 255, target * 255, target * 255
        else
            local scale = target / lum
            r, g, b = r * scale, g * scale, b * scale
            -- Scaling can push a channel past 255; pull back uniformly
            -- until it fits (luminance then lands as close as possible).
            local hi = math.max(r, g, b)
            if hi > 255 then
                local f = 255 / hi
                r, g, b = r * f, g * f, b * f
            end
        end
    end
    return Theme.rgbToHex(r, g, b)
end

----------------------------------------------------------------------------
-- KOReader glue (lazy, pcall-guarded; never runs in the pure specs)
----------------------------------------------------------------------------

local blitbuffer
local function bbModule()
    if blitbuffer == nil then
        local ok, mod = pcall(require, "ffi/blitbuffer")
        blitbuffer = (ok and type(mod) == "table") and mod or false
    end
    return blitbuffer or nil
end

--- A Blitbuffer colour for a hex string, or nil outside KOReader.
function Theme.color(hex)
    local r, g, b = Theme.hexToRGB(hex)
    if not r then return nil end
    local BB = bbModule()
    if not BB then return nil end
    -- NOTE: never compare a Blitbuffer colour to nil with == / ~= — the
    -- colour __eq metamethod indexes its argument and raises on nil.
    -- rawequal bypasses the metamethod and is safe.
    if BB.colorFromString then
        local ok, c = pcall(BB.colorFromString, Theme.rgbToHex(r, g, b))
        if ok and not rawequal(c, nil) then return c end
    end
    if BB.ColorRGB32 then
        local ok, c = pcall(BB.ColorRGB32, r, g, b, 0xFF)
        if ok and not rawequal(c, nil) then return c end
    end
    if BB.ColorRGB24 then
        local ok, c = pcall(BB.ColorRGB24, r, g, b)
        if ok and not rawequal(c, nil) then return c end
    end
    return nil
end

--- Theme colour when colour is enabled, else the caller's original
-- Blitbuffer gray — the one line the views use, so monochrome rendering
-- keeps the exact constants it had before v0.9.0.
function Theme.colorOr(tokens, hex, fallback)
    if tokens and tokens.color_enabled and hex then
        return Theme.color(hex) or fallback
    end
    return fallback
end

local function isColor8(BB, color)
    if BB and type(BB.isColor8) == "function" then
        local ok, v = pcall(BB.isColor8, color)
        if ok then return v and true or false end
    end
    return true
end

--- Paint a filled rectangle preserving RGB colour on KOReader Blitbuffers.
-- KOReader's bb:paintRect quantizes to 8-bit grayscale; paintRectRGB32 keeps RGB.
function Theme.paintRect(bb, x, y, w, h, color)
    local BB = bbModule()
    if bb.paintRectRGB32 and not isColor8(BB, color) then
        bb:paintRectRGB32(x, y, w, h, color)
    else
        bb:paintRect(x, y, w, h, color)
    end
end

--- Paint a filled rounded rectangle preserving RGB colour on KOReader Blitbuffers.
function Theme.paintRoundedRect(bb, x, y, w, h, color, r)
    local BB = bbModule()
    if bb.paintRoundedRectRGB32 and not isColor8(BB, color) then
        bb:paintRoundedRectRGB32(x, y, w, h, color, r)
    else
        bb:paintRoundedRect(x, y, w, h, color, r)
    end
end

--- Paint a border preserving RGB colour on KOReader Blitbuffers.
function Theme.paintBorder(bb, x, y, w, h, bw, color, r, anti_alias)
    local BB = bbModule()
    if bb.paintBorderRGB32 and not isColor8(BB, color) then
        bb:paintBorderRGB32(x, y, w, h, bw, color, r, anti_alias)
    else
        bb:paintBorder(x, y, w, h, bw, color, r, anti_alias)
    end
end

--- Read one pixel of a blitbuffer as r, g, b (0..255), or nil.
-- Handles the shapes KOReader and the test fakes return: three values, a
-- table/userdata with r/g/b, or a packed number.
function Theme.pixelRGB(bb, x, y)
    if not bb or type(bb.getPixel) ~= "function" then return nil end
    local res = { pcall(bb.getPixel, bb, x, y) }
    if not res[1] then return nil end
    if res[3] ~= nil and res[4] ~= nil then
        return tonumber(res[2]), tonumber(res[3]), tonumber(res[4])
    end
    local c = res[2]
    if type(c) == "number" then
        if c > 255 then return math.floor(c / 65536) % 256, math.floor(c / 256) % 256, c % 256 end
        return c, c, c
    end
    if type(c) == "table" or type(c) == "userdata" or type(c) == "cdata" then
        -- KOReader colours are ffi cdata with r/g/b fields (and getR()
        -- style methods on some types); test fakes use plain tables.
        local ok, rr = pcall(function() return c.r end)
        local ok2, gg = pcall(function() return c.g end)
        local ok3, bbv = pcall(function() return c.b end)
        if ok and ok2 and ok3 and tonumber(rr) and tonumber(gg) and tonumber(bbv) then
            return tonumber(rr), tonumber(gg), tonumber(bbv)
        end
        local ok4, r4 = pcall(function() return c:getR() end)
        local ok5, g5 = pcall(function() return c:getG() end)
        local ok6, b6 = pcall(function() return c:getB() end)
        if ok4 and ok5 and ok6 and tonumber(r4) and tonumber(g5) and tonumber(b6) then
            return tonumber(r4), tonumber(g5), tonumber(b6)
        end
        if type(c) == "table" then return sampleRGB(c) end
    end
    return nil
end

--- Apply Theme.boostRGB to every pixel of a colour blitbuffer.
-- Returns true when any work was done. A monochrome buffer, an "off"
-- profile, or running outside KOReader is a no-op (false).
function Theme.boostBlitBuffer(bb, profile)
    local curve = Theme.BOOST[profile]
    if not bb or not curve then return false end
    local ok_color, is_color = pcall(function() return bb:isColor() end)
    if not ok_color or not is_color then return false end
    local ok_w, w = pcall(function() return bb:getWidth() end)
    local ok_h, h = pcall(function() return bb:getHeight() end)
    if not ok_w or not ok_h or not tonumber(w) or not tonumber(h) then return false end
    w, h = math.floor(w), math.floor(h)
    if w < 1 or h < 1 then return false end
    if type(bb.setPixel) ~= "function" and type(bb.setPixelClamped) ~= "function" then return false end

    -- Fast zero-pcall path for real KOReader FFI blitbuffers (100x faster on Kindle ARM).
    local BB = bbModule()
    if BB and BB.ColorRGB32 and type(bb.getPixel) == "function" and type(bb.setPixel) == "function" then
        local ok_probe, sample = pcall(bb.getPixel, bb, 0, 0)
        if ok_probe and not rawequal(sample, nil) and type(sample) == "cdata" then
            local ok_rgb = pcall(function() return sample:getColorRGB32() end)
            if ok_rgb then
                local sat, con, gam = curve.saturation, curve.contrast, curve.gamma
                local spread = Theme.NEUTRAL_SPREAD
                local ColorRGB32 = BB.ColorRGB32
                local done = false
                for y = 0, h - 1 do
                    for x = 0, w - 1 do
                        local c = bb:getPixel(x, y):getColorRGB32()
                        local r, g, b = c.r, c.g, c.b
                        local hi = r > g and (r > b and r or b) or (g > b and g or b)
                        local lo = r < g and (r < b and r or b) or (g < b and g or b)
                        if hi - lo >= spread then
                            local luma = 0.299 * r + 0.587 * g + 0.114 * b
                            local nr = (luma + (r - luma) * sat) / 255
                            nr = (nr - 0.5) * con + 0.5
                            if nr < 0 then nr = 0 elseif nr > 1 then nr = 1 end
                            nr = math.floor(255 * (nr ^ gam) + 0.5)

                            local ng = (luma + (g - luma) * sat) / 255
                            ng = (ng - 0.5) * con + 0.5
                            if ng < 0 then ng = 0 elseif ng > 1 then ng = 1 end
                            ng = math.floor(255 * (ng ^ gam) + 0.5)

                            local nb = (luma + (b - luma) * sat) / 255
                            nb = (nb - 0.5) * con + 0.5
                            if nb < 0 then nb = 0 elseif nb > 1 then nb = 1 end
                            nb = math.floor(255 * (nb ^ gam) + 0.5)

                            if nr ~= r or ng ~= g or nb ~= b then
                                bb:setPixel(x, y, ColorRGB32(nr, ng, nb, c.a))
                                done = true
                            end
                        end
                    end
                end
                return done
            end
        end
    end

    -- Generic fallback (used by pure-Lua spec fakes).
    local setter = type(bb.setPixel) == "function" and "setPixel" or "setPixelClamped"
    local done = false
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local r, g, b = Theme.pixelRGB(bb, x, y)
            if r then
                local nr, ng, nb = Theme.boostRGB(r, g, b, profile)
                if nr ~= r or ng ~= g or nb ~= b then
                    local col = Theme.color(Theme.rgbToHex(nr, ng, nb))
                    if not rawequal(col, nil) then
                        pcall(bb[setter], bb, x, y, col)
                    else
                        pcall(bb[setter], bb, x, y, nr, ng, nb)
                    end
                    done = true
                end
            end
        end
    end
    return done
end

--- The theme for the running plugin: settings from G_reader_settings,
-- colour capability and night mode from the device, all pcall-guarded.
-- Outside KOReader (specs, tooling) this resolves to monochrome.
function Theme.current()
    local settings, is_color, night = nil, false, false
    local ok, gs = pcall(function() return _G.G_reader_settings end)
    if ok and type(gs) == "table" then
        if gs.readSetting then
            local ok_s, s = pcall(gs.readSetting, gs, "library_plugin")
            if ok_s and type(s) == "table" then settings = s end
        end
        if gs.isTrue then
            local ok_n, v = pcall(gs.isTrue, gs, "night_mode")
            if ok_n then night = v and true or false end
        end
    end
    local ok_d, Device = pcall(require, "device")
    if ok_d and type(Device) == "table" and type(Device.screen) == "table" then
        local ok_c, v = pcall(function() return Device.screen:isColorScreen() end)
        if ok_c then is_color = v and true or false end
    end
    return Theme.resolve(settings, is_color, night)
end

return Theme

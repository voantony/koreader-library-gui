--[[--
Readability: one tap in the simple reader menu makes the open book easier to
read on a washed-out e-ink screen (darker text, slightly bolder font, a bit
more line spacing, comfortable margins, hyphenation, a full refresh every
few pages). Tapping it again puts back what the book had before.

The pure parts live here (what the preset changes, what Undo puts back), so
the specs can load them. main.lua reads the current values from KOReader and
applies them with KOReader's own events (Library:applyReadability).

A snapshot is a flat table:
  font_gamma, font_base_weight, line_spacing (numbers),
  h_page_margins ({ left, right }), t_page_margin, b_page_margin,
  sync_t_b_page_margins (0/1), hyphenation (boolean),
  full_refresh_count (number, KOReader's global "full refresh every N pages")
Any field may be missing (the reader does not have that setting).
--]]

local M = {}

-- The preset is a floor: it never makes a setting weaker than you had it.
M.PRESET = {
    font_gamma = 30,       -- KOReader's "Contrast" index 30 (gamma 1.9; 15 is 1.0)
    font_base_weight = 1,  -- "Font weight +1"
    line_spacing = 115,    -- percent
    h_margin = 15,         -- left/right page margins (KOReader's "large")
    v_margin = 15,         -- top/bottom page margins
    refresh_every = 6,     -- a full refresh at least every 6 pages
}

M.KEYS = { "font_gamma", "font_base_weight", "line_spacing", "h_page_margins",
    "t_page_margin", "b_page_margin", "sync_t_b_page_margins", "hyphenation", "full_refresh_count" }

-- Full key list for multi-profile reading presets (typography + refresh + light + night mode).
M.PRESET_KEYS = {
    "font_gamma", "font_base_weight", "line_spacing", "h_page_margins",
    "t_page_margin", "b_page_margin", "sync_t_b_page_margins", "hyphenation",
    "full_refresh_count", "frontlight_intensity", "frontlight_warmth", "night_mode",
}

M.PROFILE_ORDER = { "daylight", "bedtime", "comic", "custom" }

M.PROFILE_LABELS = {
    daylight = "Daylight Crisp",
    bedtime = "Bedtime Warm",
    comic = "Comic / Manga",
    custom = "Custom",
}

-- Built-in reading profiles tuned for e-ink and Kaleido 3 colour screens.
-- "floor" profiles never weaken typography settings you already pushed higher;
-- "exact" profiles set the full look so switching between profiles feels crisp.
M.PROFILES = {
    daylight = {
        mode = "floor",
        font_gamma = 30,
        font_base_weight = 1,
        line_spacing = 115,
        h_margin = 15,
        v_margin = 15,
        hyphenation = true,
        full_refresh_count = 6,
        light_frac = 0.35,
        warmth = 15,
        night_mode = false,
    },
    bedtime = {
        mode = "exact",
        font_gamma = 24,
        font_base_weight = 0.5,
        line_spacing = 120,
        h_margin = 18,
        v_margin = 18,
        hyphenation = true,
        full_refresh_count = 12,
        light_frac = 0.15,
        warmth = 80,
        night_mode = true,
    },
    comic = {
        mode = "exact",
        font_gamma = 20,
        font_base_weight = 0,
        line_spacing = 100,
        h_margin = 5,
        v_margin = 5,
        hyphenation = false,
        full_refresh_count = 1,
        light_frac = 0.65,
        warmth = 10,
        night_mode = false,
    },
}

local function copy(v)
    if type(v) ~= "table" then return v end
    local o = {}
    for k, x in pairs(v) do o[k] = copy(x) end
    return o
end
M.copy = copy

local function equal(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do if not equal(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end
M.equal = equal

local function atLeast(v, floor)
    v = tonumber(v)
    if not v or v < floor then return floor end
    return v
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function lightFromFraction(frac, bounds)
    local lo = tonumber(bounds and bounds.fl_min) or 0
    local hi = tonumber(bounds and bounds.fl_max) or 24
    if hi <= lo then return lo end
    local v = math.floor(lo + (hi - lo) * frac + 0.5)
    if frac > 0 and v <= lo then v = lo + 1 end
    return clamp(v, lo, hi)
end

--- What the preset turns `cur` into. Fields `cur` lacks stay missing.
function M.target(cur)
    local P = M.PRESET
    local t = copy(cur)
    if cur.font_gamma ~= nil then t.font_gamma = atLeast(cur.font_gamma, P.font_gamma) end
    if cur.font_base_weight ~= nil then t.font_base_weight = atLeast(cur.font_base_weight, P.font_base_weight) end
    if cur.line_spacing ~= nil then t.line_spacing = atLeast(cur.line_spacing, P.line_spacing) end
    if type(cur.h_page_margins) == "table" then
        t.h_page_margins = { atLeast(cur.h_page_margins[1], P.h_margin), atLeast(cur.h_page_margins[2], P.h_margin) }
    end
    if cur.t_page_margin ~= nil then t.t_page_margin = atLeast(cur.t_page_margin, P.v_margin) end
    if cur.b_page_margin ~= nil then t.b_page_margin = atLeast(cur.b_page_margin, P.v_margin) end
    -- top and bottom kept in sync only if they still match
    if cur.sync_t_b_page_margins ~= nil and t.t_page_margin ~= t.b_page_margin then
        t.sync_t_b_page_margins = 0
    end
    if cur.hyphenation ~= nil then t.hyphenation = true end
    local r = tonumber(cur.full_refresh_count)
    if r ~= nil and (r == 0 or r > P.refresh_every) then t.full_refresh_count = P.refresh_every end
    return t
end

--- The keys whose value differs between two snapshots, in `keys` (default M.KEYS) order.
function M.diffKeys(a, b, keys)
    local out = {}
    for _, k in ipairs(keys or M.KEYS) do
        if not equal(a[k], b[k]) then out[#out + 1] = k end
    end
    return out
end

--- The keys whose value differs between two snapshots, in M.KEYS order.
function M.diff(a, b)
    return M.diffKeys(a, b, M.KEYS)
end

--- Start: given the current values, what to set and what to remember.
-- Returns changes (key -> new value) and the state to save in the book's
-- settings, or nil when the book already reads this way (nothing to undo).
function M.apply(cur)
    local t = M.target(cur)
    local keys = M.diff(cur, t)
    if #keys == 0 then return nil end
    local changes, prev, applied = {}, {}, {}
    for _, k in ipairs(keys) do
        changes[k] = copy(t[k])
        prev[k] = copy(cur[k])
        applied[k] = copy(t[k])
    end
    return changes, { prev = prev, applied = applied }
end

--- Undo: what to put back. A setting you changed yourself after the tap
-- (its value is no longer the one we set) is left as you set it.
function M.restore(state, cur)
    local changes = {}
    if type(state) ~= "table" or type(state.prev) ~= "table" then return changes end
    local applied = state.applied or {}
    for _, k in ipairs(M.KEYS) do
        if state.prev[k] ~= nil and equal(cur[k], applied[k]) then
            changes[k] = copy(state.prev[k])
        end
    end
    return changes
end

--- Is the preset on for this book (there is something to undo)?
function M.isOn(state)
    return type(state) == "table" and type(state.prev) == "table" and next(state.prev) ~= nil
end

--- Active profile id ("daylight" | "bedtime" | "comic" | "custom" | "readability"), or nil.
function M.activeProfile(state)
    if not M.isOn(state) then return nil end
    if type(state.profile) == "string" and M.PROFILE_LABELS[state.profile] then
        return state.profile
    end
    return "readability"
end

--- Capture a clean custom preset snapshot from the reader's current state.
function M.captureCustom(cur)
    if type(cur) ~= "table" then return nil end
    local out = {}
    for _, k in ipairs(M.PRESET_KEYS) do
        if cur[k] ~= nil then out[k] = copy(cur[k]) end
    end
    if next(out) == nil then return nil end
    return out
end

--- Compute the target snapshot for a named profile. Fields `cur` lacks stay missing.
-- Returns nil for an unknown profile or an unsaved custom profile.
function M.profileTarget(profile_id, cur, custom, bounds)
    if type(cur) ~= "table" then return nil end
    if profile_id == "custom" then
        if type(custom) ~= "table" or next(custom) == nil then return nil end
        local t = copy(cur)
        for _, k in ipairs(M.PRESET_KEYS) do
            if cur[k] ~= nil and custom[k] ~= nil then
                t[k] = copy(custom[k])
            end
        end
        if type(t.frontlight_intensity) == "number" and type(bounds) == "table" then
            local lo = tonumber(bounds.fl_min)
            local hi = tonumber(bounds.fl_max)
            if lo and hi and hi >= lo then
                t.frontlight_intensity = clamp(math.floor(t.frontlight_intensity + 0.5), lo, hi)
            end
        end
        if type(t.frontlight_warmth) == "number" then
            t.frontlight_warmth = clamp(math.floor(t.frontlight_warmth + 0.5), 0, 100)
        end
        return t
    end

    local P = M.PROFILES[profile_id]
    if not P then return nil end
    local t = copy(cur)
    if P.mode == "floor" then
        if cur.font_gamma ~= nil then t.font_gamma = atLeast(cur.font_gamma, P.font_gamma) end
        if cur.font_base_weight ~= nil then t.font_base_weight = atLeast(cur.font_base_weight, P.font_base_weight) end
        if cur.line_spacing ~= nil then t.line_spacing = atLeast(cur.line_spacing, P.line_spacing) end
        if type(cur.h_page_margins) == "table" then
            t.h_page_margins = { atLeast(cur.h_page_margins[1], P.h_margin), atLeast(cur.h_page_margins[2], P.h_margin) }
        end
        if cur.t_page_margin ~= nil then t.t_page_margin = atLeast(cur.t_page_margin, P.v_margin) end
        if cur.b_page_margin ~= nil then t.b_page_margin = atLeast(cur.b_page_margin, P.v_margin) end
        if cur.sync_t_b_page_margins ~= nil and t.t_page_margin ~= t.b_page_margin then
            t.sync_t_b_page_margins = 0
        end
        if cur.hyphenation ~= nil then t.hyphenation = P.hyphenation end
        local r = tonumber(cur.full_refresh_count)
        if r ~= nil and (r == 0 or r > P.full_refresh_count) then t.full_refresh_count = P.full_refresh_count end
    else
        if cur.font_gamma ~= nil and P.font_gamma ~= nil then t.font_gamma = P.font_gamma end
        if cur.font_base_weight ~= nil and P.font_base_weight ~= nil then t.font_base_weight = P.font_base_weight end
        if cur.line_spacing ~= nil and P.line_spacing ~= nil then t.line_spacing = P.line_spacing end
        if type(cur.h_page_margins) == "table" and P.h_margin ~= nil then
            t.h_page_margins = { P.h_margin, P.h_margin }
        end
        if cur.t_page_margin ~= nil and P.v_margin ~= nil then t.t_page_margin = P.v_margin end
        if cur.b_page_margin ~= nil and P.v_margin ~= nil then t.b_page_margin = P.v_margin end
        if cur.sync_t_b_page_margins ~= nil and t.t_page_margin ~= nil and t.b_page_margin ~= nil then
            t.sync_t_b_page_margins = (t.t_page_margin == t.b_page_margin) and 1 or 0
        end
        if cur.hyphenation ~= nil and P.hyphenation ~= nil then t.hyphenation = P.hyphenation end
        if cur.full_refresh_count ~= nil and P.full_refresh_count ~= nil then
            t.full_refresh_count = P.full_refresh_count
        end
    end

    if cur.frontlight_intensity ~= nil and P.light_frac ~= nil then
        t.frontlight_intensity = lightFromFraction(P.light_frac, bounds)
    end
    if cur.frontlight_warmth ~= nil and P.warmth ~= nil then
        t.frontlight_warmth = clamp(P.warmth, 0, 100)
    end
    if cur.night_mode ~= nil and P.night_mode ~= nil then
        t.night_mode = P.night_mode and true or false
    end
    return t
end

--- Apply a named reading profile. When switching from an active preset
-- (`existing_state`), original pre-preset values in `existing_state.prev` are
-- preserved so restoring later returns the reader to its pre-preset state.
function M.applyProfile(profile_id, cur, custom, bounds, existing_state)
    local t = M.profileTarget(profile_id, cur, custom, bounds)
    if not t then return nil end
    local changed = M.diffKeys(cur, t, M.PRESET_KEYS)
    local ex_prev = type(existing_state) == "table" and type(existing_state.prev) == "table" and existing_state.prev or nil
    local ex_applied = type(existing_state) == "table" and type(existing_state.applied) == "table" and existing_state.applied or nil

    local prev, applied = {}, {}
    for _, k in ipairs(M.PRESET_KEYS) do
        local carried = ex_prev and ex_prev[k] ~= nil and ex_applied and equal(cur[k], ex_applied[k])
        if carried then
            prev[k] = copy(ex_prev[k])
            applied[k] = copy(t[k])
        elseif not equal(cur[k], t[k]) then
            prev[k] = copy(cur[k])
            applied[k] = copy(t[k])
        end
    end

    if #changed == 0 then
        if not ex_prev or (existing_state.profile == profile_id) then
            return nil
        end
        return {}, { profile = profile_id, prev = prev, applied = applied }
    end

    local changes = {}
    for _, k in ipairs(changed) do
        changes[k] = copy(t[k])
    end
    return changes, { profile = profile_id, prev = prev, applied = applied }
end

--- Undo an active profile (or classic readability state) across all PRESET_KEYS.
-- Any setting changed manually after applying the preset is preserved.
function M.restoreProfile(state, cur)
    local changes = {}
    if type(state) ~= "table" or type(state.prev) ~= "table" then return changes end
    local applied = state.applied or {}
    for _, k in ipairs(M.PRESET_KEYS) do
        if state.prev[k] ~= nil and equal(cur[k], applied[k]) and not equal(cur[k], state.prev[k]) then
            changes[k] = copy(state.prev[k])
        end
    end
    return changes
end

return M

-- Minimal test runner: `luajit spec/run.lua` from the repository root.
-- No dependencies beyond LuaJIT / Lua 5.1.
package.path = "./library.koplugin/?.lua;./spec/?.lua;" .. package.path

local passed, failed, failures = 0, 0, {}
local current = ""

_G.describe = function(name, fn)
    local prev = current
    current = (prev ~= "" and prev .. " › " or "") .. name
    fn()
    current = prev
end

_G.it = function(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        io.write(".")
    else
        failed = failed + 1
        io.write("F")
        table.insert(failures, current .. " › " .. name .. "\n    " .. tostring(err))
    end
end

local function show(v)
    if type(v) == "string" then return string.format("%q", v) end
    return tostring(v)
end

_G.eq = function(actual, expected, msg)
    if actual ~= expected then
        error((msg and msg .. ": " or "") .. "expected " .. show(expected) .. ", got " .. show(actual), 2)
    end
end

_G.same = function(actual, expected, msg)
    local function deep(a, b)
        if type(a) ~= type(b) then return false end
        if type(a) ~= "table" then return a == b end
        for k, v in pairs(a) do if not deep(v, b[k]) then return false end end
        for k in pairs(b) do if a[k] == nil then return false end end
        return true
    end
    if not deep(actual, expected) then
        local function dump(t)
            if type(t) ~= "table" then return show(t) end
            local parts = {}
            for k, v in pairs(t) do table.insert(parts, tostring(k) .. "=" .. dump(v)) end
            table.sort(parts)
            return "{" .. table.concat(parts, ", ") .. "}"
        end
        error((msg and msg .. ": " or "") .. "expected " .. dump(expected) .. ", got " .. dump(actual), 2)
    end
end

for _, spec in ipairs({ "librarycore_spec", "libraryindex_spec", "librarycovers_spec", "libraryfeatures_spec", "librarysh_spec", "librarysearchtap_spec", "librarysearchclear_spec", "libraryletterjump_spec", "librarystartwith_spec", "librarygui_spec", "libraryviewmemory_spec", "librarycontrols_spec", "libraryswipe_spec", "librarycontrolsrefresh_spec", "libraryclose_spec", "librarymenuclose_spec", "librarysearchscope_spec", "librarylayouts_spec", "librarysortfooter_spec",
    "librarysortdate_spec", "libraryauthoryear_spec", "librarykeyboardrows_spec", "librarycontrolstoggles_spec", "libraryfuzzy_spec", "librarypagejump_spec", "librarycontinuedupes_spec", "librarycurrentbook_spec", "libraryshelfexpand_spec", "libraryfootercontrols_spec", "libraryzones_spec", "libraryviewzones_spec", "librarylastreadauthor_spec", "libraryreaderitem_spec", "librarygenres_spec", "librarygenrescalibre_spec", "librarydetails_spec", "libraryheader_spec", "libraryauthorlinks_spec", "libraryreadermenu_spec", "libraryreturnspot_spec", "libraryreadingstage_spec", "libraryreadability_spec", "libraryscrubber_spec", "librarystrips_spec", "librarywidgets_spec", "librarylean_spec" }) do
    require(spec)
end
require("librarybezel_spec") -- status bar above the Colorsoft bezel
require("libraryfooter_spec") -- reader status bar: page out of total
require("librarypagecapacity_spec") -- page 1 vs later-page capacity
require("libraryrefresh_spec") -- e-ink: flash to clear cover ghosting
require("librarysuggest_spec") -- word suggestions while typing
require("librarytiming_spec") -- the opt-in timing log
require("librarystatus_spec") -- clock and battery styles beside the search bar
require("libraryupdate_spec") -- version, KOReader minimum, release SHA256, backup and restore
require("librarysettings_spec") -- library_plugin settings backup files
require("librarydedupe_spec") -- duplicate files, grouped copies, skipped folders and types
require("libraryreturn_spec") -- close straight to the Library; startup choice
require("libraryreadinglog_spec") -- reading log totals, streak, and every way in
require("librarytheme_spec") -- Colorsoft / Kaleido 3 theme engine, vivid boost, accents
require("libraryfinished_spec") -- book finished celebration: stats, next-up, star rating
require("librarysimpleui_spec") -- opt-in SimpleUI navigation action
require("librarysleep_spec") -- Sleep Screen Studio modes, snapshot/restore
require("librarytransfer_spec") -- QR Wi-Fi "Send to Reader" book drop (#44)
require("libraryhighlights_spec") -- color highlights & notes hub: extraction, filters, markdown, cache
require("librarygestures_spec") -- home-screen gesture choices, slots, and the gesture-manager menu path

io.write("\n")
for _, f in ipairs(failures) do print("FAIL: " .. f) end
print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)

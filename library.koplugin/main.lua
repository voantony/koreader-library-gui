--[[--
Library: a cover-grid library view for KOReader.

Always-visible search bar, cover grid with reading progress, Recent sort,
collections, authors and series, and status filters. Book metadata comes from
calibre's metadata.calibre, the cover browser's database (Project: Title or
coverbrowser), or the book sidecars; the index is cached on disk. Covers come
from the plugin's own thumbnails (librarycovers.lua), or from the cover
browser's database when one of those plugins is loaded.

@module koplugin.library
--]]

local BD = require("ui/bidi")
local ButtonDialog = require("ui/widget/buttondialog")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local DocumentRegistry = require("document/documentregistry")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiUtil = require("ffi/util")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local Core = require("librarycore")
local Gestures = require("librarygestures")
local ok_status, status_mod = pcall(require, "librarystatus")
local Status = (ok_status and type(status_mod) == "table" and status_mod.DEFAULT == "icon") and status_mod or nil
local Index = require("libraryindex")
local Timing = require("librarytiming")
local _ = require("gettext")
local T = ffiUtil.template

local SETTINGS_KEY = "library_plugin"

local DEFAULTS = {
    root = nil,              -- nil: the KOReader home folder
    sort = "recent",
    columns = 4,
    view = "grid",           -- "grid" | "list"
    show_continue = true,    -- Continue reading strip on the Books tab
    top_row = "continue",    -- what that strip shows: "continue" | "recent" (Recently opened)
    max_depth = 10,
    show_hidden = false,
    merge_copies = true,     -- one tile for the same book in several formats or folders
    show_plain_text = false, -- TXT, HTML, Markdown and JSON stay out unless this is on
    -- skip_folders: nil uses Core.defaultSkipDirs(); a list replaces that list
    return_to_library = true,   -- legacy checkbox; after_close ("library"|"filemanager") wins when set
    -- after_close: nil (same as "library") | "library" | "filemanager"
    -- on_startup: nil | "library" | "last" (Resume last book). See libraryreturn.lua.
    -- home_page: nil or "library" (default) | "reading_log". See librarystats.lua.
    -- An unset key stays the Library, including a settings table saved before this choice.
    debounce_ms = 150,
    barely_threshold = 0.10,    -- "Barely started" when chapters are unknown: below this fraction
    series_skip_finished = true, -- Next in series skips books already finished
    show_book_finished = true,  -- "Book Finished" celebration when a book is finished (libraryfinished.lua)
    reader_tab = true,          -- a Library tab (book icon) in the reader's top menu bar
    rounded_keyboard = true,    -- "Rounded keyboard in search": softer keys for the search bar only
    use_koreader_keyboard = false, -- "Use KOReader's keyboard": stock InputDialog for the search bar
    show_clock = true,          -- clock beside the search bar
    show_battery = true,        -- battery beside the search bar
    -- status_style: "icon" (default) | "compact" | "plain". A saved "bar" is read as "icon".
    show_scrubber = true,       -- A–Z strip on the right when the list is alphabetical
    filter_expands = true,      -- a filter hides the widgets (the v0.7.7 behaviour)
    fuzzy_search = true,        -- "Typo-tolerant search": accents ignored, small typos forgiven
    search_suggestions = true,  -- "Word suggestions": words from the library above the search keyboard
    timing_log = false,         -- "Timing log": how long opening, page turns, filters and search take (librarytiming.lua)
    remember_views = true,      -- each shelf (collection, author, series, tab) remembers its layout, sort, filter
    controls_panel = true,      -- swipe down from the Library's top-right corner: light, warmth, toggles
    -- edge_brightness: nil or false (default, off). true: a vertical swipe on
    -- the left edge sets brightness. An explicit Brightness gesture ignores this.
    top_tap = "bar",            -- "Top tap opens": "bar" (Library GUI bar) | "koreader" (KOReader's menu)
    simple_reader_menu = true,  -- kept in step with top_tap; false is the old checkbox for KOReader's menu
    simpleui_library = false,   -- "Use as SimpleUI library page": a SimpleUI nav action (librarysimpleui.lua)
    bezel_lift = true,          -- Colorsoft: lift KOReader's status bar above the bezel (librarybezel.lua)
    -- theme_mode: nil or "auto" (default) | "color" | "mono" (librarytheme.lua)
    -- theme_palette: nil or "colorsoft" (default) | "forest" | "terracotta" | "ocean" | "mono"
    -- cover_vivid: nil or "auto" (default) | "off" | "subtle" | "vivid"
    -- bezel_prev: the status bar's bottom margin from before we lifted it
    footer_page_total = true,   -- reader status bar: page out of total, short tap cycle (libraryfooter.lua)
    -- footer_page_total_prev: the status bar view from before we switched it
    flash_ghosting = "setting", -- e-ink: flash every N Library page turns (libraryrefresh.lua)
    -- update_mode: nil or "notify" (default) | "off" | "install". See libraryupdate.mode.
    -- update_need_pending: quiet install skipped a release this KOReader is too old for.
    -- update_need_library / update_need_koreader: the versions that note names.
    -- footer_cycle: { [view] = false } views turned off in the tap cycle
    -- view_memory: { [key] = { view =, sort =, filter =, t = } }, see Core.viewKey
    -- sleep_cover_prev: KOReader's sleep screen settings from before
    -- "Sleep screen: cover of last book" was turned on (restored when turned off)
    -- sleep_mode: Sleep Screen Studio mode (librarysleep.lua): nil (legacy
    -- cover toggle) | "off" | "cover" | "cover_progress" | "stats_card"
}

local SORT_NAMES = {
    recent = _("Last read"),
    title  = _("Title"),
    author = _("Author"),
    author_year = _("Author, then year"),
    series = _("Series"),
    added  = _("Date added"),
    size   = _("Size"),
}

local VIEW_NAMES = {
    small = _("Small covers"),
    medium = _("Medium covers"),
    large = _("Large covers"),
    list = _("List"),
    list2 = _("List · 2 columns"),
    compact = _("Compact"),
    compact2 = _("Compact · 2 columns"),
    covers = _("Cover only"),
}

local STATUS_STYLE_LABEL = {
    icon = _("Battery icon"),
    compact = _("Status bar"),
    plain = _("Plain text"),
}

local Library = WidgetContainer:extend{
    name = "library",
    is_doc_only = false,
}

-- Shared between FileManager and ReaderUI instances of the plugin, so the
-- index survives opening and closing books.
local shared = {
    index = nil,
    started = false,      -- the start-up Library has been shown once
    reopen = false,       -- a book was opened from the Library
    closed_book = false,  -- a document just closed (any book, not only one we opened)
    view = nil,
    controls = nil,       -- the open Controls panel
    after_book = nil,     -- "show" / "search": open the Library once the book has closed
    return_pending = nil, -- "show" / "search": paint the Library before the file browser
    opening_file_manager = false, -- inside the patched showFiles / showFileManager
}
Library.shared = shared

--- "icon" unless a known style is saved. The drawn battery is the default.
function Library:statusStyleId()
    if Status and type(Status.styleOf) == "function" then
        return Status.styleOf(self.settings)
    end
    local id = self.settings and self.settings.status_style
    if id == "icon" or id == "compact" or id == "plain" then return id end
    return "icon"
end

function Library:statusStyleLabel()
    return STATUS_STYLE_LABEL[self:statusStyleId()] or STATUS_STYLE_LABEL.icon
end

function Library:applyStatusStyle(id, view)
    if Status and type(Status.style) == "function" then
        id = Status.style(id)
    elseif id ~= "icon" and id ~= "compact" and id ~= "plain" then
        id = "icon"
    end
    self.settings.status_style = id
    self:saveSettings()
    local target = view or shared.view
    if target and target.setStatusStyle then target:setStatusStyle(id) end
end

local AZ_LAYOUT_LABEL = {
    one = _("One side"),
    auto = _("Auto"),
    split = _("Always split"),
}

local AZ_STYLE_LABEL = {
    bold = _("Bold"),
    regular = _("Regular"),
    small = _("Small"),
}

function Library:applyAzLayout(mode, view)
    mode = Core.azLayout({ az_layout = mode })
    self.settings.az_layout = mode
    self:saveSettings()
    local target = view or shared.view
    if target and target.setAzLayout then target:setAzLayout(mode) end
end

function Library:applyAzStyle(style, view)
    style = Core.azStyle({ az_style = style })
    self.settings.az_style = style
    self:saveSettings()
    local target = view or shared.view
    if target and target.setAzStyle then target:setAzStyle(style) end
end

function Library:showAzLayoutDialog(view)
    local rows = {}
    local dialog
    for _, id in ipairs({ "one", "auto", "split" }) do
        rows[#rows + 1] = {{
            text = (Core.azLayout(self.settings) == id and "✓ " or "") .. _("Layout: ") .. AZ_LAYOUT_LABEL[id],
            callback = function()
                self:closeOverLibrary(dialog, view)
                self:applyAzLayout(id, view)
            end,
        }}
    end
    for _, id in ipairs(Core.AZ_STYLES) do
        rows[#rows + 1] = {{
            text = (Core.azStyle(self.settings) == id and "✓ " or "") .. _("Letters: ") .. AZ_STYLE_LABEL[id],
            callback = function()
                self:closeOverLibrary(dialog, view)
                self:applyAzStyle(id, view)
            end,
        }}
    end
    dialog = ButtonDialog:new{
        title = _("A–Z strip"),
        title_align = "center",
        buttons = rows,
    }
    self:showOverLibrary(dialog, view)
end

function Library:showStatusStyleDialog(view)
    local rows = {}
    local dialog
    for _, id in ipairs(Status and Status.ORDER or { "icon", "compact", "plain" }) do
        rows[#rows + 1] = {{
            text = (self:statusStyleId() == id and "✓ " or "") .. STATUS_STYLE_LABEL[id],
            callback = function()
                self:closeOverLibrary(dialog, view)
                self:applyStatusStyle(id, view)
            end,
        }}
    end
    dialog = ButtonDialog:new{
        title = _("Clock and battery"),
        title_align = "center",
        buttons = rows,
    }
    self:showOverLibrary(dialog, view)
end

local THEME_MODE_LABEL = {
    auto = _("Auto (colour on colour screens)"),
    color = _("Colour"),
    mono = _("Monochrome"),
}

local THEME_PALETTE_LABEL = {
    colorsoft = _("Colorsoft"),
    forest = _("Forest"),
    terracotta = _("Terracotta"),
    ocean = _("Ocean"),
    mono = _("Monochrome"),
}

local COVER_VIVID_LABEL = {
    auto = _("Auto (subtle on colour screens)"),
    off = _("Off"),
    subtle = _("Subtle"),
    vivid = _("Vivid"),
}

--- The resolved theme tokens for the current settings and screen.
function Library:themeTokens()
    local ok, Theme = pcall(require, "librarytheme")
    if ok and type(Theme) == "table" and Theme.current then
        local ok_c, tokens = pcall(Theme.current)
        if ok_c and type(tokens) == "table" then return tokens end
    end
    return { theme_mode = "auto", palette = "mono", cover_vivid = "off", color_enabled = false }
end

--- Set one theme setting, save, and repaint the Library (covers under a
-- new vivid profile are extracted again under their versioned keys).
function Library:applyThemeSetting(key, value, view)
    self.settings[key] = value
    self:saveSettings()
    local target = view or shared.view
    if key == "cover_vivid" or key == "theme_mode" then
        local okc, Covers = pcall(require, "librarycovers")
        if okc and type(Covers) == "table" then
            if Covers.cancel then pcall(Covers.cancel) end
            if Covers.getStore then pcall(Covers.getStore) end
        end
        if target and target.cover_cache and target.cover_cache.clear then
            target.cover_cache:clear()
        end
        if shared.reading_log and shared.reading_log.cover_cache and shared.reading_log.cover_cache.clear then
            shared.reading_log.cover_cache:clear()
        end
    end
    if target and target.refreshBody then target:refreshBody(true, "tab") end
    if shared.reading_log and shared.reading_log.rebuild then
        pcall(shared.reading_log.rebuild, shared.reading_log)
    end
end

--- ☰ → Library → Theme, as a main-menu submenu (radio items).
function Library:themeMenu()
    local function radio(key, value, label)
        return {
            text = label,
            radio = true,
            checked_func = function()
                local tokens = self:themeTokens()
                if key == "theme_mode" then return tokens.theme_mode == value end
                if key == "theme_palette" then
                    local raw = self.settings.theme_palette
                    return (require("librarytheme").PALETTES[raw] and raw or "colorsoft") == value
                end
                local raw = self.settings.cover_vivid
                return (raw == "off" or raw == "subtle" or raw == "vivid") and raw == value or (value == "auto" and raw ~= "off" and raw ~= "subtle" and raw ~= "vivid")
            end,
            callback = function() self:applyThemeSetting(key, value) end,
        }
    end
    local items = { { text = _("Colour mode"), separator = true } }
    for _i, mode in ipairs({ "auto", "color", "mono" }) do
        items[#items + 1] = radio("theme_mode", mode, THEME_MODE_LABEL[mode])
    end
    items[#items].separator = true
    items[#items + 1] = { text = _("Palette"), separator = true }
    for _i, name in ipairs({ "colorsoft", "forest", "terracotta", "ocean", "mono" }) do
        items[#items + 1] = radio("theme_palette", name, THEME_PALETTE_LABEL[name])
    end
    items[#items].separator = true
    items[#items + 1] = { text = _("Cover vivid boost"), separator = true }
    for _i, profile in ipairs({ "auto", "off", "subtle", "vivid" }) do
        items[#items + 1] = radio("cover_vivid", profile, COVER_VIVID_LABEL[profile])
    end
    return {
        text = _("Theme"),
        help_text = _("Colour accents tuned for the Kindle Colorsoft (Kaleido 3). Auto uses colour only on a colour screen; monochrome screens, night mode and the Monochrome palette keep the original grayscale look. Cover vivid boost gently lifts cover saturation, under its own thumbnail cache keys."),
        sub_item_table = items,
    }
end

--- The same Theme choices, as a dialog, from the Library's own ☰ menu.
function Library:showThemeDialog(view)
    local dialog
    local function close() self:closeOverLibrary(dialog, view) end
    local tokens = self:themeTokens()
    local rows = {}
    local function row(key, value, label, current)
        rows[#rows + 1] = {{
            text = (current == value and "✓ " or "") .. label,
            callback = function()
                close()
                self:applyThemeSetting(key, value, view)
            end,
        }}
    end
    for _i, mode in ipairs({ "auto", "color", "mono" }) do
        row("theme_mode", mode, _("Colour mode: ") .. THEME_MODE_LABEL[mode], tokens.theme_mode)
    end
    local palette_now = self.settings.theme_palette
    if not require("librarytheme").PALETTES[palette_now] then palette_now = "colorsoft" end
    for _i, name in ipairs({ "colorsoft", "forest", "terracotta", "ocean", "mono" }) do
        row("theme_palette", name, _("Palette: ") .. THEME_PALETTE_LABEL[name], palette_now)
    end
    local vivid_now = self.settings.cover_vivid
    if vivid_now ~= "off" and vivid_now ~= "subtle" and vivid_now ~= "vivid" then vivid_now = "auto" end
    for _i, profile in ipairs({ "auto", "off", "subtle", "vivid" }) do
        row("cover_vivid", profile, _("Cover vivid boost: ") .. COVER_VIVID_LABEL[profile], vivid_now)
    end
    dialog = ButtonDialog:new{
        title = _("Theme"),
        title_align = "center",
        buttons = rows,
    }
    self:showOverLibrary(dialog, view)
end

local UPDATE_MODE_LABEL = {
    off = _("Off — turn off update checks"),
    notify = _("Notify me"),
    install = _("Install quietly"),
}

function Library:updateMode()
    return require("libraryupdate").mode(self.settings)
end

function Library:setUpdateMode(mode)
    local Update = require("libraryupdate")
    if Update.mode({ update_mode = mode }) ~= mode then return end
    self.settings.update_mode = mode
    self.settings.check_updates_weekly = nil
    self:saveSettings()
end

--- Quiet install saved a KOReader-too-old note. Show it once, over Updates.
function Library:showPendingUpdateNotice()
    local Update = require("libraryupdate")
    local pending, changed = Update.takePendingBlock(self.settings)
    if changed and self.saveSettings then self:saveSettings() end
    if not pending then return end
    Update.presentBlock(self, pending.library, pending.required)
end

--- ☰ → Library → Updates, and the Library ☰ menu. Off is the only switch
-- that stops background checks. Check for updates now still works.
function Library:updatesMenuItems()
    local items = {
        {
            text = _("Check for updates now"),
            help_text = _("Look up the latest release. If it is newer, it shows the version and a short changelog. Update downloads it, checks the published SHA256, and replaces this plugin. Settings stay in koreader/settings. If the release needs a newer KOReader, nothing is downloaded: update KOReader from its own updater (Tools or the menu > Update)."),
            callback = function() require("libraryupdate").prompt(self) end,
            separator = true,
        },
    }
    local help = {
        off = _("Turn off update checks. Nothing is looked up in the background. Check for updates now still works."),
        notify = _("About once a week, when Wi-Fi is already on, show a short notice if a newer release exists. Nothing is installed, and Wi-Fi is not turned on. If that release needs a newer KOReader, the notice says so instead."),
        install = _("About once a week, when Wi-Fi is already on, download a newer release, check its SHA256, and install it. KOReader is not restarted, and Wi-Fi is not turned on. An open book is left alone until the Library is showing again. If the install fails, the previous copy is put back and nothing is said. If the release needs a newer KOReader, it is not downloaded, and the note waits until Updates is opened."),
    }
    local Update = require("libraryupdate")
    for i = 1, #Update.MODE_ORDER do
        local id = Update.MODE_ORDER[i]
        items[#items + 1] = {
            text = UPDATE_MODE_LABEL[id],
            help_text = help[id],
            radio = true,
            checked_func = function() return self:updateMode() == id end,
            callback = function() self:setUpdateMode(id) end,
        }
    end
    return items
end

--- Menu search indexes every sub_item_table_func. That walk is not the user
-- opening Updates, so it must not show the note or use it up.
function Library:updatesMenuOpened()
    local names = {}
    for level = 2, 12 do
        local info = debug.getinfo(level, "n")
        if not info then break end
        names[#names + 1] = info.name
    end
    return require("libraryupdate").updatesOpenedFrom(names)
end

function Library:updatesMenu()
    return {
        text = _("Updates"),
        help_text = _("Check for updates now always works. Automatic updates run about once a week, and only when Wi-Fi is already on. A release that needs a newer KOReader is not installed, and KOReader itself is not updated."),
        sub_item_table_func = function()
            if self:updatesMenuOpened() then self:showPendingUpdateNotice() end
            return self:updatesMenuItems()
        end,
        separator = true,
    }
end

function Library:showUpdatesMenu(view)
    local dialog
    local function close() self:closeOverLibrary(dialog, view) end
    local mode = self:updateMode()
    local function pick(id)
        return {
            text = (mode == id and "✓ " or "") .. UPDATE_MODE_LABEL[id],
            callback = function()
                close()
                self:setUpdateMode(id)
            end,
        }
    end
    dialog = ButtonDialog:new{
        title = _("Updates"),
        title_align = "center",
        buttons = {
            {
                {
                    text = _("Check for updates now"),
                    callback = function()
                        close()
                        require("libraryupdate").prompt(self)
                    end,
                },
            },
            { pick("off") },
            { pick("notify") },
            { pick("install") },
        },
    }
    self:showOverLibrary(dialog, view)
    self:showPendingUpdateNotice()
end

function Library:statusStyleMenu()
    local items = {}
    for _, id in ipairs(Status and Status.ORDER or { "icon", "compact", "plain" }) do
        items[#items + 1] = {
            text = STATUS_STYLE_LABEL[id],
            radio = true,
            checked_func = function() return self:statusStyleId() == id end,
            callback = function() self:applyStatusStyle(id) end,
        }
    end
    return {
        text_func = function()
            return T(_("Clock and battery: %1"), self:statusStyleLabel())
        end,
        help_text = _("How the time and battery beside the search bar are drawn. Battery icon is a bold time and a battery outline that fills with the charge, with a bolt while charging. Status bar uses the same battery icons as KOReader's status bar, plus the percentage. Plain text is the original line. The clock follows KOReader's 12-hour clock setting."),
        sub_item_table = items,
    }
end

local function collate(a, b)
    return ffiUtil.strcoll(a, b)
end
Library.collate = collate

--- Tag broadcast events so the view's host-forwarding can tell them apart
-- from events sent to the top widget only (issue #9): a broadcast already
-- reaches the file browser directly, so forwarding it again would run
-- toggle actions twice. Install is idempotent: init runs once per host
-- context (file browser and reader). Mirrors Bookshelf's
-- _installBroadcastTag, including the bare-string guard: some plugins call
-- broadcastEvent with a string as the event name, and writing a field to
-- a string crashes the VM.
local function installBroadcastTag()
    if UIManager._library_broadcast_wrapped then return end
    UIManager._library_broadcast_wrapped = true
    local orig = UIManager.broadcastEvent
    UIManager.broadcastEvent = function(self_um, event, ...)
        if type(event) == "table" then
            event._library_from_broadcast = true
        end
        return orig(self_um, event, ...)
    end
end

function Library:init()
    installBroadcastTag()
    self:installCloseGuard(UIManager)
    self.settings = G_reader_settings:readSetting(SETTINGS_KEY) or {}
    Core.migrateSettings(self.settings)
    -- The old checkbox has to be read before the default writes top_tap = "bar".
    require("libraryreadermenu").migrateTopTap(self.settings)
    for k, v in pairs(DEFAULTS) do
        if self.settings[k] == nil then self.settings[k] = v end
    end
    self:migrateStartupSetting()
    self:migrateReturnSetting()
    self:applyStartupChoice()
    self:registerStartWithMenu()
    self:registerReturnHooks()
    self:onDispatcherRegisterActions()
    self:registerSimpleUIQuickAction()
    self.ui.menu:registerToMainMenu(self)
    if self.ui.document then
        self:hookReaderMenuTap()
        self:hookFooterGestures()
        -- A reader at startup is KOReader resuming a book. Do not queue the
        -- Library on top of it, including when Start with used to be library.
        shared.return_pending = nil
    else
        -- File browser: queue the Library (startup, or the book that just closed).
        -- file_chooser is only created after plugins, so test for the reader instead.
        self:considerReturn()
        if shared.return_pending and not shared.opening_file_manager then
            -- No patched showFiles around this init (the very first startup, or a
            -- spec that builds the plugin by hand). nextTick still runs before
            -- the first repaint of UIManager:run. A close from the reader does
            -- not use this: showFileManager paints in the same call, because
            -- TouchMenu forceRePaints as soon as that call returns.
            UIManager:nextTick(function() self:finishReturn() end)
        end
    end
    -- Off unless the reader turned it on. It only looks, and only if Wi-Fi is already up.
    UIManager:nextTick(function()
        require("libraryupdate").maybeWeekly(self)
    end)
    -- SimpleUI drops a saved tab it does not know yet and writes that list
    -- back. This plugin's folder sorts first, so register now, before
    -- SimpleUI starts, while the setting is on. The later tick covers a
    -- SimpleUI that was already running, and redraws its bar.
    if require("librarysimpleui").enabled(self.settings) then
        self:syncSimpleUI()
    end
    UIManager:nextTick(function() self:syncSimpleUI() end)
end

--- Register or remove the SimpleUI "Library GUI" action to match the setting.
function Library:syncSimpleUI()
    require("librarysimpleui").sync({ settings = self.settings })
end

--- ☰ → Library → Use as SimpleUI library page. Off does not touch SimpleUI.
function Library:toggleSimpleUILibrary()
    local SimpleUI = require("librarysimpleui")
    self.settings.simpleui_library = not SimpleUI.enabled(self.settings)
    self:saveSettings()
    SimpleUI.sync({ settings = self.settings })
    if shared.view and shared.view.refreshBody then
        shared.view:refreshBody(true)
    end
    return self.settings.simpleui_library == true
end

--- True when KOReader's own "Start with" setting points at the Library:
-- the Library is the home screen (issue #10).
function Library:isHomeScreen()
    return G_reader_settings:readSetting("start_with") == "library"
end

--- Migration from the plugin's own "Open Library at startup" toggle
-- (removed in favour of KOReader's Start with setting, issue #10).
-- A user who had it on, and whose Start with is still the file browser
-- (unset or "filemanager"), moves to Start with → library. The old key
-- is removed only once Start with is library, including when it was
-- already library. An explicit choice such as history, last, or
-- favorites is left as it is, and the old key is kept: it is not
-- thrown away, and if Start with is later put back to the file browser
-- the next start can still migrate.
function Library:migrateStartupSetting()
    if not self.settings.start_with_library then return end
    local start_with = G_reader_settings:readSetting("start_with")
    if start_with == nil or start_with == "filemanager" then
        G_reader_settings:saveSetting("start_with", "library")
        if G_reader_settings.flush then G_reader_settings:flush() end
        start_with = "library"
    end
    if start_with ~= "library" then return end
    self.settings.start_with_library = nil
    self:saveSettings()
end

--- The old "Return to Library after closing a book" checkbox, off.
-- Stored as after_close so the menu can offer both choices. An explicit
-- after_close is left alone. The checkbox key is kept when it was on:
-- that is the default, and writing it again is noise.
function Library:migrateReturnSetting()
    if self.settings.after_close ~= nil then return end
    if self.settings.return_to_library ~= false then return end
    self.settings.after_close = "filemanager"
    self:saveSettings()
end

--- "Resume last book" has to win over Start with → library, or the next
-- launch still opens the file browser and this plugin covers it.
-- History, favorites and folder shortcuts are left as they are.
function Library:applyStartupChoice()
    if self.settings.on_startup ~= "last" then return end
    if not (G_reader_settings and G_reader_settings.readSetting) then return end
    local start_with = G_reader_settings:readSetting("start_with")
    if start_with ~= nil and start_with ~= "filemanager" and start_with ~= "library" then
        return
    end
    if start_with == "last" then return end
    G_reader_settings:saveSetting("start_with", "last")
    if G_reader_settings.flush then G_reader_settings:flush() end
end

function Library:returnState()
    local start_with = G_reader_settings and G_reader_settings.readSetting
        and G_reader_settings:readSetting("start_with")
    return {
        has_document = self.ui and self.ui.document and true or false,
        after_book = shared.after_book,
        reopen = shared.reopen,
        closed_book = shared.closed_book,
        home = start_with == "library",
        first = not shared.started,
        after_close = self.settings and self.settings.after_close,
        legacy_return = self.settings and self.settings.return_to_library,
        on_startup = self.settings and self.settings.on_startup,
        start_with = start_with,
    }
end

--- Decide whether this FileManager should be covered by the Library.
-- Clears the one-shot flags either way, so a later file browser does not
-- inherit them. Does nothing if a decision is already waiting to paint.
function Library:considerReturn()
    if self.ui and self.ui.document then return nil end
    if shared.return_pending then return shared.return_pending end
    local Return = require("libraryreturn")
    local mode = Return.plan(self:returnState())
    local from_book = shared.reopen or shared.closed_book or shared.after_book
    shared.after_book = nil
    if from_book then
        shared.reopen = false
        shared.closed_book = false
    end
    if not mode then return nil end
    shared.started = true
    shared.return_pending = mode
    return mode
end

--- Paint the Library now, with one full-screen refresh, and drop the flag
-- so a queued nextTick does not paint it again.
function Library:finishReturn()
    local mode = shared.return_pending
    if not mode then return false end
    shared.return_pending = nil
    if self.ui and self.ui.document then return false end
    self:onShowLibrary(mode == "search", { full = true })
    if shared.view and UIManager.setDirty then
        UIManager:setDirty(shared.view, "full")
    end
    return true
end

local function finishOnFileManager()
    local FM = package.loaded["apps/filemanager/filemanager"]
    local lib = FM and FM.instance and FM.instance.library
    if lib and lib.finishReturn then return lib:finishReturn() end
    return false
end

--- Show the Library before showFileManager / showFiles returns.
-- KOReader's file-browser button does onClose, showFileManager, then
-- TouchMenu forceRePaints (frontend/ui/widget/touchmenu.lua). A nextTick
-- from FileManager:init runs too late: that forceRePaint has already
-- flashed the file browser. The FileManager instance stays underneath;
-- the Library is covers_fullscreen, so the repaint does not paint it.
function Library:registerReturnHooks()
    local function wrapShowFiles(FileManager)
        if type(FileManager) ~= "table" or type(FileManager.showFiles) ~= "function" then
            return
        end
        if FileManager._library_return_patched then return end
        FileManager._library_return_patched = true
        local orig = FileManager.showFiles
        FileManager.showFiles = function(self_fm, ...)
            shared.opening_file_manager = true
            local ok, err = pcall(orig, self_fm, ...)
            shared.opening_file_manager = false
            if not ok then error(err, 0) end
            if not finishOnFileManager() and shared.return_pending then
                UIManager:nextTick(finishOnFileManager)
            end
        end
    end
    local function wrapShowFileManager(ReaderUI)
        if type(ReaderUI) ~= "table" or type(ReaderUI.showFileManager) ~= "function" then
            return
        end
        if ReaderUI._library_return_patched then return end
        ReaderUI._library_return_patched = true
        local orig = ReaderUI.showFileManager
        ReaderUI.showFileManager = function(self_ui, ...)
            local FM = package.loaded["apps/filemanager/filemanager"]
            local existed = FM and FM.instance and true or false
            -- An existing file browser is only retargeted (changeToPath);
            -- its plugin init does not run, so decide here. A new one
            -- decides inside init, while opening_file_manager is set.
            if existed and self_ui.library and self_ui.library.considerReturn then
                self_ui.library:considerReturn()
            end
            shared.opening_file_manager = true
            local ok, err = pcall(orig, self_ui, ...)
            shared.opening_file_manager = false
            if not ok then error(err, 0) end
            if not finishOnFileManager() and shared.return_pending then
                UIManager:nextTick(finishOnFileManager)
            end
        end
    end
    local ok_fm, FileManager = pcall(require, "apps/filemanager/filemanager")
    if ok_fm then wrapShowFiles(FileManager) end
    local ok_ui, ReaderUI = pcall(require, "apps/reader/readerui")
    if ok_ui then wrapShowFileManager(ReaderUI) end
end

--- The Library plugin on the file browser that is open now. The Start
-- with menu is patched once, from whichever instance inits first, so the
-- callback must not keep that instance: a reader that loaded first would
-- show the Library through a UI that has already closed.
local function liveLibrary()
    local FM = package.loaded["apps/filemanager/filemanager"]
    local ui = FM and FM.instance
    local plugin = ui and ui.library
    if plugin and plugin.onShowLibrary then return plugin end
end

--- Offer the Library in KOReader's file-browser "Start with" menu, the way
-- BookShelf does (issue #10). KOReader builds that submenu lazily in
-- FileManagerMenu:getStartWithMenuTable(), after addToMainMenu callbacks
-- have fired, so the only reliable injection point is a class-level wrap
-- of that method. The wrap is idempotent, and a no-op when the KOReader
-- menu module is unavailable (older KOReader, or the spec harness).
function Library:registerStartWithMenu()
    local ok, FMMenu = pcall(require, "apps/filemanager/filemanagermenu")
    if not ok or type(FMMenu) ~= "table" or type(FMMenu.getStartWithMenuTable) ~= "function" then
        logger.dbg("Library: FileManagerMenu not available; skipping Start with registration")
        return
    end
    if FMMenu._library_patched then return end
    FMMenu._library_patched = true
    local orig_fn = FMMenu.getStartWithMenuTable
    FMMenu.getStartWithMenuTable = function(self_fm)
        local result = orig_fn(self_fm)
        if type(result) ~= "table" or type(result.sub_item_table) ~= "table" then
            return result
        end
        local already = false
        for i, entry in ipairs(result.sub_item_table) do
            if entry.text == _("library") then already = true break end
        end
        if not already then
            table.insert(result.sub_item_table, {
                text = _("library"),
                radio = true,
                checked_func = function()
                    return G_reader_settings:readSetting("start_with") == "library"
                end,
                callback = function(touchmenu_instance)
                    G_reader_settings:saveSetting("start_with", "library")
                    if G_reader_settings.flush then G_reader_settings:flush() end
                    if touchmenu_instance then touchmenu_instance:closeMenu() end
                    -- Show the Library now (onShowLibrary just refocuses
                    -- when it is already up). The live file browser's
                    -- plugin, not the instance that first patched the menu.
                    local plugin = liveLibrary()
                    if plugin then plugin:onShowLibrary() end
                end,
            })
        end
        -- Upstream text_func only knows its own hard-coded values, so a
        -- "library" home would read as "Start with: file browser".
        -- Label ours; defer to the original for everything else.
        local orig_text_func = result.text_func
        result.text_func = function()
            if G_reader_settings:readSetting("start_with") == "library" then
                return T(_("Start with: %1"), _("library"))
            end
            return orig_text_func and orig_text_func() or ""
        end
        return result
    end
end

function Library:onDispatcherRegisterActions()
    local D = self.dispatcher or Dispatcher
    local reading = require("librarystats").dispatcherAction()
    D:registerAction(reading.id, {
        category = "none", event = reading.event, title = _(reading.title), general = true,
    })
    D:registerAction("library_show",
        { category = "none", event = "ShowLibrary", title = _("Library"), general = true })
    D:registerAction("library_highlights",
        { category = "none", event = "ShowHighlights", title = _("Highlights"), general = true })
    D:registerAction("library_search",
        { category = "none", event = "SearchLibrary", title = _("Search library"), general = true })
    D:registerAction("library_resume",
        { category = "none", event = "LibraryResume", title = _("Resume last book (Library)"), general = true })
    D:registerAction("library_rescan",
        { category = "none", event = "RescanLibrary", title = _("Rescan library"), general = true, separator = true })
    D:registerAction("library_next_in_series",
        { category = "none", event = "LibraryNextInSeries", title = _("Next in series"), reader = true })
    D:registerAction("library_prev_in_series",
        { category = "none", event = "LibraryPrevInSeries", title = _("Previous in series"), reader = true })
    D:registerAction("library_reading_presets",
        { category = "none", event = "ShowReadingPresets", title = _("Reading presets"), reader = true, separator = true })
end

--- SimpleUI's quick-action registry, when that plugin is installed.
-- A spec stub answers every field and is not a real module: it has no
-- own keys. pairs() on it is empty, so this returns nil and nothing is registered.
function Library.simpleUIModule()
    local ok, QA = pcall(require, "features/sui_quickactions")
    if not ok or type(QA) ~= "table" or type(QA.register) ~= "function" then return nil end
    local owned = false
    for key in pairs(QA) do
        if key == "register" then owned = true break end
    end
    if not owned then return nil end
    return QA
end

--- Register "Reading log" so it can sit on SimpleUI's bottom bar.
-- `QA` is the module, or nil to look it up. Safe to call more than once.
function Library:registerSimpleUIQuickAction(QA)
    if shared.sui_reading_log then return shared.sui_reading_log end
    if QA == nil then QA = Library.simpleUIModule() end
    if type(QA) ~= "table" or type(QA.register) ~= "function" then return nil end
    local Stats = require("librarystats")
    local descriptor = Stats.quickAction(function()
        local plugin = liveLibrary()
        if plugin and plugin.onShowReadingLog then return plugin:onShowReadingLog() end
        if self and self.onShowReadingLog then return self:onShowReadingLog() end
    end)
    descriptor.label = _(Stats.MENU)
    QA.register(descriptor)
    shared.sui_reading_log = descriptor
    return descriptor
end

function Library:saveSettings()
    G_reader_settings:saveSetting(SETTINGS_KEY, self.settings)
end

--- Replace library_plugin through G_reader_settings. Does not open
-- settings.reader.lua. Runs the same migrations as startup.
function Library:replaceSettings(settings)
    local Settings = require("librarysettings")
    local copy = Settings.deepCopy(settings)
    local ok, err = Settings.validate(copy)
    if not ok then return nil, err end
    require("libraryreadermenu").migrateTopTap(copy)
    if Core.migrateSettings then Core.migrateSettings(copy) end
    self.settings = copy
    self:migrateReturnSetting()
    self:migrateStartupSetting()
    for k, v in pairs(DEFAULTS) do
        if self.settings[k] == nil then self.settings[k] = v end
    end
    G_reader_settings:saveSetting(SETTINGS_KEY, self.settings)
    if G_reader_settings.flush then G_reader_settings:flush() end
    self:syncSimpleUI()
    return true
end

function Library:settingsFolder()
    local DataStorage = require("datastorage")
    return DataStorage:getSettingsDir()
end

function Library:writeSettingsBackup()
    local Settings = require("librarysettings")
    return Settings.writeBackup(Settings.ioFS(), self:settingsFolder(), self.settings, os.time())
end

function Library:backupSettingsNow(tell)
    local path, err = self:writeSettingsBackup()
    if tell then
        local InfoMessage = require("ui/widget/infomessage")
        UIManager:show(InfoMessage:new{
            text = path and _("Settings backed up.") or _("Could not back up settings."),
        })
    end
    return path, err
end

function Library:showRestoreBackup()
    local Settings = require("librarysettings")
    local fs = Settings.ioFS()
    local dir = self:settingsFolder()
    local names = Settings.sorted(fs.list(dir) or {})
    local InfoMessage = require("ui/widget/infomessage")
    if #names == 0 then
        UIManager:show(InfoMessage:new{ text = _("No settings backups yet.") })
        return
    end
    local rows, dialog = {}, nil
    for _, name in ipairs(names) do
        local stamp = name:match("(%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d)") or name
        rows[#rows + 1] = {{
            text = stamp,
            callback = function()
                UIManager:close(dialog)
                self:confirmRestoreBackup(dir .. "/" .. name)
            end,
        }}
    end
    local ButtonDialog = require("ui/widget/buttondialog")
    dialog = ButtonDialog:new{
        title = _("Restore from backup"),
        title_align = "center",
        buttons = rows,
    }
    UIManager:show(dialog)
end

function Library:confirmRestoreBackup(path)
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = _("Replace the current Library settings with this backup?"),
        ok_text = _("Restore"),
        ok_callback = function()
            local Settings = require("librarysettings")
            local data = Settings.readBackup(Settings.ioFS(), path)
            local InfoMessage = require("ui/widget/infomessage")
            if not data or not self:replaceSettings(data) then
                UIManager:show(InfoMessage:new{ text = _("That backup could not be read.") })
                return
            end
            UIManager:show(InfoMessage:new{ text = _("Settings restored. Reopen the Library to see them.") })
        end,
    })
end

function Library:confirmResetSettings()
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = _("Reset Library settings to the defaults? A backup of the current settings is saved first."),
        ok_text = _("Reset"),
        ok_callback = function()
            self:writeSettingsBackup()
            local fresh = {}
            for k, v in pairs(DEFAULTS) do fresh[k] = v end
            self:replaceSettings(fresh)
            local InfoMessage = require("ui/widget/infomessage")
            UIManager:show(InfoMessage:new{ text = _("Library settings reset. Reopen the Library to see them.") })
        end,
    })
end

function Library:settingsBackupMenu()
    return {
        text = _("Settings backup"),
        help_text = _("A copy of this plugin's settings, in KOReader's settings folder. The updater writes one before it installs a new version and keeps the last three. Back up now writes another. Restore asks you to pick a copy and confirm. Reset to defaults asks first and writes a backup before it clears the Library settings. Nothing here edits settings.reader.lua by hand."),
        sub_item_table = {
            {
                text = _("Back up now"),
                keep_menu_open = true,
                callback = function() self:backupSettingsNow(true) end,
            },
            {
                text = _("Restore from backup"),
                callback = function() self:showRestoreBackup() end,
            },
            {
                text = _("Reset to defaults"),
                callback = function() self:confirmResetSettings() end,
            },
        },
    }
end

function Library:getRoot()
    local root = self.settings.root
    if root and lfs.attributes(root, "mode") == "directory" then
        return root
    end
    return filemanagerutil.getHomeFolder() or Device.home_dir or "/"
end

function Library:sortName(mode)
    return SORT_NAMES[mode] or mode
end

----------------------------------------------------------------------------
-- Data sources
----------------------------------------------------------------------------

--- The cover browser's BookInfoManager (Project: Title's, or coverbrowser's).
function Library:getBIM()
    local bim = package.loaded["bookinfomanager"]
    if bim == nil then
        local ok, mod = pcall(require, "bookinfomanager")
        bim = ok and mod or false
        if not ok then package.loaded["bookinfomanager"] = nil end
    end
    if type(bim) == "table" and bim.getBookInfo then return bim end
    return nil
end

local function loadCalibre(path)
    local rapidjson = require("rapidjson")
    local load = rapidjson.load_calibre or rapidjson.load
    return load(path)
end

-- load_calibre keeps the fields the grid needs and drops comments. The
-- details card wants the blurb, so it reads the whole file, and only then.
local function loadCalibreFull(path)
    local rapidjson = require("rapidjson")
    if rapidjson.load then return rapidjson.load(path) end
    return loadCalibre(path)
end

--- KOReader's own folders, never scanned for books.
function Library:getSkipDirs()
    local dirs = {}
    local ok, data_dir = pcall(DataStorage.getDataDir, DataStorage)
    if ok and data_dir then table.insert(dirs, data_dir) end
    local ok2, full = pcall(DataStorage.getFullDataDir, DataStorage)
    if ok2 and full then table.insert(dirs, full) end
    local cwd = lfs.currentdir and lfs.currentdir()
    if cwd and lfs.attributes(cwd .. "/reader.lua", "mode") == "file" then
        table.insert(dirs, cwd) -- the install folder (KOReader runs from it)
    end
    return dirs
end

function Library:skipFolderList()
    local custom = self.settings.skip_folders
    if type(custom) == "table" and #custom > 0 then return custom end
    return Core.defaultSkipDirs()
end

function Library:skipFolderStamp()
    return table.concat(self:skipFolderList(), "\0"):lower()
end

--- Edit the folder-name skip list. An empty box puts the defaults back.
function Library:showSkipFoldersDialog(view)
    view = view or shared.view
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    local function save()
        local text = dialog:getInputText() or ""
        local list = Core.parseSkipFolders(text)
        self.settings.skip_folders = #list > 0 and list or nil
        self:saveSettings()
        shared.index = nil
        self:closeOverLibrary(dialog, view)
    end
    dialog = InputDialog:new{
        title = _("Folders to skip"),
        description = _("Comma-separated names. The library does not open these folders. Leave empty to restore the default list."),
        input = Core.skipFolderText(self:skipFolderList()),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() self:closeOverLibrary(dialog, view) end },
            { text = _("Save"), is_enter_default = true, callback = save },
        } },
    }
    self:showOverLibrary(dialog, view)
end

function Library:getIndex()
    local root = self:getRoot()
    local show_plain = self.settings.show_plain_text == true
    local merge_copies = self.settings.merge_copies ~= false
    local skip_stamp = self:skipFolderStamp()
    if shared.index and shared.index.opts.root == root
            and shared.index.opts.show_hidden == self.settings.show_hidden
            and shared.index.opts.show_plain == show_plain
            and shared.index.opts.merge_copies == merge_copies
            and shared.index.opts.skip_stamp == skip_stamp then
        return shared.index
    end
    local DocSettings = require("docsettings")
    local ReadHistory = require("readhistory")
    shared.index = Index.new{
        root = root,
        show_hidden = self.settings.show_hidden,
        show_plain = show_plain,
        merge_copies = merge_copies,
        skip_stamp = skip_stamp,
        max_depth = self.settings.max_depth,
        cache_file = DataStorage:getSettingsDir() .. "/library_index.lua",
        fs = lfs,
        is_book = Core.makeIsBook(function(path) return DocumentRegistry:hasProvider(path) end,
            { plain = show_plain }),
        skip_dirs = self:getSkipDirs(),
        skip_dir_names = self:skipFolderList(),
        lower = util.stringLower,
        bim = self:getBIM(),
        docsettings = DocSettings,
        history = ReadHistory,
        calibre_load = loadCalibre,
        calibre_load_full = loadCalibreFull,
        extra_calibre_dirs = { G_reader_settings:readSetting("inbox_dir") },
        clock = function() return require("ui/time").to_s(require("ui/time").now()) end,
        -- Only the open book's live statistics. Every other book's time
        -- left comes from its sidecar, already read while indexing. The
        -- index caches this and never calls it while painting a tile.
        stats_for = function(path) return self:readingStatsFor(path) end,
    }
    shared.index.needs_build = true
    return shared.index
end

--- Build or refresh the index. `force` ignores the disk cache.
function Library:ensureIndex(force)
    local index = self:getIndex()
    force = force or index.force_next
    if index.needs_build or force then
        index.force_next = nil
        local ok, err = pcall(index.build, index, force)
        if not ok then
            logger.warn("Library: index build failed:", err)
        end
        index.needs_build = false
        logger.info("Library: index", index.stats)
    end
    return index
end

function Library:getBooks()
    return self:ensureIndex().books
end

--- Collections as groups: { kind="collections", name=, books= }.
function Library:getCollections()
    local ok, ReadCollection = pcall(require, "readcollection")
    if not ok or not ReadCollection.coll then return {} end
    if ReadCollection._read then pcall(ReadCollection._read, ReadCollection) end
    local index = self:ensureIndex()
    local names = {}
    for name in pairs(ReadCollection.coll) do table.insert(names, name) end
    local settings = ReadCollection.coll_settings or {}
    table.sort(names, function(a, b)
        local oa = settings[a] and settings[a].order or math.huge
        local ob = settings[b] and settings[b].order or math.huge
        if oa ~= ob then return oa < ob end
        return a < b
    end)
    local groups = {}
    for _i, name in ipairs(names) do
        local items = ReadCollection.getOrderedCollection and ReadCollection:getOrderedCollection(name) or {}
        local books = {}
        for _, item in ipairs(items) do
            local book = item.file and index:recordFor(item.file)
            if book then table.insert(books, book) end
        end
        local title = name
        if name == ReadCollection.default_collection_name then
            local fmc = self.ui.collections
            title = fmc and fmc.getCollectionTitle and fmc:getCollectionTitle(name) or _("Favorites")
        end
        table.insert(groups, { kind = "collections", name = title, books = books })
    end
    return groups
end

----------------------------------------------------------------------------
-- Showing the Library
----------------------------------------------------------------------------

function Library:newView()
    local LibraryView = require("libraryview")
    local prefs = Core.viewPrefs(self.settings, "books")
    return LibraryView:new{
        plugin = self,
        cols = self.settings.columns,
        view_mode = Core.viewMode(self.settings.view),
        layout_button = Core.layoutButton(self.settings),
        filter = prefs and prefs.filter or "all",
        show_continue = self.settings.show_continue ~= false,
        home_widgets = self.settings.home_widgets,
        widget_covers = require("librarywidgets").coverMode(self.settings),
        top_row = Core.topRow(self.settings.top_row),
        sort = self.settings.sort,
        debounce_s = (self.settings.debounce_ms or 150) / 1000,
        barely_threshold = Core.barelyThreshold(self.settings.barely_threshold),
        rounded_keyboard = Core.roundedKeyboard(self.settings),
        use_koreader_keyboard = Core.useKoreaderKeyboard(self.settings),
        show_clock = Core.showClock(self.settings),
        show_battery = Core.showBattery(self.settings),
        status_style = self:statusStyleId(),
        status_bar_size = require("librarystatus").barSize(self.settings),
        show_scrubber = Core.showScrubber(self.settings),
        filter_expands = Core.filterExpands(self.settings),
        az_layout = Core.azLayout(self.settings),
        az_style = Core.azStyle(self.settings),
        library_only = Core.libraryOnlyMode(self.settings),
        letter_keeps_shelf = Core.letterKeepsShelf(self.settings),
        tab_row = Core.tabRow(self.settings.tab_row),
        fuzzy_search = Core.fuzzySearch(self.settings),
        search_suggestions = self.settings.search_suggestions ~= false,
        timing = self:timer(),
    }
end

--- The "Timing log" (librarytiming.lua): one per run, remade when it is
-- turned on or off. Lines go to library_timing.log in KOReader's folder
-- (on a Kindle, koreader/library_timing.log on the USB drive).
function Library:timingLogPath()
    local dir = DataStorage:getDataDir()
    return (type(dir) == "string" and dir or ".") .. "/library_timing.log"
end

function Library:timer()
    local on = self.settings.timing_log == true
    if shared.timer and shared.timer.enabled == on then return shared.timer end
    local time = require("ui/time")
    local path = self:timingLogPath()
    shared.timer = Timing.new{
        enabled = on,
        clock = function() return time.to_s(time.now()) end,
        write = function(line)
            logger.info("Library timing:", line)
            local f = io.open(path, "a")
            if f then f:write(line, "\n"); f:close() end
        end,
    }
    return shared.timer
end

----------------------------------------------------------------------------
-- Per-shelf memory: layout, sort and filter (see Core.viewPrefs)
----------------------------------------------------------------------------

--- What `key` should show, or nil when "Remember layout for each shelf" is off.
function Library:viewPrefs(key)
    return Core.viewPrefs(self.settings, key)
end

--- A layout, sort or filter was changed at `key`. With the memory off, the
-- layout and sort are global (as before) and the filter is not kept.
function Library:rememberViewPref(key, field, value)
    local changed
    if Core.rememberViews(self.settings) then
        changed = Core.rememberViewPref(self.settings, key, field, value)
    elseif field ~= "filter" and self.settings[field] ~= value then
        self.settings[field] = value
        changed = true
    end
    if changed then self:saveSettings() end
end

function Library:resetViewPrefs(key)
    Core.resetViewPrefs(self.settings, key)
    self:saveSettings()
end

----------------------------------------------------------------------------
-- Series navigation and resume
----------------------------------------------------------------------------

--- The open book's record and its series, in reading order.
function Library:currentSeries()
    local doc = self.ui.document
    if not doc or not doc.file then return nil end
    local index = self:ensureIndex()
    local current = index.by_path[doc.file] or index:recordFor(doc.file)
    if not current or not current.series then return nil, nil, current end
    local books = Core.seriesBooks(index.books, current.series, collate)
    local found = false
    for _, b in ipairs(books) do if b.path == current.path then found = true; break end end
    if not found then -- opened from outside the Library folder
        table.insert(books, current)
        books = Core.seriesOrder(books, collate)
    end
    return books, current.series, current
end

--- The book Next (dir = 1) or Previous (dir = -1) in series would open.
function Library:seriesTarget(dir)
    local books, _series, current = self:currentSeries()
    if not books then return nil, current end
    return Core.seriesNeighbour(books, current, dir,
        { skip_finished = self.settings.series_skip_finished ~= false }), current
end

--- "3 · Title" for menus and messages.
function Library:seriesLabel(book)
    local n = Core.seriesNumber(book.series_index)
    return (n and (n .. " · ") or "") .. (book.title or book.name)
end

function Library:openInSeries(dir)
    if not self.ui.document then
        self:showOverLibrary(InfoMessage:new{ text = _("Open a book first."), timeout = 2 })
        return true
    end
    local target, current = self:seriesTarget(dir)
    if not target then
        local text
        if not (current and current.series) then
            text = _("This book is not part of a series.")
        elseif dir > 0 then
            text = T(_("“%1” is the last book of %2."), current.title or current.name, current.series)
        else
            text = T(_("“%1” is the first book of %2."), current.title or current.name, current.series)
        end
        self:showOverLibrary(InfoMessage:new{ text = text, timeout = 3 })
        return true
    end
    logger.info("Library: series", dir > 0 and "next" or "previous", "->", target.path)
    filemanagerutil.openFile(self.ui, target.path)
    return true
end

function Library:onLibraryNextInSeries() return self:openInSeries(1) end
function Library:onLibraryPrevInSeries() return self:openInSeries(-1) end

--- Open the most recently read book that is not finished, at its saved position.
function Library:onLibraryResume()
    local book = Core.resumeBook(self:getBooks())
    if not book then
        self:showOverLibrary(InfoMessage:new{ text = _("No book in progress."), timeout = 2 })
        return true
    end
    if self.ui.document and self.ui.document.file == Core.openPath(book) then return true end
    self:openBook(Core.openPath(book), shared.view)
    return true
end

--- True when Open Library / startup / return should paint the Reading log.
-- A grid request, or a search, stays on the book grid. prefer_log is the
-- one-shot set when Reading log was asked for from inside a book.
function Library:wantsReadingLog(focus_search, opts)
    opts = type(opts) == "table" and opts or {}
    if opts.grid or focus_search or Core.libraryOnlyMode(self.settings) then return false end
    if shared.prefer_log then return true end
    return require("librarystats").homePage(self.settings) == "reading_log"
end

function Library:closeReadingLog()
    local log = shared.log
    if not log then return end
    shared.log = nil
    if UIManager and UIManager.close then UIManager:close(log) end
end

function Library:onReadingLogClosed(log)
    if shared.log == log then shared.log = nil end
end

function Library:noteBestStreak(summary)
    if type(summary) ~= "table" then return end
    local Stats = require("librarystats")
    local best = Stats.rememberBest(self.settings.reading_log_best, summary.streak, summary.best)
    summary.saved_best = best
    if best > (tonumber(self.settings.reading_log_best) or 0) then
        self.settings.reading_log_best = best
        self:saveSettings()
    end
end

function Library:refreshOpenLog()
    local log = shared.log
    if log and not log._closed and log.reload then log:reload() end
end

--- Books in progress, for the Reading log's Continue reading row.
function Library:continueBooks(n)
    local ok, books = pcall(function() return self:getBooks() end)
    if not ok or type(books) ~= "table" then return {} end
    return require("librarycore").continueReading(books, n or 4)
end

function Library:showReadingLog(opts)
    opts = type(opts) == "table" and opts or {}
    if self.ui and self.ui.document then
        shared.prefer_log = true
        return self:leaveBook(false)
    end
    if shared.view then
        local view = shared.view
        shared.view = nil
        if UIManager and UIManager.close then UIManager:close(view) end
    end
    if shared.log and not shared.log._closed then
        if shared.log.reload then shared.log:reload() end
        if opts.full and UIManager.setDirty then UIManager:setDirty(shared.log, "full") end
        return true
    end
    local ok_index, err = pcall(function()
        if not shared.index or shared.index.needs_build then self:ensureIndex()
        else self:refreshReadingState() end
    end)
    if not ok_index then logger.warn("Library: reading log index:", err) end
    local ReadingLog = require("libraryreadinglog")
    local view = ReadingLog:new{ plugin = self }
    shared.log = view
    if opts.full then
        UIManager:show(view, "full")
    else
        UIManager:show(view)
    end
    return true
end

--- The Reading Log plugin (stevenzamora1/reading-log), if this KOReader
-- has loaded it. Its dashboard is the ReadingLogDashboard event.
function Library:findReadingLogPlugin()
    local function take(ui)
        local plugin = ui and ui.readinglog
        if type(plugin) == "table" and type(plugin.onReadingLogDashboard) == "function" then
            return plugin
        end
    end
    local plugin = take(self.ui)
    if plugin then return plugin end
    local FM = package.loaded["apps/filemanager/filemanager"]
    plugin = take(FM and FM.instance)
    if plugin then return plugin end
    local RUI = package.loaded["apps/reader/readerui"]
    return take(RUI and RUI.instance)
end

function Library:showReadingLogToast(text)
    if type(text) ~= "string" or text == "" then return end
    local shown = false
    local ok, Notification = pcall(require, "ui/widget/notification")
    if ok and Notification then
        local note_ok = pcall(function()
            UIManager:show(Notification:new{ text = text, timeout = 3 })
        end)
        shown = note_ok
    end
    if not shown then
        UIManager:show(InfoMessage:new{ text = text, timeout = 3 })
    end
end

function Library:openReadingLogPlugin()
    local plugin = self:findReadingLogPlugin()
    if not plugin then return false end
    local ok, result = pcall(plugin.onReadingLogDashboard, plugin)
    return ok and result ~= false
end

function Library:dispatchReadingLogEvent(event)
    local Stats = require("librarystats")
    event = Stats.actionEvent({ reading_log_action = event })
    if not event then return false end
    local ui = self.ui
    if not (ui and ui.handleEvent) then
        local FM = package.loaded["apps/filemanager/filemanager"]
        ui = FM and FM.instance
    end
    if not (ui and ui.handleEvent) then return false end
    local ok, handled = pcall(function()
        return ui:handleEvent(Event:new(event))
    end)
    return ok and handled ~= false
end

--- Open the provider the reader chose. False means show the built-in page.
-- A missing plugin or action is a short note, then the built-in page.
function Library:openChosenReadingLog()
    local Stats = require("librarystats")
    local route = Stats.route(self.settings, {
        readinglog = self:findReadingLogPlugin() ~= nil,
        action_ok = Stats.actionEvent(self.settings) ~= nil,
    })
    if route.target == "readinglog" then
        if self:openReadingLogPlugin() then return true end
        self:showReadingLogToast(Stats.READINGLOG_MISSING)
        return false
    end
    if route.target == "action" then
        if self:dispatchReadingLogEvent(route.event) then return true end
        self:showReadingLogToast(Stats.ACTION_MISSING)
        return false
    end
    if route.toast then self:showReadingLogToast(route.toast) end
    return false
end

--- Dispatcher event ShowHighlights, the ☰ entry, and the ☰ → Library item.
function Library:onShowHighlights()
    local Highlights = require("libraryhighlights")
    return Highlights.show(self)
end

--- Dispatcher event ShowReadingLog, the ☰ entry, and the grid's Log button.
function Library:onShowReadingLog()
    if self:openChosenReadingLog() then return true end
    return self:showReadingLog({ full = true })
end

--- The Reading log's Library button. Always the book grid, even when the
-- Reading log is the home page.
function Library:onOpenLibraryGrid()
    return self:onShowLibrary(false, { grid = true, full = true })
end

function Library:onShowLibrary(focus_search, opts)
    opts = type(opts) == "table" and opts or {}
    if self:wantsReadingLog(focus_search, opts) then
        shared.prefer_log = nil
        if self:openChosenReadingLog() then return true end
        return self:showReadingLog(opts)
    end
    shared.prefer_log = nil
    self:closeReadingLog()
    if shared.view then
        local shelf = shared.open_shelf
        shared.open_shelf = nil
        if shelf and shared.view.openNamedShelf then
            shared.view:openNamedShelf(shelf.kind, shelf.name)
        elseif focus_search then
            shared.view:focusSearch()
        end
        if opts.full and UIManager.setDirty then
            UIManager:setDirty(shared.view, "full")
        end
        return true
    end
    if self.ui.document then return self:leaveBook(focus_search) end
    local timer = self:timer()
    timer:start("open", true)
    local index = self:getIndex()
    local first = index.needs_build
    local function show()
        local view = self:newView()
        shared.view = view
        -- "full" is the one flashing refresh for a Colorsoft that would
        -- otherwise ghost the file browser we just covered.
        if opts.full then
            UIManager:show(view, "full")
        else
            UIManager:show(view)
        end
        if focus_search then UIManager:nextTick(function() view:focusSearch() end) end
    end
    if index.needs_build then
        if opts.full then
            -- Do not forceRePaint here. The file browser is already on the
            -- stack; a paint now would be the flash we are avoiding.
            self:ensureIndex()
        else
            local msg = InfoMessage:new{ text = _("Loading library…") }
            UIManager:show(msg)
            UIManager:forceRePaint()
            self:ensureIndex()
            UIManager:close(msg)
        end
    else
        -- Cheap refresh of reading state and history order.
        self:refreshReadingState()
    end
    timer:arm("open", first and "first" or nil)
    local shelf = shared.open_shelf
    shared.open_shelf = nil
    -- back from a book: where the Library was (a shelf or search asked for wins)
    local spot = self:takeReturnSpot()
    show()
    if shelf and shared.view and shared.view.openNamedShelf then
        shared.view:openNamedShelf(shelf.kind, shelf.name)
    elseif spot and not focus_search and shared.view and shared.view.restoreReturn then
        shared.view:restoreReturn(spot)
    end
    return true
end

--- From inside a book: close it the way KOReader's file browser button does
-- (progress, settings and history saved), then open the Library over the
-- file browser. The file browser's copy of the plugin picks up `after_book`.
function Library:leaveBook(focus_search)
    local ui = self.ui
    local file = ui.document.file
    shared.after_book = focus_search and "search" or "show"
    ui:onClose()
    ui:showFileManager(file)
    if shared.return_pending then
        -- The showFileManager hook did not paint (this ui:showFileManager is
        -- not the patched class method). Paint before we return.
        local FileManager = package.loaded["apps/filemanager/filemanager"]
        local lib = FileManager and FileManager.instance and FileManager.instance.library or self
        if lib and lib.finishReturn and not (lib.ui and lib.ui.document) then
            lib:finishReturn()
        end
    elseif shared.after_book then
        -- The file browser was already there, and nothing queued a return
        -- (hooks not installed). Same hand-off as before.
        local FileManager = package.loaded["apps/filemanager/filemanager"]
        local lib = FileManager and FileManager.instance and FileManager.instance.library
        shared.after_book = nil
        if lib then UIManager:nextTick(function() lib:onShowLibrary(focus_search) end) end
    end
    return true
end

function Library:onSearchLibrary()
    return self:onShowLibrary(true)
end

function Library:onRescanLibrary()
    self:ensureIndex(true)
    local index = shared.index
    self:showOverLibrary(InfoMessage:new{
        text = T(_("Library rescanned: %1 books."), #index.books),
        timeout = 2,
    })
    if shared.view then shared.view:refreshData() end
    return true
end

--- "Receive books over Wi-Fi" (#44): a short-lived LAN upload page with a
-- random token URL, shown as a QR dialog (librarytransfer.lua). Books land
-- in the Library folder. Prompts to turn Wi-Fi on when it is off.
function Library:openTransfer(view)
    view = view or shared.view
    if Device:hasWifiToggle() then
        local ok, NetworkMgr = pcall(require, "ui/network/manager")
        if ok and NetworkMgr and NetworkMgr.isWifiOn and not NetworkMgr:isWifiOn() then
            local ConfirmBox = require("ui/widget/confirmbox")
            self:showOverLibrary(ConfirmBox:new{
                text = _("Wi-Fi is off. Turn it on to receive books?"),
                ok_text = _("Turn on Wi-Fi"),
                ok_callback = function()
                    local done = function() self:openTransfer(view) end
                    if NetworkMgr.turnOnWifi then NetworkMgr:turnOnWifi(done)
                    elseif NetworkMgr.requestToTurnOnWifi then NetworkMgr:requestToTurnOnWifi(done) end
                end,
                cancel_text = _("Cancel"),
            }, view)
            return false
        end
    end
    local Transfer = require("librarytransfer")
    local dialog, err = Transfer.showDialog(self, view)
    if not dialog then
        self:showOverLibrary(InfoMessage:new{
            text = T(_("Could not start the Wi-Fi receiver: %1"), tostring(err)),
            timeout = 3,
        }, view)
        return false
    end
    return true
end

function Library:onViewClosed(view)
    if shared.view == view then shared.view = nil end
end

----------------------------------------------------------------------------
-- Controls panel (librarycontrols.lua, loaded on first use)
----------------------------------------------------------------------------

function Library:controlsEnabled()
    if Core.libraryOnlyMode(self.settings) then return false end
    return self.settings.controls_panel ~= false and Device:isTouchDevice()
end

function Library:openControls()
    if shared.controls or not self:controlsEnabled() then return false end
    local Controls = require("librarycontrols")
    local panel = Controls:new{ plugin = self }
    shared.controls = panel
    self:showOverLibrary(panel, shared.view, "ui")
    return true
end

function Library:onControlsClosed(panel)
    if shared.controls == panel then shared.controls = nil end
    self:scheduleLibraryFlash(shared.view)
end

-- Handlers that dismiss a dialog. Each one is wrapped so it returns true:
-- KOReader drops an event the top widget does not consume only after
-- offering it to is_always_active widgets, and the Library is one of
-- those while the search keyboard is up. A Back or a tap that already
-- closed the menu would then close the Library or hit a file-browser zone.
local OVERLAY_HANDLERS = {
    "onClose", "onTapClose", "onTapCloseAllMenus", "onBack", "onSwipe", "onTap",
}

--- After a dialog over the Library has closed, repaint the Library and
-- flash the whole screen. `nextTick` runs at the start of the next frame,
-- before that frame's repaint, so a refresh queued there is merged with
-- the dialog's own regional refresh and can lose. `tickAfterNext` (via
-- libraryreadermenu.afterPanelClose) waits until that repaint has been
-- consumed. One flash is enough when several closes land in the same turn.
function Library:scheduleLibraryFlash(view)
    view = view or shared.view
    if type(view) ~= "table" or view._closed then return end
    if type(view.flashOverlay) ~= "function" then return end
    if view._library_flash_pending then return end
    view._library_flash_pending = true
    local function flash()
        view._library_flash_pending = nil
        if view._closed or type(view.flashOverlay) ~= "function" then return end
        view:flashOverlay()
    end
    local ok, RM = pcall(require, "libraryreadermenu")
    if ok and type(RM) == "table" and type(RM.afterPanelClose) == "function" then
        local how = RM.afterPanelClose(UIManager, flash)
        if how == "tickAfterNext" or how == "nextTick" or how == "now" then return end
        -- A spec stub answered. The flash was not scheduled.
        view._library_flash_pending = true
    end
    if type(UIManager.tickAfterNext) == "function" then
        UIManager:tickAfterNext(flash)
    elseif type(UIManager.nextTick) == "function" then
        UIManager:nextTick(function()
            if type(UIManager.nextTick) == "function" then UIManager:nextTick(flash) else flash() end
        end)
    else
        flash()
    end
end

function Library:flashLibraryOverlay(view)
    self:scheduleLibraryFlash(view or shared.view)
end

--- Any window closed while the Library is showing schedules the full
-- flash, including KOReader's own menu and notices this plugin did not
-- build. The closed window's setDirty(nil) would otherwise refresh the
-- framebuffer without painting the Library.
function Library:installCloseGuard(ui)
    ui = ui or UIManager
    if type(ui) ~= "table" or ui._library_close_guard or type(ui.close) ~= "function" then return end
    ui._library_close_guard = true
    local orig = ui.close
    ui.close = function(self_ui, widget, ...)
        local view = shared.view
        local shown = type(self_ui.isWidgetShown) == "function" and self_ui.isWidgetShown or nil
        local function up(w)
            return w and shown and shown(self_ui, w) and true or false
        end
        local library_up = view and not view._closed and up(view)
        local closing_overlay = library_up and widget and widget ~= view and up(widget)
        orig(self_ui, widget, ...)
        if not closing_overlay or view._closed or not up(view) then return end
        view._overlay_just_closed = true
        local function clear()
            if view then view._overlay_just_closed = nil end
        end
        if type(self_ui.nextTick) == "function" then
            self_ui:nextTick(clear)
        end
        local plugin = view.plugin
        if plugin and type(plugin.scheduleLibraryFlash) == "function" then
            plugin:scheduleLibraryFlash(view)
        end
    end
end

--- Make every dismiss path of `widget` consume the event, and flash the
-- Library once the widget's own close refresh has run.
function Library:keepLibraryOnClose(widget, view)
    if type(widget) ~= "table" or widget._library_guarded then return end
    widget._library_guarded = true
    view = view or shared.view
    local plugin = self
    for i = 1, #OVERLAY_HANDLERS do
        local name = OVERLAY_HANDLERS[i]
        local orig = widget[name]
        if type(orig) == "function" then
            widget[name] = function(w, ...)
                orig(w, ...)
                return true
            end
        end
    end
    local orig_cw = widget.onCloseWidget
    widget.onCloseWidget = function(w)
        if type(orig_cw) == "function" then orig_cw(w) end
        if view and not view._closed then plugin:scheduleLibraryFlash(view) end
    end
end

--- Show `widget` over the Library. Button callbacks, tap outside, Back
-- and a swipe all leave the Library on top.
function Library:showOverLibrary(widget, view, refreshtype, refreshregion)
    if not widget then return end
    self:installCloseGuard(UIManager)
    self:keepLibraryOnClose(widget, view or shared.view)
    UIManager:show(widget, refreshtype, refreshregion)
    return widget
end

--- KOReader's file-browser menu, opened from the Library (top swipe, or
-- the gesture action). Its Back, swipe and tap-outside handlers do not
-- consume the event, and closing it refreshes with setDirty(nil).
function Library:guardHostMenu(menu)
    self:installCloseGuard(UIManager)
    local container = menu and menu.menu_container
    if type(container) ~= "table" then return end
    self:keepLibraryOnClose(container, shared.view)
    local touch = container[1]
    if type(touch) == "table" then self:keepLibraryOnClose(touch, shared.view) end
end

--- Close a dialog or card over the Library and flash the whole screen
-- once the dialog's own refresh has been painted.
function Library:closeOverLibrary(widget, view)
    if widget and UIManager.close then UIManager:close(widget) end
    self:scheduleLibraryFlash(view or shared.view)
end

--- Send a KOReader event (night mode, rotation) to the file browser or reader.
function Library:sendUIEvent(ev)
    if self.ui and self.ui.handleEvent then
        self.ui:handleEvent(ev)
    else
        UIManager:broadcastEvent(ev)
    end
end

--- The Library plugin of whatever is on screen now (the file browser is
-- rebuilt when it rotates).
local function currentLibrary(fallback)
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local ui = (ReaderUI and ReaderUI.instance) or (FileManager and FileManager.instance)
    return ui and ui.library or fallback
end

--- Rotate 90° clockwise and bring the Library back where it was: it is laid
-- out for one screen size, so it is rebuilt.
function Library:rotateLibrary()
    return self:rotateForEvent(Event:new("IterateRotation"))
end

--- Apply a file-browser rotation (a two-finger swipe bound to rotate, or
-- the Controls button) and rebuild the Library for the new screen size.
-- In a book the Library is not on screen, so the event is only forwarded.
function Library:rotateForEvent(event)
    if self.ui and self.ui.document then
        self:sendUIEvent(event)
        return true
    end
    local view = shared.view
    local state = view and view.placeState and view:placeState()
    if view then UIManager:close(view) end
    self:sendUIEvent(event)
    UIManager:nextTick(function()
        local lib = currentLibrary(self)
        if not (lib and lib.onShowLibrary) then return end
        lib:onShowLibrary()
        if state and shared.view and shared.view.restorePlace then
            shared.view:restorePlace(state)
        end
    end)
    return true
end

function Library:controlsMenu()
    return {
        text = _("Controls panel (swipe down from the top right)"),
        help_text = _("In the Library, swipe down from the top right (the right half of the top of the screen) for brightness, warmth, Wi-Fi, night mode, the cover sleep screen, rotation and sleep. A slightly diagonal pull still opens it. You can also tap the clock or battery in the header, or choose Controls in the Library's ☰ menu. Swipe up or tap outside the panel to close it. Controls your device does not have are left out."),
        enabled_func = function() return Device:isTouchDevice() end,
        checked_func = function() return self.settings.controls_panel ~= false end,
        callback = function()
            self.settings.controls_panel = self.settings.controls_panel == false
            self:saveSettings()
        end,
    }
end

--- Re-read sidecars that changed and history order (cheap, mtime-based).
function Library:refreshReadingState()
    local index = shared.index
    if not index or index.needs_build then return end
    -- A rebuild with a warm cache only stats files and reads changed sidecars.
    local ok, err = pcall(index.build, index, false)
    if not ok then logger.warn("Library: refresh failed:", err) end
end

--- This KOReader run, so a saved return spot is never used after a restart.
local has_ffi, ffi = pcall(require, "ffi")
local function runId()
    if shared.run_id then return shared.run_id end
    local ok, pid = pcall(function()
        if not has_ffi then error("no ffi") end
        pcall(ffi.cdef, "int getpid(void);")
        return tonumber(ffi.C.getpid())
    end)
    shared.run_id = ok and pid or tostring(shared)
    return shared.run_id
end
Library.runId = runId

--- Remember where the Library was, to come back there after the book.
-- Kept in memory and in the settings (the file browser and this plugin
-- are re-created when a book closes).
function Library:saveReturnSpot(view, path)
    if not (view and view.returnState) then return end
    local spot = Core.returnSpot(view:returnState(path), runId())
    shared.return_spot = spot
    self.settings.return_spot = spot
    self:saveSettings()
end

--- The spot to come back to, once. Nil after a fresh start.
function Library:takeReturnSpot()
    local spot = shared.return_spot
    if not Core.returnSpotUsable(spot, runId()) then spot = self.settings.return_spot end
    shared.return_spot = nil
    if self.settings.return_spot ~= nil then
        self.settings.return_spot = nil
        self:saveSettings()
    end
    if Core.returnSpotUsable(spot, runId()) then return spot end
    return nil
end

function Library:openBook(path, view)
    shared.reopen = true
    self:saveReturnSpot(view, path)
    filemanagerutil.openFile(self.ui, path, function()
        if view then UIManager:close(view) end
    end)
end

--- The dialog a long-press used to open: reading status, Show folder,
-- Book information and Open. The details card keeps it on More.
function Library:showBookDialog(book, view)
    local BookList = require("ui/widget/booklist")
    local file = Core.openPath(book)
    local dialog
    local function close() self:closeOverLibrary(dialog, view) end
    local function after_status_change()
        close()
        if BookList.resetBookInfoCache then BookList.resetBookInfoCache(file) end
        if shared.index then shared.index:refreshBook(file) end
        if view then view:refreshData() end
    end
    local been_opened = BookList.hasBookBeenOpened(file)
    local doc_settings_or_file = been_opened and BookList.getDocSettings(file) or file
    local bim = self:getBIM()
    local props = bim and bim.getDocProps and bim:getDocProps(file) or nil
    local buttons = {
        filemanagerutil.genStatusButtonsRow(doc_settings_or_file, after_status_change),
        {},
        {
            filemanagerutil.genShowFolderButton(file, function()
                close()
                if view then UIManager:close(view) end
            end),
            filemanagerutil.genBookInformationButton(doc_settings_or_file, props, close),
        },
        {
            {
                text = _("Open"),
                callback = function()
                    close()
                    self:openBook(file, view)
                end,
            },
        },
    }
    local in_want = self:inWantToRead(file)
    table.insert(buttons, #buttons, {
        {
            text = _(Core.wantToReadLabel(in_want)),
            callback = function()
                close()
                self:toggleWantToRead(book, view)
            end,
        },
    })
    dialog = ButtonDialog:new{
        title = book.title .. (book.authors and book.authors[1] and ("\n" .. book.authors[1]) or ""),
        title_align = "center",
        buttons = buttons,
    }
    self:showOverLibrary(dialog, view)
end

--- Plain blurb for the details card. Calibre, the sidecar and book info come
-- first; the file itself is opened only when those have nothing. Not called
-- while the grid is built.
function Library:fileDescription(path)
    local doc = self.ui and self.ui.document
    if doc and doc.file == path then
        -- The book is already open: read its props, don't open it a second time.
        if doc.getProps then
            local ok, props = pcall(doc.getProps, doc)
            if ok and type(props) == "table" then return props.description end
        end
        return nil
    end
    if not DocumentRegistry.openDocument then return nil end
    local ok, opened = pcall(DocumentRegistry.openDocument, DocumentRegistry, path)
    if not ok or not opened then return nil end
    local props
    pcall(function() props = opened:getProps() end)
    pcall(function() opened:close() end)
    if type(props) == "table" then return props.description end
    return nil
end

function Library:loadDescription(book)
    if not book or type(book.path) ~= "string" then return nil end
    local candidates = {}
    local index = shared.index
    if index and index.descriptionCandidates then
        local ok, list = pcall(index.descriptionCandidates, index, book.path)
        if ok and type(list) == "table" then candidates = list end
    end
    local file_text
    if not Core.firstDescription(candidates) then
        local ok, raw = pcall(self.fileDescription, self, book.path)
        if ok then file_text = raw end
    end
    return Core.descriptionFrom(candidates, file_text)
end

--- Seconds-per-page for the book that is open, from KOReader's statistics
-- plugin. Nil for every other path, and nil when that plugin has no
-- measurement yet. Not a guess, and not a database query.
function Library:readingStatsFor(path)
    local ui = self.ui
    local stats = ui and ui.statistics
    local doc = ui and ui.document
    if type(path) ~= "string" or not stats or not doc or doc.file ~= path then
        return nil
    end
    local data = type(stats.data) == "table" and stats.data or {}
    local out = {}
    local avg = tonumber(stats.avg_time) or tonumber(data.avg_time)
    if avg and avg > 0 then out.avg_time = avg end
    local total = tonumber(stats.total_read_time) or tonumber(data.total_read_time)
    local pages = tonumber(stats.total_read_pages) or tonumber(data.total_read_pages)
    if total and total > 0 then out.total_read_time = total end
    if pages and pages > 0 then out.total_read_pages = pages end
    if out.avg_time or (out.total_read_time and out.total_read_pages) then return out end
    return nil
end

function Library:readCollection()
    local ok, RC = pcall(require, "readcollection")
    if not ok or type(RC) ~= "table" then return nil end
    if type(RC._read) == "function" then pcall(RC._read, RC) end
    return RC
end

function Library:inWantToRead(path)
    local RC = self:readCollection()
    if not RC or type(path) ~= "string" then return false end
    local name = Core.WANT_TO_READ
    if type(RC.isFileInCollection) == "function" then
        local ok, yes = pcall(RC.isFileInCollection, RC, path, name)
        if ok then return yes and true or false end
    end
    return Core.bookInCollection(RC.coll, path, name)
end

--- Add or remove `path` from the Want to Read collection. Uses KOReader's
-- collections API when it is there. Returns true when the call landed.
function Library:setWantToRead(path, want)
    local RC = self:readCollection()
    if not RC or type(path) ~= "string" or path == "" then return false end
    local name = Core.WANT_TO_READ
    want = want and true or false
    if want then
        if type(RC.coll) == "table" and RC.coll[name] == nil and type(RC.addCollection) == "function" then
            pcall(RC.addCollection, RC, name)
        end
        if type(RC.addItem) == "function" then
            return pcall(RC.addItem, RC, path, name) and true or false
        end
    elseif type(RC.removeItem) == "function" then
        return pcall(RC.removeItem, RC, path, name) and true or false
    end
    if type(RC.coll) == "table" then
        Core.setCollectionMembership(RC.coll, path, name, want)
        if type(RC.write) == "function" then pcall(RC.write, RC) end
        return true
    end
    return false
end

--- Flip Want to Read and redraw the library. Returns the new membership,
-- or nil when the collections API could not take the change.
function Library:toggleWantToRead(book, view)
    if not book or type(book.path) ~= "string" then return nil end
    local want = not self:inWantToRead(book.path)
    if not self:setWantToRead(book.path, want) then return nil end
    if view and view.refreshData then pcall(view.refreshData, view) end
    return want
end

function Library:collectionNames(path)
    local ok, groups = pcall(self.getCollections, self)
    if not ok or type(groups) ~= "table" then return {} end
    return Core.collectionNames(path, groups)
end

--- The open book, from the index when we have it.
function Library:currentBook()
    local doc = self.ui and self.ui.document
    if not doc or type(doc.file) ~= "string" then return nil end
    local index = shared.index
    if not index then
        local ok, idx = pcall(self.ensureIndex, self)
        if ok then index = idx end
    end
    if index then
        local book = index.by_path and index.by_path[doc.file]
        if not book and index.recordFor then
            local ok, rec = pcall(index.recordFor, index, doc.file)
            if ok then book = rec end
        end
        if book then return book end
    end
    local name = doc.file:match("[^/]+$") or doc.file
    return { path = doc.file, name = name, title = Core.stem(name), status = "reading" }
end

--- Write status the way the file browser's status buttons do, then refresh.
function Library:setReadingStatus(book, status, view)
    if not book or type(book.path) ~= "string" then return end
    local file = Core.openPath(book)
    local BookList = require("ui/widget/booklist")
    local handle = file
    local summary = { status = status }
    if BookList.hasBookBeenOpened and BookList.hasBookBeenOpened(file) and BookList.getDocSettings then
        handle = BookList.getDocSettings(file)
        if handle.readSetting then
            local existing = handle:readSetting("summary")
            if type(existing) == "table" then
                existing.status = status
                summary = existing
            end
        end
    end
    filemanagerutil.saveSummary(handle, summary)
    if BookList.setBookInfoCacheProperty then
        BookList.setBookInfoCacheProperty(file, "status", status)
    end
    if BookList.resetBookInfoCache then BookList.resetBookInfoCache(file) end
    book.status = status
    if shared.index and shared.index.refreshBook then
        pcall(shared.index.refreshBook, shared.index, file)
    end
    if view and view.refreshData then view:refreshData() end
end

--- The summary table KOReader keeps for a book ({} when none yet), and
-- the handle saveSummary wants: the DocSettings when the book has been
-- opened, the file path otherwise. Same pattern as setReadingStatus.
function Library:bookSummary(book)
    local file = Core.openPath(book)
    local BookList = require("ui/widget/booklist")
    local handle = file
    local summary = {}
    if BookList.hasBookBeenOpened and BookList.hasBookBeenOpened(file) and BookList.getDocSettings then
        handle = BookList.getDocSettings(file)
        if handle.readSetting then
            local existing = handle:readSetting("summary")
            if type(existing) == "table" then summary = existing end
        end
    end
    return summary, handle, file
end

--- Persist a 1-5 star rating (0 clears it) in the book's summary,
-- preserving summary.status and summary.note.
function Library:setBookRating(book, rating, view)
    if not book or type(book.path) ~= "string" then return end
    rating = math.floor(tonumber(rating) or 0)
    if rating < 0 then rating = 0 end
    if rating > 5 then rating = 5 end
    local summary, handle, file = self:bookSummary(book)
    summary.rating = rating > 0 and rating or nil
    filemanagerutil.saveSummary(handle, summary)
    local BookList = require("ui/widget/booklist")
    if BookList.setBookInfoCacheProperty then
        BookList.setBookInfoCacheProperty(file, "rating", summary.rating)
    end
    if BookList.resetBookInfoCache then BookList.resetBookInfoCache(file) end
    book.rating = rating
    if shared.index and shared.index.refreshBook then
        pcall(shared.index.refreshBook, shared.index, file)
    end
    if view and view.refreshData then view:refreshData() end
end

--- Show the "Book Finished" celebration card for `book`.
-- `view` is the Library when shown from there; nil from the reader.
-- opts.stats / opts.next_book / opts.want override the gathered inputs
-- (the emulator probe passes them for a deterministic card).
function Library:showBookFinished(book, view, opts)
    if not book or type(book.path) ~= "string" then return nil end
    opts = opts or {}
    local Finished = require("libraryfinished")
    local summary = self:bookSummary(book)
    if summary and tonumber(summary.rating) then book.rating = tonumber(summary.rating) end

    local all = opts.all_books or (shared.index and shared.index.books)
        or (view and view.all_books) or {}
    local want = opts.want
    if not want then
        want = {}
        for _, b in ipairs(all) do
            if b.path ~= book.path and self:inWantToRead(b.path) then want[#want + 1] = b end
        end
    end
    local nxt = opts.next_book
    if not nxt and self.ui and self.ui.document then
        local ok, target = pcall(self.seriesTarget, self, 1)
        if ok then nxt = target end
    end
    local book_stats = opts.stats
    if not book_stats and self.ui then
        local ds = self.ui.doc_settings
        local st = ds and ds.readSetting and ds:readSetting("stats")
        local total_pages = self.ui.document and self.ui.document.getPageCount
            and select(2, pcall(self.ui.document.getPageCount, self.ui.document))
        if type(st) == "table" or tonumber(total_pages) then
            book_stats = {
                total_time = type(st) == "table" and tonumber(st.total_time_in_sec) or nil,
                pages_read = type(st) == "table" and tonumber(st.pages) or tonumber(total_pages),
                total_pages = tonumber(total_pages),
            }
        end
    end
    local model = Finished.buildModel(book, book_stats, all, want, nxt)

    local Covers = require("librarycovers")
    local Tiles = require("librarytile")
    local dialog
    dialog = Finished.newDialog{
        model = model,
        covers = (view and view.covers) or { store = Covers.getStore(), bim = self:getBIM() },
        cover_cache = (view and view.cover_cache) or Tiles.newCoverCache(4),
        on_rate = function(rating) self:setBookRating(book, rating, view) end,
        on_start_next = function(next_book)
            self:closeOverLibrary(dialog, view)
            UIManager:nextTick(function() self:openBook(Core.openPath(next_book), view) end)
        end,
        on_open = function(next_book)
            self:closeOverLibrary(dialog, view)
            UIManager:nextTick(function() self:openBook(Core.openPath(next_book), view) end)
        end,
        on_return = function()
            self:closeOverLibrary(dialog, view)
            if not view then
                UIManager:nextTick(function() self:onShowLibrary() end)
            end
        end,
        on_close = function() self:closeOverLibrary(dialog, view) end,
    }
    self:showOverLibrary(dialog, view, "full")
    return dialog
end

--- KOReader says the reader reached the end of the book: mark it
-- complete and celebrate (unless the celebration is turned off).
function Library:onEndOfBook()
    local book = self:currentBook()
    if not book then return end
    self:setReadingStatus(book, "complete")
    if self.settings.show_book_finished == false or Core.libraryOnlyMode(self.settings) then return end
    return self:showBookFinished(book) and true or nil
end

--- Open a Genres, Collections, Series or Authors shelf. From inside a book
-- this closes it and opens the Library on that shelf.
function Library:openShelf(kind, name, view)
    if view and view.openNamedShelf then
        view:openNamedShelf(kind, name)
        return
    end
    if shared.view and shared.view.openNamedShelf then
        shared.view:openNamedShelf(kind, name)
        return
    end
    shared.open_shelf = { kind = kind, name = name }
    self:onShowLibrary()
end

--- The read-only details card. `view` is the Library when opened from a
-- long-press; from the reader menu it is nil and Continue only closes.
function Library:showBookDetails(book, view, opts)
    if not book or type(book.path) ~= "string" then return end
    opts = opts or {}
    local already_open = opts.already_open and true or false
    if not already_open and not view and self.ui and self.ui.document then
        local open = self.ui.document.file
        if open == book.path or open == Core.openPath(book) then already_open = true end
    end
    local time_left = Core.knownTimeLeft(book)
    if shared.index and shared.index.knownTimeLeft then
        local ok, t = pcall(shared.index.knownTimeLeft, shared.index, book.path, book)
        if ok and t then time_left = t end
    end
    local rating = tonumber(book.rating)
    if not rating and self.bookSummary then
        local ok_s, summary = pcall(self.bookSummary, self, book)
        if ok_s and type(summary) == "table" and tonumber(summary.rating) then
            rating = tonumber(summary.rating)
        end
    end
    local info = {
        title = book.title or book.name or "",
        authors = Core.authorNames(book),
        series = book.series,
        series_line = Core.seriesLine(book),
        genres = Core.splitKeywords(book.keywords),
        collections = {},
        time_left = time_left,
        description = self:loadDescription(book),
        facts = Core.bookFacts(book),
        meta_pills = Core.detailsMetaPills(book),
        rating = rating or 0,
        copies = Core.copyChoices(book),
    }
    -- A name whose shelf would hold only this book is plain text, not a link.
    local all = (view and view.all_books) or (shared.index and shared.index.books)
    local function low(x) return util.stringLower and util.stringLower(x) or x:lower() end
    info.author_links = Core.authorLinks(info.authors, all, self.collate, low)
    info.series_link = Core.seriesLink(info.series, all, self.collate, low)
    info.genre_links = Core.genreLinks(info.genres, all, self.collate, low)
    local ok_groups, colls = pcall(self.getCollections, self)
    if ok_groups and type(colls) == "table" then
        info.collections = Core.collectionNames(book.path, colls)
        info.collection_links = Core.shelfLinks(info.collections, colls, low)
    end
    local Details = require("librarydetails")
    local Tiles = require("librarytile")
    local Covers = require("librarycovers")
    local card
    card = Details:new{
        book = book,
        info = info,
        already_open = already_open,
        covers = (view and view.covers) or { store = Covers.getStore(), bim = self:getBIM() },
        cover_cache = (view and view.cover_cache) or Tiles.newCoverCache(4),
        on_continue = function()
            if Core.detailsPrimaryDismisses(already_open) then
                self:closeOverLibrary(card, view)
                return
            end
            self:closeOverLibrary(card, view)
            UIManager:nextTick(function() self:openBook(Core.openPath(book), view) end)
        end,
        on_open_copy = function(path)
            if type(path) ~= "string" or path == "" then return end
            self:closeOverLibrary(card, view)
            UIManager:nextTick(function() self:openBook(path, view) end)
        end,
        on_status = function()
            local action = Core.detailsStatusAction(book)
            self:setReadingStatus(book, action == "mark_unread" and "new" or "complete", view)
            if card.setStatusLabel then card:setStatusLabel() end
            if card.setProgress then card:setProgress() end
        end,
        on_rating = function(r)
            self:setBookRating(book, r, view)
        end,
        on_close = function()
            self:closeOverLibrary(card, view)
        end,
        on_more = function()
            self:closeOverLibrary(card, view)
            UIManager:nextTick(function() self:showBookDialog(book, view) end)
        end,
        want_in = self:inWantToRead(book.path),
        on_want = function()
            local now = self:toggleWantToRead(book, view)
            if now ~= nil and card.setWantLabel then card:setWantLabel(now) end
        end,
        on_shelf = function(kind, name)
            self:closeOverLibrary(card, view)
            UIManager:nextTick(function() self:openShelf(kind, name, view) end)
        end,
    }
    -- "ui" with no region covers the whole screen. The reader menu (and the
    -- top bar) close with a refresh of only their own strip; without this,
    -- that strip is the only update, and the card's buttons never appear.
    self:showOverLibrary(card, view, Core.detailsShowMode())
    return card
end

--- The sort picker from the Library's footer label ("202 books · Last read ▾").
function Library:showSortPicker(view)
    local dialog
    local buttons = {}
    for _, mode in ipairs(Core.SORT_MENU) do
        table.insert(buttons, { {
            text = (view.sort == mode and "\u{2713} " or "") .. SORT_NAMES[mode],
            callback = function()
                self:closeOverLibrary(dialog, view)
                if view.sort ~= mode then view:resort(mode) end -- remembered for this tab or shelf
            end,
        } })
    end
    dialog = ButtonDialog:new{
        title = _("Sort by"),
        title_align = "center",
        buttons = buttons,
    }
    self:showOverLibrary(dialog, view)
    return dialog
end

--- Go to page: a number box opened from the footer's "63 / 72".
function Library:showPageJump(view)
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    local function go()
        local n = tonumber(dialog:getInputText())
        -- Empty or not a number: leave the box open. Out of range is clamped
        -- by goToPage. Cancel is the way out without moving.
        if not n or n ~= n then return end
        self:closeOverLibrary(dialog, view)
        view:goToPage(math.floor(n))
    end
    dialog = InputDialog:new{
        title = _("Go to page"),
        input = "",
        input_hint = T(_("1 – %1"), view.pages),
        input_type = "number",
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() self:closeOverLibrary(dialog, view) end },
            { text = _("Go"), is_enter_default = true, callback = go },
        } },
    }
    self:showOverLibrary(dialog, view)
    dialog:onShowKeyboard()
    return dialog
end

--- Long-press menu for one widget slot (#1). "None" removes the slot.
-- "Add a widget beside this one" is how the second container in the
-- mockup is opened; it starts as Favorites, the other widget shown there.
function Library:widgetBase(view)
    local Widgets = require("librarywidgets")
    if view.home_widgets ~= nil then return Widgets.normalize(view.home_widgets) end
    if view.currentWidgetSlots then return view:currentWidgetSlots() end
    return Widgets.defaultFromContinue(view.show_continue ~= false)
end

function Library:showWidgetMenu(view, slot)
    local Widgets = require("librarywidgets")
    local dialog
    local function close() self:closeOverLibrary(dialog, view) end
    local buttons = {}
    for _i, choice in ipairs(Widgets.CHOICES) do
        table.insert(buttons, {{
            text = _(choice.label),
            callback = function()
                close()
                if choice.pick then
                    self:pickWidgetSource(view, slot, choice.kind)
                else
                    view:setHomeWidgets(Widgets.setSlot(self:widgetBase(view), slot, { kind = choice.kind }))
                end
            end,
        }})
    end
    if #self:widgetBase(view) < Widgets.MAX then
        table.insert(buttons, {{
            text = _("Add a widget beside this one"),
            callback = function()
                close()
                local base = self:widgetBase(view)
                if #base == 0 then base = { { kind = "continue" } } end
                view:setHomeWidgets(Widgets.setSlot(base, #base + 1, { kind = "favorites" }))
            end,
        }})
    end
    dialog = ButtonDialog:new{
        title = _("Widgets"),
        title_align = "center",
        buttons = buttons,
    }
    self:showOverLibrary(dialog, view)
end

function Library:pickWidgetSource(view, slot, kind)
    local Widgets = require("librarywidgets")
    local names
    if kind == "series" then
        names = Widgets.names(view.groupsFor and view:groupsFor("series") or {})
    elseif kind == "collection" then
        names = Widgets.names(self:getCollections())
    else
        names = Widgets.folderChoices(view.all_books)
    end
    if #names == 0 then
        self:showOverLibrary(InfoMessage:new{ text = _("Nothing here yet."), timeout = 2 }, view)
        return
    end
    local title = kind
    for _i, choice in ipairs(Widgets.CHOICES) do
        if choice.kind == kind then title = _(choice.label) end
    end
    local dialog
    local function close() self:closeOverLibrary(dialog, view) end
    local buttons = {}
    local limit = math.min(#names, 24)
    for i = 1, limit do
        local name = names[i]
        local shown = kind == "folder" and (name:match("([^/]+)$") or name) or name
        table.insert(buttons, {{
            text = shown,
            callback = function()
                close()
                local spec = { kind = kind }
                if kind == "folder" then spec.path = name else spec.name = name end
                view:setHomeWidgets(Widgets.setSlot(self:widgetBase(view), slot, spec))
            end,
        }})
    end
    dialog = ButtonDialog:new{
        title = title,
        title_align = "center",
        buttons = buttons,
    }
    self:showOverLibrary(dialog, view)
end

--- The ☰ menu inside the Library view.
function Library:showLibraryMenu(view)
    local dialog
    local function close() self:closeOverLibrary(dialog, view) end
    local sort_row, col_row = {}, {}
    for _, mode in ipairs(Core.SORT_MENU) do
        table.insert(sort_row, {
            text = (view.sort == mode and "✓ " or "") .. SORT_NAMES[mode],
            callback = function()
                close()
                view:resort(mode) -- remembered for this shelf (or the default, on the Books tab)
            end,
        })
    end
    -- View: Small, Medium, Large covers (columns, for every shelf), List, Compact.
    -- (two rows: the cover sizes, then the text views)
    local view_row, text_row = {}, {}
    local pick = Core.viewPick(view.view_mode, self.settings.columns)
    for _i, p in ipairs(Core.VIEW_PICKER) do
        table.insert(p.columns and view_row or text_row, {
            text = (pick == p.id and "✓ " or "") .. VIEW_NAMES[p.id],
            callback = function()
                close()
                if p.columns and self.settings.columns ~= p.columns then
                    self.settings.columns = p.columns
                    self:saveSettings()
                    view:setColumns(p.columns)
                end
                view:setViewMode(p.view)
            end,
        })
    end
    -- Widget selection replaces "Show Continue Reading" (#1).
    table.insert(col_row, {
        text = _("Widgets"),
        callback = function()
            close()
            self:showWidgetMenu(view, 1)
        end,
    })
    local barely_row = {}
    local th = Core.barelyThreshold(self.settings.barely_threshold)
    for _i, t in ipairs(Core.BARELY_THRESHOLDS) do
        table.insert(barely_row, {
            text = (th == t and "✓ " or "") .. T(_("Barely started < %1 %"), math.floor(t * 100 + 0.5)),
            callback = function()
                close()
                self.settings.barely_threshold = t
                self:saveSettings()
                view:setBarelyThreshold(t)
            end,
        })
    end
    local Widgets = require("librarywidgets")
    local cover_mode = Widgets.coverMode(self.settings)
    local cover_row = {
        {
            text = (cover_mode == "compact" and "✓ " or "") .. _("Compact widget covers"),
            callback = function()
                close()
                self.settings.widget_covers = "compact"
                self:saveSettings()
                if view.setWidgetCovers then view:setWidgetCovers("compact") end
            end,
        },
        {
            text = (cover_mode == "fill" and "✓ " or "") .. _("Fill widget covers"),
            callback = function()
                close()
                self.settings.widget_covers = "fill"
                self:saveSettings()
                if view.setWidgetCovers then view:setWidgetCovers("fill") end
            end,
        },
    }
    local button_mode = Core.layoutButton(self.settings)
    local layout_row = {
        {
            text = (button_mode == "classic" and "✓ " or "") .. _("Layout button: classic"),
            callback = function()
                close()
                self.settings.layout_button = "classic"
                self:saveSettings()
                if view.setLayoutButton then view:setLayoutButton("classic") end
            end,
        },
        {
            text = (button_mode == "layouts" and "✓ " or "") .. _("Layout button: layouts only"),
            callback = function()
                close()
                self.settings.layout_button = "layouts"
                self:saveSettings()
                if view.setLayoutButton then view:setLayoutButton("layouts") end
            end,
        },
    }
    local buttons = { sort_row, view_row, text_row, layout_row, col_row, cover_row, barely_row }
    -- Each shelf remembers its own layout, sort and filter: offer to forget them.
    local remember = Core.rememberViews(self.settings)
    if remember then
        local place = view:placeName()
        local on_books = view:viewKey() == "books"
        table.insert(buttons, {
            {
                text = on_books and _("\u{21BA} Reset default layout (covers, Last read, All)")
                    or T(_("\u{21BA} Reset “%1” to default"), place),
                enabled = view:hasRemembered(),
                callback = function()
                    close()
                    view:resetRemembered()
                end,
            },
        })
    end
    local title = _("Library")
    if remember and view:viewKey() ~= "books" then
        title = T(_("Library · %1"), view:placeName())
            .. (view:hasRemembered() and ("\n" .. _("Layout, sort and filter remembered here")) or "")
    end
    table.insert(buttons, {
        {
            text = _("Rescan"),
            callback = function()
                close()
                self:onRescanLibrary()
            end,
        },
        {
            text = _("Receive books over Wi-Fi"),
            callback = function()
                close()
                self:openTransfer(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = (Core.filterExpands(self.settings) and "✓ " or "") .. _("Filter expands shelf"),
            callback = function()
                close()
                self.settings.filter_expands = not Core.filterExpands(self.settings)
                self:saveSettings()
                if view.setFilterExpands then view:setFilterExpands(Core.filterExpands(self.settings)) end
            end,
        },
    })
    table.insert(buttons, {
        {
            text = (Core.tabRow(self.settings.tab_row) == "bottom" and "✓ " or "") .. _("Tabs along the bottom"),
            callback = function()
                close()
                local next_pos = Core.tabRow(self.settings.tab_row) == "bottom" and "top" or "bottom"
                self.settings.tab_row = next_pos
                self:saveSettings()
                if view.setTabRow then view:setTabRow(next_pos) end
            end,
        },
    })
    table.insert(buttons, {
        {
            text = _("A–Z: ") .. AZ_LAYOUT_LABEL[Core.azLayout(self.settings)],
            callback = function()
                close()
                self:showAzLayoutDialog(view)
            end,
        },
        {
            text = (Core.letterKeepsShelf(self.settings) and "✓ " or "") .. _("Letter tap keeps shelf expanded"),
            callback = function()
                close()
                self.settings.letter_keeps_shelf = not Core.letterKeepsShelf(self.settings)
                self:saveSettings()
                if view.setLetterKeepsShelf then view:setLetterKeepsShelf(Core.letterKeepsShelf(self.settings)) end
            end,
        },
        {
            text = (Core.showScrubber(self.settings) and "✓ " or "") .. _("A–Z strip"),
            callback = function()
                close()
                self.settings.show_scrubber = not Core.showScrubber(self.settings)
                self:saveSettings()
                if view.setShowScrubber then view:setShowScrubber(Core.showScrubber(self.settings)) end
            end,
        },
        {
            text = _("Controls"),
            enabled = self:controlsEnabled(),
            callback = function()
                close()
                self:openControls()
            end,
        },
    })
    table.insert(buttons, {
        {
            text = _("Updates"),
            callback = function()
                close()
                self:showUpdatesMenu(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = _("Theme"),
            enabled = not Core.libraryOnlyMode(self.settings),
            callback = function()
                close()
                self:showThemeDialog(view)
            end,
        },
        {
            text = (Core.libraryOnlyMode(self.settings) and "\u{2713} " or "") .. _("Library view only"),
            callback = function()
                close()
                self:toggleLibraryOnlyMode(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = T(_("Clock and battery: %1"), self:statusStyleLabel()),
            callback = function()
                close()
                self:showStatusStyleDialog(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = (require("librarystatus").barSize(self.settings) == "small" and "✓ " or "") .. _("Status bar text: Small"),
            callback = function()
                close()
                self.settings.status_bar_size = "small"
                self:saveSettings()
                if view.setStatusBarSize then view:setStatusBarSize("small") end
            end,
        },
        {
            text = (require("librarystatus").barSize(self.settings) == "match" and "✓ " or "") .. _("Match clock"),
            callback = function()
                close()
                self.settings.status_bar_size = "match"
                self:saveSettings()
                if view.setStatusBarSize then view:setStatusBarSize("match") end
            end,
        },
    })
    table.insert(buttons, {
        {
            text = (Core.showClock(self.settings) and "✓ " or "") .. _("Show clock"),
            callback = function()
                close()
                self.settings.show_clock = not Core.showClock(self.settings)
                self:saveSettings()
                if view.setShowClock then view:setShowClock(Core.showClock(self.settings)) end
            end,
        },
        {
            text = (Core.showBattery(self.settings) and "✓ " or "") .. _("Show battery"),
            callback = function()
                close()
                self.settings.show_battery = not Core.showBattery(self.settings)
                self:saveSettings()
                if view.setShowBattery then view:setShowBattery(Core.showBattery(self.settings)) end
            end,
        },
    })
    table.insert(buttons, {
        {
            text = _("Gestures"),
            callback = function()
                close()
                self:showGestureMenu(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = (Core.edgeBrightness(self.settings) and "\u{2713} " or "") .. _("Left-edge brightness"),
            callback = function()
                close()
                self.settings.edge_brightness = not Core.edgeBrightness(self.settings)
                self:saveSettings()
            end,
        },
    })
    table.insert(buttons, {
        {
            text = (Core.useKoreaderKeyboard(self.settings) and "✓ " or "") .. _("Use KOReader's keyboard"),
            callback = function()
                close()
                self.settings.use_koreader_keyboard = not Core.useKoreaderKeyboard(self.settings)
                self:saveSettings()
                if view.setUseKoreaderKeyboard then
                    view:setUseKoreaderKeyboard(Core.useKoreaderKeyboard(self.settings))
                end
            end,
        },
    })
    table.insert(buttons, {
        {
            text = _("Reading log"),
            callback = function()
                close()
                self:onShowReadingLog()
            end,
        },
    })
    table.insert(buttons, {
        {
            text = _("Highlights"),
            callback = function()
                close()
                self:onShowHighlights()
            end,
        },
    })
    table.insert(buttons, {
        {
            text = self:homePageMenuText(),
            callback = function()
                close()
                self:showHomePageDialog(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = self:providerMenuText(),
            callback = function()
                close()
                self:showReadingLogProviderDialog(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = self:statsStyleMenuText(),
            callback = function()
                close()
                self:showStatsStyleDialog(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = self:dailyGoalMenuText(),
            callback = function()
                close()
                self:showDailyGoalDialog(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = self:continueStyleMenuText(),
            callback = function()
                close()
                self:showContinueStyleDialog(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = self:yearlyGoalMenuText(),
            callback = function()
                close()
                self:showYearlyGoalDialog(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = self:afterCloseMenuText(),
            callback = function()
                close()
                self:showAfterCloseDialog(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = self:onStartupMenuText(),
            callback = function()
                close()
                self:showOnStartupDialog(view)
            end,
        },
    })
    table.insert(buttons, {
        {
            text = (require("librarysimpleui").enabled(self.settings) and "\u{2713} " or "")
                .. _("Use as SimpleUI library page"),
            callback = function()
                close()
                self:toggleSimpleUILibrary()
            end,
        },
    })
    -- Last item: leave the Library for the file browser (there is no X).
    table.insert(buttons, {
        {
            text = "\u{2715} " .. _("Close Library"),
            callback = function()
                close()
                UIManager:close(view)
            end,
        },
    })
    -- The mockup draws this menu at the bottom-left hamburger and does not
    -- draw the open panel. Pop it up from that button. A tap on the button
    -- opens it; holds and edge swipes in the corner are left to the zones.
    dialog = ButtonDialog:new{
        title = title,
        title_align = "center",
        buttons = buttons,
        anchor = function()
            local d = view.footer_menu and view.footer_menu.dimen
            if type(d) == "table" and tonumber(d.x) and tonumber(d.y)
                and tonumber(d.w) and tonumber(d.h) then
                return d
            end
            local screen = Device.screen
            local ok_w, w = pcall(function() return screen:getWidth() end)
            local ok_h, h = pcall(function() return screen:getHeight() end)
            w = (ok_w and tonumber(w)) or 0
            h = (ok_h and tonumber(h)) or 0
            return { x = 0, y = h, w = math.max(1, math.floor(w / 8)), h = 1 }
        end,
    }
    self:showOverLibrary(dialog, view)
end

----------------------------------------------------------------------------
-- Main menu (file browser and reader)
----------------------------------------------------------------------------

--- Next / Previous in series entries for the reader's Library menu.
function Library:seriesMenuItems()
    local function item(dir)
        return {
            text_func = function()
                local ok, target = pcall(self.seriesTarget, self, dir)
                local name = dir > 0 and _("Next in series") or _("Previous in series")
                if ok and target then return name .. ": " .. self:seriesLabel(target) end
                return name
            end,
            enabled_func = function()
                local ok, target = pcall(self.seriesTarget, self, dir)
                return ok and target ~= nil
            end,
            callback = function(touchmenu_instance)
                if touchmenu_instance then touchmenu_instance:closeMenu() end
                self:openInSeries(dir)
            end,
            separator = dir < 0,
        }
    end
    return item(1), item(-1)
end

function Library:barelyMenu()
    local items = {}
    for _i, t in ipairs(Core.BARELY_THRESHOLDS) do
        table.insert(items, {
            text = T(_("Below %1 %"), math.floor(t * 100 + 0.5)),
            radio = true,
            checked_func = function() return Core.barelyThreshold(self.settings.barely_threshold) == t end,
            callback = function()
                self.settings.barely_threshold = t
                self:saveSettings()
                if shared.view then shared.view:setBarelyThreshold(t) end
            end,
        })
    end
    return {
        text_func = function()
            return T(_("Barely started: below %1 %"),
                math.floor(Core.barelyThreshold(self.settings.barely_threshold) * 100 + 0.5))
        end,
        help_text = _("A book you opened but did not start (still on the cover, title page or contents) counts as Unread. Barely started means past the contents but not yet through the first chapter; Reading means at least a chapter in. The Library learns the chapters the next time you open a book. Until then, and for books without a table of contents, Barely started means read less than this much (the first 2 % or 3 pages still count as Unread)."),
        sub_item_table = items,
    }
end

--- ☰ → Library → Top row: Continue reading (books in progress, the default)
-- or Recently opened (every book opened, newest first, whatever its status).
local TOP_ROW_NAMES = { continue = _("Continue reading"), recent = _("Recently opened") }

function Library:setTopRow(mode)
    Core.setTopRow(self.settings, mode, function() self:saveSettings() end)
    if shared.view then shared.view:setTopRow(self.settings.top_row) end
end

function Library:topRowMenu()
    local items = {}
    for _i, mode in ipairs(Core.TOP_ROWS) do
        table.insert(items, {
            text = TOP_ROW_NAMES[mode],
            radio = true,
            checked_func = function() return Core.topRow(self.settings.top_row) == mode end,
            callback = function() self:setTopRow(mode) end,
        })
    end
    return {
        text_func = function()
            return T(_("Top row: %1"), TOP_ROW_NAMES[Core.topRow(self.settings.top_row)])
        end,
        help_text = _("The row of large covers at the top of the Books tab. Continue reading shows the books you are reading. Recently opened shows every book you have opened, newest first, including finished and on-hold ones. The Resume button in the footer always opens the most recent book you are still reading."),
        sub_item_table = items,
    }
end

--- Put (or take) our tab into the reader's top menu bar, just before the
-- file browser tab. reader_menu_order is a cached module table, so this is
-- idempotent: drop any earlier copy first.
local READER_TAB_ID = "library_tab"
local function placeReaderTab(enabled)
    local ok, order = pcall(require, "ui/elements/reader_menu_order")
    if not ok or type(order) ~= "table" then return end
    local buttons = order["KOMenu:menu_buttons"]
    if type(buttons) ~= "table" then return end
    Core.placeMenuButton(buttons, READER_TAB_ID, "filemanager", enabled)
    -- a top-level entry with no items: tapping it runs the callback
    order[READER_TAB_ID] = enabled and {} or nil
end

local READER_ITEM_ID = "library_open"

-- Put a "Library" item at the top of the reader's ☰ tab, above History.
local function placeReaderItem()
    local ok, order = pcall(require, "ui/elements/reader_menu_order")
    if not ok or type(order) ~= "table" or type(order.main) ~= "table" then return end
    Core.placeFirst(order.main, READER_ITEM_ID)
end

function Library:addReaderItem(menu_items)
    placeReaderItem()
    menu_items[READER_ITEM_ID] = {
        text = _("Library"),
        help_text = _("Close this book and open the Library. Your page and settings are saved first."),
        callback = function()
            if self.ui.menu then self.ui.menu:onTapCloseMenu() end
            UIManager:nextTick(function() self:onShowLibrary() end)
        end,
    }
end

--- "Book details" directly under the reader's Library item. Same card as a
-- long-press. Continue closes it and returns to the open page.
local READER_DETAILS_ID = "library_details"
function Library:addBookDetailsItem(menu_items)
    local ok, order = pcall(require, "ui/elements/reader_menu_order")
    if ok and type(order) == "table" and type(order.main) == "table" then
        Core.placeAfter(order.main, READER_DETAILS_ID, READER_ITEM_ID)
    end
    menu_items[READER_DETAILS_ID] = {
        text = _("Book details"),
        help_text = _("Title, author, description and progress for this book. Continue returns to the page."),
        callback = function()
            if self.ui.menu then self.ui.menu:onTapCloseMenu() end
            -- After the menu's own refresh, not in the same frame as it.
            require("libraryreadermenu").afterPanelClose(UIManager, function()
                local book = self:currentBook()
                if book then self:showBookDetails(book, nil, { already_open = true }) end
            end)
        end,
    }
end

function Library:addReaderTab(menu_items)
    local enabled = self.settings.reader_tab ~= false
    placeReaderTab(enabled)
    if not enabled then return end
    menu_items[READER_TAB_ID] = {
        icon = "book.opened",
        text = _("Library"), -- only shown if a custom menu order leaves the tab out
        remember = false,
        callback = function()
            if self.ui.menu then self.ui.menu:onTapCloseMenu() end
            -- let the menu close before the Library opens over the book
            UIManager:nextTick(function() self:onShowLibrary() end)
        end,
    }
end

--- Remove our extra entries from KOReader's stock ☰ (main) reader menu so Exit
-- stays on page 1 when the user moves Library to Tools -> More tools.
function Library:removeReaderMainItems()
    local ok, order = pcall(require, "ui/elements/reader_menu_order")
    if ok and type(order) == "table" and type(order.main) == "table" then
        Core.removeMenuItem(order.main, READER_ITEM_ID)
        Core.removeMenuItem(order.main, READER_DETAILS_ID)
    end
end

--- Ask KOReader's reader/file-browser menu to rebuild its tabs on next open.
function Library:refreshKOReaderMenu()
    if Core.menuInTools(self.settings) then
        self:removeReaderMainItems()
    end
    local function invalidate(menu)
        if type(menu) == "table" then
            menu.tab_item_table = nil
            if type(menu.setUpdateItemTable) == "function" then
                pcall(menu.setUpdateItemTable, menu)
            end
        end
    end
    invalidate(self.ui and self.ui.menu)
    local fm = package.loaded["apps/filemanager/filemanager"]
    if fm and fm.instance and fm.instance.menu and fm.instance.menu ~= (self.ui and self.ui.menu) then
        invalidate(fm.instance.menu)
    end
    local rui = package.loaded["apps/reader/readerui"]
    if rui and rui.instance and rui.instance.menu and rui.instance.menu ~= (self.ui and self.ui.menu) then
        invalidate(rui.instance.menu)
    end
end

function Library:toggleMenuInTools()
    self.settings.menu_in_tools = not Core.menuInTools(self.settings)
    self:saveSettings()
    self:refreshKOReaderMenu()
    return self.settings.menu_in_tools == true
end

function Library:toggleLibraryOnlyMode(view)
    local on = not Core.libraryOnlyMode(self.settings)
    self.settings.library_only_mode = on
    self:saveSettings()
    self:refreshKOReaderMenu()
    local ok_c, Covers = pcall(require, "librarycovers")
    if ok_c and type(Covers) == "table" then
        if Covers.stop then pcall(Covers.stop) end
        if Covers.clearAccentCache then pcall(Covers.clearAccentCache) end
        if Covers.getStore then pcall(Covers.getStore) end
    end
    local target = view or shared.view
    if target and target.setLibraryOnly then
        target:setLibraryOnly(on)
    end
    return on
end

--- ☰ → Library → Remember layout for each shelf, and a way to forget them all.
function Library:rememberViewsMenu()
    return {
        text = _("Remember layout for each shelf"),
        help_text = _("Each collection, author, series and tab remembers its own layout (grid or list), sort and status filter, and opens the way you left it. The Books tab sets the default for places you have not changed. To reset the place you are in, use the Library's ☰ menu. Long-press this item to forget every shelf at once."),
        checked_func = function() return Core.rememberViews(self.settings) end,
        callback = function()
            self.settings.remember_views = not Core.rememberViews(self.settings)
            self:saveSettings()
            if shared.view then
                shared.view:applyRemembered()
                shared.view:refreshBody(true)
            end
        end,
        hold_callback = function(touchmenu_instance)
            local n = Core.countViewMemory(self.settings)
            local ConfirmBox = require("ui/widget/confirmbox")
            self:showOverLibrary(ConfirmBox:new{
                text = T(_("Forget the layout, sort and filter remembered for %1 shelves? The Books tab's default stays."), n),
                ok_text = _("Forget"),
                ok_callback = function()
                    Core.resetAllViewPrefs(self.settings)
                    self:saveSettings()
                    if shared.view then
                        shared.view:applyRemembered()
                        shared.view:refreshBody(true)
                    end
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
            })
        end,
    }
end

--- G_reader_settings, as the small interface Core's sleep screen helpers use.
local function readerSettings()
    return {
        read = function(k) return G_reader_settings:readSetting(k) end,
        save = function(k, v) G_reader_settings:saveSetting(k, v) end,
        del = function(k) G_reader_settings:delSetting(k) end,
    }
end

function Library:sleepCoverIsOn()
    local Sleep = require("librarysleep")
    return Sleep.currentMode(readerSettings(), self:sleepPngPath()) ~= "off"
end

--- Path of the Sleep Screen Studio stats card: <cache>/library_sleep.png.
function Library:sleepPngPath()
    local ok, dir = pcall(DataStorage.getDataDir, DataStorage)
    if not ok or not dir then return nil end
    return require("librarysleep").pngPath(dir .. "/cache")
end

--- The Sleep screen mode in force: the saved choice wins; a library from
-- before Sleep Screen Studio only knows the old cover toggle.
function Library:sleepMode()
    if self.settings.sleep_mode ~= nil then
        return require("librarysleep").normalizeMode(self.settings.sleep_mode)
    end
    local Sleep = require("librarysleep")
    local live = Sleep.currentMode(readerSettings(), self:sleepPngPath())
    if live ~= "off" then return live end
    return Sleep.modeFromSettings(self.settings)
end

--- Set the Sleep screen mode (Sleep Screen Studio, librarysleep.lua).
-- The first non-Off choice snapshots every screensaver_* key it touches;
-- Off restores that snapshot exactly. sleep_cover_prev mirrors the
-- snapshot for settings written by v0.8.1 and older.
function Library:setSleepMode(mode)
    local Sleep = require("librarysleep")
    mode = Sleep.normalizeMode(mode)
    local gs = readerSettings()
    local opts = { image_path = self:sleepPngPath() }
    if mode == "cover_progress" then
        local book = self:sleepCurrentBook()
        opts.message = Sleep.progressMessage(book) or _("Reading in progress")
    end
    local prev = Sleep.applyMode(gs, mode, opts)
    self.settings.sleep_mode = mode
    self.settings.sleep_cover_prev = prev
    self:saveSettings()
    if mode == "stats_card" then self:renderSleepStatsCard() end
    logger.info("Library: sleep screen mode", mode,
        "type:", G_reader_settings:readSetting("screensaver_type"))
end

--- The book the sleep screen is about: the open book (with live percent)
-- or the last opened file matched against the index.
function Library:sleepCurrentBook()
    local Sleep = require("librarysleep")
    local book
    if self.ui and self.ui.document and type(self.ui.document.file) == "string" then
        book = self:currentBook()
        local ds = self.ui.doc_settings
        local live_pct = ds and tonumber(ds:readSetting("percent_finished"))
        if book and live_pct then
            local copy = {}
            for k, v in pairs(book) do copy[k] = v end
            copy.percent = live_pct
            return copy
        end
        if book then return book end
    end
    local last = G_reader_settings:readSetting("lastfile")
    if type(last) ~= "string" or last == "" then return nil end
    local index = shared.index
    if not index then
        local ok, idx = pcall(self.ensureIndex, self)
        if ok then index = idx end
    end
    if index then
        book = Sleep.findBookForPath(index.books, index.by_path, last, Core.fileKey)
        if not book and index.recordFor then
            local ok, rec = pcall(index.recordFor, index, last)
            if ok and rec then book = rec end
        end
        if book then return book end
    end
    local name = last:match("([^/]+)$") or last
    return { path = last, name = name, title = Core.stem(name) }
end

--- Render <cache>/library_sleep.png for stats_card mode: current cover
-- plus this week's reading time/pages and the streak (librarystats.lua).
function Library:renderSleepStatsCard()
    local Sleep = require("librarysleep")
    local path = self:sleepPngPath()
    if not path then return false end
    local Stats = require("librarystats")
    local summary
    local ok, loaded = pcall(Stats.loadPath,
        Stats.dbPath(DataStorage:getSettingsDir()), os.time(), Stats.weekStart(nil))
    if ok and type(loaded) == "table" then summary = loaded end
    local book = self:sleepCurrentBook()
    local cover_bb
    if book and book.path then
        local okc, Covers = pcall(require, "librarycovers")
        if okc and Covers.getStore then
            local store = Covers.getStore()
            if not store.scanned and store.scan then store:scan() end
            local state, file = store:state(book)
            if state == "cover" and file then cover_bb = Covers.loadThumb(file) end
        end
    end
    local rendered = Sleep.renderStatsCard(path, Sleep.statsCardLines(summary, book), cover_bb)
    if cover_bb and cover_bb.free then cover_bb:free() end
    return rendered
end

--- Suspend is when the sleep screen must be fresh: re-render stats_card
-- or refresh the cover_progress bottom pill right before KOReader sleeps.
function Library:onSuspend()
    if Core.libraryOnlyMode(self.settings) then return end
    local mode = self:sleepMode()
    if mode == "stats_card" then
        pcall(function() self:renderSleepStatsCard() end)
    elseif mode == "cover_progress" then
        pcall(function()
            local Sleep = require("librarysleep")
            Sleep.refreshProgressMessage(readerSettings(), self:sleepCurrentBook(), _("Reading in progress"))
        end)
    end
end

--- Turn the sleep screen on (cover) or off (menu and Controls panel).
-- v0.8.1 behaviour, now routed through the Sleep Screen Studio modes:
-- on is "cover", off restores the snapshot taken when it was turned on.
function Library:toggleSleepCover()
    if self:sleepCoverIsOn() then
        self:setSleepMode("off")
    else
        self:setSleepMode("cover")
    end
end

--- Show the mode menu outside the ☰ menu too (Controls panel long-press
-- on the Cover sleep toggle).
function Library:showSleepModeMenu(view)
    local Sleep = require("librarysleep")
    local dialog
    local function close() if dialog then self:closeOverLibrary(dialog, view) end end
    local buttons = {}
    for _i, mode in ipairs(Sleep.MODES) do
        local m = mode
        table.insert(buttons, { {
            text = (self:sleepMode() == m and "✓ " or "") .. _(Sleep.MODE_LABELS[m]),
            callback = function() close(); self:setSleepMode(m) end,
        } })
    end
    dialog = ButtonDialog:new{
        title = _("Sleep screen"),
        title_align = "center",
        buttons = buttons,
    }
    self:showOverLibrary(dialog, view)
end

--- ☰ → Library → Sleep screen (Sleep Screen Studio). Modes: KOReader's
-- own sleep screen, the last book's full-bleed cover, the cover with a
-- progress pill, or a stats card rendered fresh on suspend. Choosing a
-- mode snapshots the screensaver settings in force; Off restores them.
function Library:sleepCoverMenu()
    local Sleep = require("librarysleep")
    local items = {}
    for _i, mode in ipairs(Sleep.MODES) do
        local m = mode
        table.insert(items, {
            text = _(Sleep.MODE_LABELS[m]),
            radio = true,
            checked_func = function() return self:sleepMode() == m end,
            callback = function() self:setSleepMode(m) end,
        })
    end
    return {
        text = _("Sleep screen"),
        help_text = _("What the device shows while it sleeps. Book cover is KOReader's own cover sleep screen, full-bleed. Cover + progress adds the book's progress as a message at the bottom. Stats card renders the current cover with this week's reading time and your streak, refreshed every time the device sleeps. Off brings back the sleep screen you had before."),
        sub_item_table = items,
    }
end

local GESTURE_LABEL = nil -- filled on first use so gettext has loaded

local function gestureLabels()
    if GESTURE_LABEL then return GESTURE_LABEL end
    GESTURE_LABEL = {
        top_down = _("Swipe down from the top"),
        two_east = _("Two-finger swipe right"),
        two_west = _("Two-finger swipe left"),
        two_north = _("Two-finger swipe up"),
        two_south = _("Two-finger swipe down"),
        two_diagonal = _("Two-finger swipe, diagonal"),
        left_edge = _("Left edge"),
        right_edge = _("Right edge"),
        top_side = _("Top edge, sideways"),
        bottom_side = _("Bottom edge, sideways"),
        tap_tl = _("Tap top left"),
        tap_tr = _("Tap top right"),
        tap_bl = _("Tap bottom left"),
        tap_br = _("Tap bottom right"),
        hold_tl = _("Hold top left"),
        hold_tr = _("Hold top right"),
        hold_bl = _("Hold bottom left"),
        hold_br = _("Hold bottom right"),
        other = _("Multiswipe, pinch and spread"),
        two = _("Two-finger swipes"),
        edge = _("Screen edges"),
        tap = _("Corner taps"),
        hold = _("Corner holds"),
        filebrowser = _("Same as file browser"),
        nothing = _("Nothing"),
        show_menu = _("Open KOReader menu"),
        rotate_cw = _("Rotate by 90° clockwise"),
        rotate_ccw = _("Rotate by 90° counterclockwise"),
        toggle_orientation = _("Toggle orientation"),
        brightness = _("Brightness"),
        warmth = _("Warmth"),
        open_book = _("Open current book"),
        library_menu = _("Library menu"),
        controls = _("Controls panel"),
        page_next = _("Next page"),
        page_prev = _("Previous page"),
    }
    return GESTURE_LABEL
end

function Library:gestureLabel(id)
    return gestureLabels()[id] or id
end

function Library:gestureChoiceText(slot)
    return self:gestureLabel(Gestures.choice(self.settings, slot))
end

--- Radio list for one gesture. Shared by KOReader's menu and the dialog
-- opened from the Library's ☰ button.
function Library:gestureChoiceItems(slot)
    local order = { Gestures.FILEBROWSER, Gestures.NOTHING }
    for _, action in ipairs(Gestures.ACTIONS) do order[#order + 1] = action.id end
    local items = {}
    for i, id in ipairs(order) do
        items[#items + 1] = {
            text = self:gestureLabel(id),
            radio = true,
            checked_func = function() return Gestures.choice(self.settings, slot) == id end,
            callback = function()
                Gestures.setChoice(self.settings, slot, id)
                self:saveSettings()
            end,
            separator = i == 2,
        }
    end
    return items
end

function Library:gestureTouchItems()
    local items = {}
    local function slotItem(slot)
        return {
            text_func = function()
                return self:gestureLabel(slot) .. " — " .. self:gestureChoiceText(slot)
            end,
            sub_item_table_func = function() return self:gestureChoiceItems(slot) end,
        }
    end
    for i, entry in ipairs(Gestures.MENU) do
        if entry.manager then
            items[#items + 1] = {
                text = _("KOReader gesture manager"),
                help_text = _("Open KOReader's Gesture manager for the file browser. Same as file browser follows the bindings you set there, including a swipe down from the top and a two-finger swipe."),
                separator = true,
                callback = function(touchmenu)
                    if touchmenu and touchmenu.closeMenu then touchmenu:closeMenu() end
                    self:openFileBrowserGestureManager()
                end,
            }
        elseif entry.slot then
            items[#items + 1] = slotItem(entry.slot)
        elseif entry.group then
            local sub = {}
            for _, slot in ipairs(entry.slots) do sub[#sub + 1] = slotItem(slot) end
            items[#items + 1] = {
                text = self:gestureLabel(entry.group),
                sub_item_table = sub,
            }
        end
    end
    return items
end

function Library:edgeBrightnessMenu()
    return {
        text = _("Left-edge brightness"),
        help_text = _("A vertical swipe on the left edge sets brightness. Off by default. Turning it off lets the left edge do whatever the file browser or the gesture setting says."),
        checked_func = function() return Core.edgeBrightness(self.settings) end,
        callback = function()
            self.settings.edge_brightness = not Core.edgeBrightness(self.settings)
            self:saveSettings()
        end,
    }
end

function Library:gestureSettingsMenu()
    return {
        text = _("Gestures"),
        help_text = _("What a gesture does on the Library home screen. Same as file browser keeps the file browser's own gesture, including a swipe down from the top opening KOReader's menu and a two-finger swipe doing whatever you set in the gesture manager. The left edge does that too while Left-edge brightness is off. Nothing ignores that gesture. A one-finger tap or swipe that starts on the A–Z strip still jumps to a letter."),
        sub_item_table_func = function() return self:gestureTouchItems() end,
    }
end

local function gestureDialog(self, view, title, rows, back)
    local dialog
    local buttons = {}
    for _, row in ipairs(rows) do
        buttons[#buttons + 1] = {{
            text = row.text,
            callback = function()
                self:closeOverLibrary(dialog, view)
                row.run()
            end,
        }}
    end
    if back then
        buttons[#buttons + 1] = {{
            text = _("Back"),
            callback = function()
                self:closeOverLibrary(dialog, view)
                back()
            end,
        }}
    end
    dialog = ButtonDialog:new{
        title = title,
        title_align = "center",
        buttons = buttons,
    }
    self:showOverLibrary(dialog, view)
end

--- The same menu, as dialogs, from the Library's own ☰ button.
function Library:showGestureMenu(view)
    local rows = {}
    for i, entry in ipairs(Gestures.MENU) do
        if entry.manager then
            rows[#rows + 1] = {
                text = (Core.edgeBrightness(self.settings) and "\u{2713} " or "") .. _("Left-edge brightness"),
                run = function()
                    self.settings.edge_brightness = not Core.edgeBrightness(self.settings)
                    self:saveSettings()
                    self:showGestureMenu(view)
                end,
            }
            rows[#rows + 1] = {
                text = _("KOReader gesture manager"),
                run = function() self:openFileBrowserGestureManager() end,
            }
        elseif entry.slot then
            local slot = entry.slot
            rows[#rows + 1] = {
                text = self:gestureLabel(slot) .. " · " .. self:gestureChoiceText(slot),
                run = function() self:showGestureChoices(view, slot) end,
            }
        elseif entry.group then
            local group = entry
            rows[#rows + 1] = {
                text = self:gestureLabel(group.group),
                run = function() self:showGestureGroup(view, group) end,
            }
        end
    end
    gestureDialog(self, view, _("Gestures"), rows)
end

function Library:showGestureGroup(view, group)
    local rows = {}
    for _, slot in ipairs(group.slots) do
        rows[#rows + 1] = {
            text = self:gestureLabel(slot) .. " · " .. self:gestureChoiceText(slot),
            run = function() self:showGestureChoices(view, slot, group) end,
        }
    end
    gestureDialog(self, view, self:gestureLabel(group.group), rows, function()
        self:showGestureMenu(view)
    end)
end

function Library:showGestureChoices(view, slot, group)
    local rows = {}
    local order = { Gestures.FILEBROWSER, Gestures.NOTHING }
    for _, action in ipairs(Gestures.ACTIONS) do order[#order + 1] = action.id end
    local current = Gestures.choice(self.settings, slot)
    for _, id in ipairs(order) do
        rows[#rows + 1] = {
            text = (current == id and "✓ " or "") .. self:gestureLabel(id),
            run = function()
                Gestures.setChoice(self.settings, slot, id)
                self:saveSettings()
                if group then self:showGestureGroup(view, group)
                else self:showGestureMenu(view) end
            end,
        }
    end
    gestureDialog(self, view, self:gestureLabel(slot), rows, function()
        if group then self:showGestureGroup(view, group)
        else self:showGestureMenu(view) end
    end)
end

--- KOReader's own Gesture manager, on the file-browser profile. That profile
-- is the one loaded when no book is open. Returns true when the menu was shown.
function Library:openFileBrowserGestureManager()
    local ui = self.ui
    if not ui or ui.document or not (ui.menu and ui.menu.onShowMenu) then
        self:showOverLibrary(InfoMessage:new{
            text = _("KOReader's gesture manager for the file browser is in the file browser menu: Settings → Taps and gestures → Gesture manager."),
            timeout = 4,
        })
        return false
    end
    local menu = ui.menu
    if menu.setUpdateItemTable and not menu.tab_item_table then
        menu:setUpdateItemTable()
    end
    local path = Gestures.menuPath(menu.tab_item_table, "gesture_manager")
    menu:onShowMenu()
    self:guardHostMenu(menu)
    local touch = menu.menu_container and menu.menu_container[1]
    if path and touch and touch.openMenu then
        touch:openMenu(path)
    end
    return true
end

--- Open KOReader's top menu. Used when a Library gesture is set to that action.
function Library:showKoreaderMenu(ges)
    local menu = self.ui and self.ui.menu
    if not (menu and menu.onShowMenu) then return false end
    local index
    if ges and menu._getTabIndexFromLocation then
        index = menu:_getTabIndexFromLocation(ges)
    end
    menu:onShowMenu(index)
    self:guardHostMenu(menu)
    return true
end

function Library:homePage()
    return require("librarystats").homePage(self.settings)
end

function Library:homePageLabel()
    return _(require("librarystats").homePageLabel(self.settings))
end

function Library:homePageMenuText()
    return T(_("Home page: %1"), self:homePageLabel())
end

function Library:setHomePage(mode)
    local Stats = require("librarystats")
    if mode ~= Stats.LIBRARY and mode ~= Stats.READING_LOG then return end
    self.settings.home_page = mode
    self:saveSettings()
    if mode == Stats.READING_LOG then
        if shared.view and not (self.ui and self.ui.document) then
            self:onShowReadingLog()
        end
    elseif shared.log then
        self:onOpenLibraryGrid()
    end
end

function Library:showHomePageDialog(view)
    local Stats = require("librarystats")
    local dialog
    local function pick(mode)
        self:closeOverLibrary(dialog, view)
        self:setHomePage(mode)
    end
    local current = self:homePage()
    dialog = ButtonDialog:new{
        title = _("Home page"),
        title_align = "center",
        buttons = {
            {{
                text = (current == Stats.LIBRARY and "\u{2713} " or "") .. _("Library"),
                callback = function() pick(Stats.LIBRARY) end,
            }},
            {{
                text = (current == Stats.READING_LOG and "\u{2713} " or "") .. _("Reading log"),
                callback = function() pick(Stats.READING_LOG) end,
            }},
        },
        tap_close_callback = function() self:flashLibraryOverlay(view) end,
    }
    UIManager:show(dialog)
    return dialog
end

function Library:homePageMenu()
    local Stats = require("librarystats")
    return {
        text_func = function() return self:homePageMenuText() end,
        help_text = _("Library is the book grid, and it is the home page until you change this. Reading log opens on startup and after a book when those are set to the Library. On startup and After closing a book are unchanged."),
        sub_item_table = {
            {
                text = _("Library"),
                radio = true,
                checked_func = function() return self:homePage() == Stats.LIBRARY end,
                callback = function() self:setHomePage(Stats.LIBRARY) end,
            },
            {
                text = _("Reading log"),
                radio = true,
                checked_func = function() return self:homePage() == Stats.READING_LOG end,
                callback = function() self:setHomePage(Stats.READING_LOG) end,
            },
        },
    }
end

function Library:providerLabel()
    return _(require("librarystats").providerLabel(self.settings))
end

function Library:providerMenuText()
    return T(_("Reading log provider: %1"), self:providerLabel())
end

function Library:setReadingLogProvider(mode)
    local Stats = require("librarystats")
    if mode ~= Stats.PROVIDER_BUILTIN and mode ~= Stats.PROVIDER_READINGLOG
        and mode ~= Stats.PROVIDER_ACTION then
        return
    end
    self.settings.reading_log_provider = mode
    self:saveSettings()
end

function Library:showReadingLogActionDialog(view)
    local Stats = require("librarystats")
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = _("Dispatcher action"),
        description = _("The event name from KOReader's gesture manager. Reading Log's is ReadingLogDashboard."),
        input = self.settings.reading_log_action or "",
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() self:closeOverLibrary(dialog, view) end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local event = Stats.actionEvent({ reading_log_action = dialog:getInputText() })
                if not event then
                    self:showReadingLogToast(_("Use an event name such as ReadingLogDashboard."))
                    return
                end
                self.settings.reading_log_action = event
                self.settings.reading_log_provider = Stats.PROVIDER_ACTION
                self:saveSettings()
                self:closeOverLibrary(dialog, view)
            end },
        } },
    }
    self:showOverLibrary(dialog, view)
    return dialog
end

function Library:showReadingLogProviderDialog(view)
    local Stats = require("librarystats")
    local dialog
    local function pick(mode)
        self:setReadingLogProvider(mode)
        self:closeOverLibrary(dialog, view)
        if mode == Stats.PROVIDER_ACTION then
            self:showReadingLogActionDialog(view)
        end
    end
    local current = Stats.provider(self.settings)
    local event = Stats.actionEvent(self.settings)
    dialog = ButtonDialog:new{
        title = _("Reading log provider"),
        title_align = "center",
        buttons = {
            {{
                text = (current == Stats.PROVIDER_BUILTIN and "\u{2713} " or "") .. _("Built-in"),
                callback = function() pick(Stats.PROVIDER_BUILTIN) end,
            }},
            {{
                text = (current == Stats.PROVIDER_READINGLOG and "\u{2713} " or "") .. _("Reading Log plugin"),
                callback = function() pick(Stats.PROVIDER_READINGLOG) end,
            }},
            {{
                text = (current == Stats.PROVIDER_ACTION and "\u{2713} " or "")
                    .. (event and T(_("Dispatcher action: %1"), event) or _("Dispatcher action")),
                callback = function() pick(Stats.PROVIDER_ACTION) end,
            }},
        },
        tap_close_callback = function() self:flashLibraryOverlay(view) end,
    }
    UIManager:show(dialog)
    return dialog
end

function Library:readingLogProviderMenu()
    local Stats = require("librarystats")
    return {
        text_func = function() return self:providerMenuText() end,
        help_text = _("Built-in is this Library's reading log. Reading Log plugin opens that plugin's dashboard when it is installed. Dispatcher action runs an event you name. If the plugin or the action is missing, the built-in log opens and a note says so."),
        sub_item_table = {
            {
                text = _("Built-in"),
                radio = true,
                checked_func = function() return Stats.provider(self.settings) == Stats.PROVIDER_BUILTIN end,
                callback = function() self:setReadingLogProvider(Stats.PROVIDER_BUILTIN) end,
            },
            {
                text = _("Reading Log plugin"),
                radio = true,
                checked_func = function() return Stats.provider(self.settings) == Stats.PROVIDER_READINGLOG end,
                callback = function() self:setReadingLogProvider(Stats.PROVIDER_READINGLOG) end,
            },
            {
                text = _("Dispatcher action"),
                radio = true,
                checked_func = function() return Stats.provider(self.settings) == Stats.PROVIDER_ACTION end,
                callback = function() self:setReadingLogProvider(Stats.PROVIDER_ACTION) end,
            },
        },
    }
end

function Library:statsStyleMenuText()
    local Stats = require("librarystats")
    return T(_("Stats style: %1"), Stats.statsStyleLabel(Stats.statsStyle(self.settings)))
end

function Library:setStatsStyle(id)
    if id == "minimal" or id == "detailed" then
        self.settings.stats_style = id
    else
        self.settings.stats_style = nil
    end
    self:saveSettings()
    self:refreshOpenLog()
end

function Library:showStatsStyleDialog(view)
    local Stats = require("librarystats")
    local dialog
    local function pick(id)
        self:closeOverLibrary(dialog, view)
        self:setStatsStyle(id)
    end
    local current = Stats.statsStyle(self.settings)
    local function row(id, label)
        return {{
            text = (current == id and "\u{2713} " or "") .. _(label),
            callback = function() pick(id) end,
        }}
    end
    dialog = ButtonDialog:new{
        title = _("Stats style"),
        title_align = "center",
        buttons = {
            row("standard", "Standard"),
            row("minimal", "Minimal"),
            row("detailed", "Detailed"),
        },
        tap_close_callback = function() self:flashLibraryOverlay(view) end,
    }
    UIManager:show(dialog)
    return dialog
end

function Library:statsStyleMenu()
    local Stats = require("librarystats")
    return {
        text_func = function() return self:statsStyleMenuText() end,
        help_text = _("Standard is the default: today, this week, and the streak. Minimal is one line. Detailed adds the activity row, the month, the year, and a Today, Month, and Year switch."),
        sub_item_table = {
            {
                text = _("Standard"),
                radio = true,
                checked_func = function() return Stats.statsStyle(self.settings) == "standard" end,
                callback = function() self:setStatsStyle("standard") end,
            },
            {
                text = _("Minimal"),
                radio = true,
                checked_func = function() return Stats.statsStyle(self.settings) == "minimal" end,
                callback = function() self:setStatsStyle("minimal") end,
            },
            {
                text = _("Detailed"),
                radio = true,
                checked_func = function() return Stats.statsStyle(self.settings) == "detailed" end,
                callback = function() self:setStatsStyle("detailed") end,
            },
        },
    }
end

function Library:dailyGoalMenuText()
    local Stats = require("librarystats")
    local goal = Stats.goalOf(self.settings)
    if not goal then return _("Daily goal: Off") end
    local unit = goal.unit == "pages" and (goal.amount == 1 and _("page") or _("pages")) or _("min")
    return T(_("Daily goal: %1 %2"), goal.amount, unit)
end

function Library:setDailyGoal(mode)
    if mode == "minutes" or mode == "pages" then
        self.settings.daily_goal_on = true
        self.settings.daily_goal_unit = mode
        local amount = tonumber(self.settings.daily_goal)
        if not amount or amount < 1 then
            self.settings.daily_goal = mode == "pages" and 20 or 30
        end
    else
        self.settings.daily_goal_on = nil
    end
    self:saveSettings()
    self:refreshOpenLog()
end

function Library:showDailyGoalDialog(view)
    local dialog
    local function pick(mode)
        self:closeOverLibrary(dialog, view)
        self:setDailyGoal(mode)
    end
    local Stats = require("librarystats")
    local goal = Stats.goalOf(self.settings)
    local function mark(mode)
        if mode == "off" then return not goal end
        return goal and goal.unit == mode
    end
    dialog = ButtonDialog:new{
        title = _("Daily goal"),
        title_align = "center",
        buttons = {
            {{ text = (mark("off") and "\u{2713} " or "") .. _("Off"), callback = function() pick("off") end }},
            {{ text = (mark("minutes") and "\u{2713} " or "") .. _("30 minutes"), callback = function()
                self.settings.daily_goal = 30
                pick("minutes")
            end }},
            {{ text = (mark("pages") and "\u{2713} " or "") .. _("20 pages"), callback = function()
                self.settings.daily_goal = 20
                pick("pages")
            end }},
        },
        tap_close_callback = function() self:flashLibraryOverlay(view) end,
    }
    UIManager:show(dialog)
    return dialog
end

function Library:dailyGoalMenu()
    local Stats = require("librarystats")
    return {
        text_func = function() return self:dailyGoalMenuText() end,
        help_text = _("Off until you choose it. A thin rail under Today shows minutes or pages against the goal."),
        sub_item_table = {
            {
                text = _("Off"),
                radio = true,
                checked_func = function() return Stats.goalOf(self.settings) == nil end,
                callback = function() self:setDailyGoal("off") end,
            },
            {
                text = _("30 minutes"),
                radio = true,
                checked_func = function()
                    local goal = Stats.goalOf(self.settings)
                    return goal and goal.unit == "minutes"
                end,
                callback = function()
                    self.settings.daily_goal = 30
                    self:setDailyGoal("minutes")
                end,
            },
            {
                text = _("20 pages"),
                radio = true,
                checked_func = function()
                    local goal = Stats.goalOf(self.settings)
                    return goal and goal.unit == "pages"
                end,
                callback = function()
                    self.settings.daily_goal = 20
                    self:setDailyGoal("pages")
                end,
            },
        },
    }
end

function Library:continueStyleMenuText()
    local Stats = require("librarystats")
    local style = Stats.continueStyle(self.settings)
    return T(_("Continue reading: %1"), style == "card" and _("Card") or _("Cover row"))
end

function Library:setContinueStyle(id)
    if id == "card" then self.settings.continue_style = "card"
    else self.settings.continue_style = nil end
    self:saveSettings()
    self:refreshOpenLog()
end

function Library:showContinueStyleDialog(view)
    local Stats = require("librarystats")
    local dialog
    local function pick(id)
        self:closeOverLibrary(dialog, view)
        self:setContinueStyle(id)
    end
    local card = Stats.continueStyle(self.settings) == "card"
    dialog = ButtonDialog:new{
        title = _("Continue reading"),
        title_align = "center",
        buttons = {
            {{ text = (not card and "\u{2713} " or "") .. _("Cover row"), callback = function() pick("row") end }},
            {{ text = (card and "\u{2713} " or "") .. _("Card"), callback = function() pick("card") end }},
        },
        tap_close_callback = function() self:flashLibraryOverlay(view) end,
    }
    UIManager:show(dialog)
    return dialog
end

function Library:continueStyleMenu()
    local Stats = require("librarystats")
    return {
        text_func = function() return self:continueStyleMenuText() end,
        help_text = _("Cover row is the default: covers, a thin rail, and the percent. Card is one book at a time."),
        sub_item_table = {
            {
                text = _("Cover row"),
                radio = true,
                checked_func = function() return Stats.continueStyle(self.settings) == "row" end,
                callback = function() self:setContinueStyle("row") end,
            },
            {
                text = _("Card"),
                radio = true,
                checked_func = function() return Stats.continueStyle(self.settings) == "card" end,
                callback = function() self:setContinueStyle("card") end,
            },
        },
    }
end

function Library:yearlyGoalMenuText()
    local Stats = require("librarystats")
    local goal = Stats.yearGoalOf(self.settings)
    if not goal then return _("Yearly book goal: Off") end
    return T(_("Yearly book goal: %1"), goal.amount)
end

function Library:setYearlyGoal(amount)
    amount = tonumber(amount)
    if amount and amount >= 1 then
        self.settings.yearly_goal_on = true
        self.settings.yearly_goal = math.floor(amount)
    else
        self.settings.yearly_goal_on = nil
    end
    self:saveSettings()
    self:refreshOpenLog()
end

function Library:showYearlyGoalDialog(view)
    local Stats = require("librarystats")
    local dialog
    local function pick(amount)
        self:closeOverLibrary(dialog, view)
        self:setYearlyGoal(amount)
    end
    local goal = Stats.yearGoalOf(self.settings)
    local function mark(amount)
        if not amount then return not goal end
        return goal and goal.amount == amount
    end
    dialog = ButtonDialog:new{
        title = _("Yearly book goal"),
        title_align = "center",
        buttons = {
            {{ text = (mark(nil) and "\u{2713} " or "") .. _("Off"), callback = function() pick(nil) end }},
            {{ text = (mark(12) and "\u{2713} " or "") .. _("12 books"), callback = function() pick(12) end }},
            {{ text = (mark(24) and "\u{2713} " or "") .. _("24 books"), callback = function() pick(24) end }},
        },
        tap_close_callback = function() self:flashLibraryOverlay(view) end,
    }
    UIManager:show(dialog)
    return dialog
end

function Library:yearlyGoalMenu()
    local Stats = require("librarystats")
    return {
        text_func = function() return self:yearlyGoalMenuText() end,
        help_text = _("Off until you choose it. Finished books this year are those whose sidecar says complete and whose summary was written this year. That time is when the sidecar was saved, not a separate finish date, and a finished book with no time is not counted."),
        sub_item_table = {
            {
                text = _("Off"),
                radio = true,
                checked_func = function() return Stats.yearGoalOf(self.settings) == nil end,
                callback = function() self:setYearlyGoal(nil) end,
            },
            {
                text = _("12 books"),
                radio = true,
                checked_func = function()
                    local goal = Stats.yearGoalOf(self.settings)
                    return goal and goal.amount == 12
                end,
                callback = function() self:setYearlyGoal(12) end,
            },
            {
                text = _("24 books"),
                radio = true,
                checked_func = function()
                    local goal = Stats.yearGoalOf(self.settings)
                    return goal and goal.amount == 24
                end,
                callback = function() self:setYearlyGoal(24) end,
            },
        },
    }
end

function Library:afterCloseMode()
    return require("libraryreturn").afterClose(
        self.settings and self.settings.after_close,
        self.settings and self.settings.return_to_library)
end

function Library:afterCloseLabel()
    if self:afterCloseMode() == "filemanager" then return _("Return to file browser") end
    return _("Return to Library")
end

function Library:afterCloseMenuText()
    return T(_("After closing a book: %1"), self:afterCloseLabel())
end

function Library:setAfterClose(mode)
    local Return = require("libraryreturn")
    if mode ~= Return.LIBRARY and mode ~= Return.FILEMANAGER then return end
    self.settings.after_close = mode
    self.settings.return_to_library = mode == Return.LIBRARY
    self:saveSettings()
end

--- ☰ on the Library. Closed through closeOverLibrary so the cover grid
-- flashes the way every other picker does (libraryrefresh.lua).
function Library:showAfterCloseDialog(view)
    local Return = require("libraryreturn")
    local dialog
    local function pick(mode)
        self:setAfterClose(mode)
        self:closeOverLibrary(dialog, view)
    end
    local current = self:afterCloseMode()
    dialog = ButtonDialog:new{
        title = _("After closing a book"),
        title_align = "center",
        buttons = {
            {{
                text = (current == Return.LIBRARY and "\u{2713} " or "") .. _("Return to Library"),
                callback = function() pick(Return.LIBRARY) end,
            }},
            {{
                text = (current == Return.FILEMANAGER and "\u{2713} " or "") .. _("Return to file browser"),
                callback = function() pick(Return.FILEMANAGER) end,
            }},
        },
        tap_close_callback = function() self:flashLibraryOverlay(view) end,
    }
    UIManager:show(dialog)
    return dialog
end

function Library:afterCloseMenu()
    local Return = require("libraryreturn")
    return {
        text_func = function() return self:afterCloseMenuText() end,
        help_text = _("Return to Library paints the Library as soon as the book closes, with no file browser in between. Return to file browser is KOReader's own screen, and the Library stays closed. Choosing Library from inside a book still opens it."),
        sub_item_table = {
            {
                text = _("Return to Library"),
                radio = true,
                checked_func = function() return self:afterCloseMode() == Return.LIBRARY end,
                callback = function() self:setAfterClose(Return.LIBRARY) end,
            },
            {
                text = _("Return to file browser"),
                radio = true,
                checked_func = function() return self:afterCloseMode() == Return.FILEMANAGER end,
                callback = function() self:setAfterClose(Return.FILEMANAGER) end,
            },
        },
    }
end

function Library:startupMode()
    local start_with = G_reader_settings and G_reader_settings.readSetting
        and G_reader_settings:readSetting("start_with")
    return require("libraryreturn").startupChoice(
        self.settings and self.settings.on_startup, start_with)
end

function Library:startupLabel()
    if self:startupMode() == "last" then return _("Resume last book") end
    if self:startupMode() == "library" then return _("Open Library") end
    return _("KOReader's Start with")
end

function Library:onStartupMenuText()
    return T(_("On startup: %1"), self:startupLabel())
end

function Library:setOnStartup(mode)
    local Return = require("libraryreturn")
    if mode ~= Return.LIBRARY and mode ~= Return.LAST then return end
    self.settings.on_startup = mode
    self:saveSettings()
    if not (G_reader_settings and G_reader_settings.saveSetting) then return end
    local start_with = mode == Return.LAST and "last" or "library"
    G_reader_settings:saveSetting("start_with", start_with)
    if G_reader_settings.flush then G_reader_settings:flush() end
end

function Library:showOnStartupDialog(view)
    local Return = require("libraryreturn")
    local dialog
    local function pick(mode)
        self:setOnStartup(mode)
        self:closeOverLibrary(dialog, view)
    end
    local current = self:startupMode()
    dialog = ButtonDialog:new{
        title = _("On startup"),
        title_align = "center",
        buttons = {
            {{
                text = (current == Return.LIBRARY and "\u{2713} " or "") .. _("Open Library"),
                callback = function() pick(Return.LIBRARY) end,
            }},
            {{
                text = (current == Return.LAST and "\u{2713} " or "") .. _("Resume last book"),
                callback = function() pick(Return.LAST) end,
            }},
        },
        tap_close_callback = function() self:flashLibraryOverlay(view) end,
    }
    UIManager:show(dialog)
    return dialog
end

function Library:onStartupMenu()
    local Return = require("libraryreturn")
    return {
        text_func = function() return self:onStartupMenuText() end,
        help_text = _("Open Library is KOReader's Start with set to library. Resume last book is Start with set to the last file: KOReader opens that book, and the Library is not drawn on top of it."),
        separator = true,
        sub_item_table = {
            {
                text = _("Open Library"),
                radio = true,
                checked_func = function() return self:startupMode() == Return.LIBRARY end,
                callback = function() self:setOnStartup(Return.LIBRARY) end,
            },
            {
                text = _("Resume last book"),
                radio = true,
                checked_func = function() return self:startupMode() == Return.LAST end,
                callback = function() self:setOnStartup(Return.LAST) end,
            },
        },
    }
end

function Library:addToMainMenu(menu_items)
    local in_tools = Core.menuInTools(self.settings)
    menu_items.library = {
        text = _("Library"),
        sorting_hint = in_tools and "more_tools" or "main",
        sub_item_table = {
            {
                text = _("Open Library"),
                callback = function() self:onShowLibrary() end,
            },
            {
                text = _("Rescan library"),
                keep_menu_open = true,
                callback = function() self:onRescanLibrary() end,
                separator = true,
            },
            {
                text = _("Receive books over Wi-Fi"),
                help_text = _("Show a QR code and web address for this reader. On a phone or computer on the same Wi-Fi, open the address and send book files; they land in the Library folder. The address carries a one-time code and the receiver stops by itself after 10 quiet minutes."),
                callback = function() self:openTransfer() end,
            },
            {
                text = _("Reading log"),
                callback = function() self:onShowReadingLog() end,
            },
            {
                text = _("Highlights"),
                callback = function() self:onShowHighlights() end,
            },
            self:homePageMenu(),
            self:readingLogProviderMenu(),
            self:statsStyleMenu(),
            self:dailyGoalMenu(),
            self:continueStyleMenu(),
            self:yearlyGoalMenu(),
            self:afterCloseMenu(),
            self:onStartupMenu(),
            {
                text = _("Book finished celebration"),
                help_text = _("Show a celebration card with your reading time, pages and pace, a star rating and the next book in the series when you finish a book. The book is marked finished either way."),
                checked_func = function() return self.settings.show_book_finished ~= false end,
                callback = function()
                    self.settings.show_book_finished = self.settings.show_book_finished == false
                    self:saveSettings()
                end,
            },
            {
                text_func = function()
                    return T(_("Library folder: %1"), BD.dirpath(filemanagerutil.abbreviate(self:getRoot())))
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    filemanagerutil.showChooseDialog(_("Library folder:"), function(path)
                        self.settings.root = path
                        self:saveSettings()
                        shared.index = nil
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end, self:getRoot(), filemanagerutil.getHomeFolder())
                end,
            },
            {
                text = _("Clear cover cache"),
                help_text = _("Delete the Library's cover thumbnails. They are made again, in the background, the next time the Library is open."),
                keep_menu_open = true,
                callback = function() self:clearCoverCache() end,
            },
            {
                text = _("Include hidden folders"),
                checked_func = function() return self.settings.show_hidden end,
                callback = function()
                    self.settings.show_hidden = not self.settings.show_hidden
                    self:saveSettings()
                    shared.index = nil
                end,
            },
            {
                text = _("Merge copies of the same book"),
                help_text = _("One tile when the same book is in several formats or folders (the same title and authors, or the same Calibre id). The copy you have started is preferred, then the one you read last, then EPUB, AZW3, MOBI, PDF. The details card lists the others so you can open one. A second path to the same file is always a single book."),
                checked_func = function() return self.settings.merge_copies ~= false end,
                callback = function()
                    self.settings.merge_copies = self.settings.merge_copies == false
                    self:saveSettings()
                    shared.index = nil
                end,
            },
            {
                text = _("Show plain text and web files"),
                help_text = _("Also list TXT, HTML, Markdown and JSON. Off by default, so notes, readme files and exported highlights stay out of the library. EPUB, PDF, MOBI, AZW, AZW3, KFX, FB2, DjVu, CBZ, CBR, CB7, DOCX, RTF and CHM are always listed. Exported highlight files stay hidden either way."),
                checked_func = function() return self.settings.show_plain_text == true end,
                callback = function()
                    self.settings.show_plain_text = not self.settings.show_plain_text
                    self:saveSettings()
                    shared.index = nil
                end,
            },
            {
                text = _("Folders to skip"),
                help_text = _("Folder names the library never opens, separated by commas. The default skips KOReader's own folders, exported highlights, and common code and system folders (node_modules, .git, build, venv, __pycache__, system, Android, and others). Hidden folders stay hidden unless Include hidden folders is on. Clear the box and save to restore the default list."),
                keep_menu_open = true,
                callback = function() self:showSkipFoldersDialog() end,
                separator = true,
            },
            self:barelyMenu(),
            self:topRowMenu(),
            self:sleepCoverMenu(),
            {
                text = _("Use as SimpleUI library page"),
                help_text = _("When SimpleUI is installed, add a Library GUI action to the list it offers for its navigation bar. SimpleUI's own Library tab stays until you remove it: open SimpleUI's settings (the gear, or hold the bar), then Bars, Navigation Bar, Tabs. Remove Library and add Library GUI. Leave Home where it is, so a Reading Log module on that page stays. The bar holds at most six tabs; remove one first if it is already full. Off by default. Nothing is registered when SimpleUI is not installed, and turning this off removes the Library GUI action."),
                checked_func = function()
                    return require("librarysimpleui").enabled(self.settings)
                end,
                callback = function() self:toggleSimpleUILibrary() end,
            },
            {
                text = _("Library tab in the reader menu"),
                help_text = _("Show a Library tab (book icon) in the top menu bar while reading, next to the file browser tab."),
                checked_func = function() return self.settings.reader_tab ~= false end,
                callback = function()
                    self.settings.reader_tab = self.settings.reader_tab == false
                    self:saveSettings()
                    -- the reader rebuilds its menu tabs the next time the menu opens
                    if self.ui.document and self.ui.menu then self.ui.menu.tab_item_table = nil end
                end,
            },
            {
                text = _("Rounded keyboard in search"),
                help_text = _("Give the Library's search bar a softer on-screen keyboard: rounded keys with gaps between them on a light background, like the Kindle or a phone. Only the Library's search uses it; every other keyboard in KOReader stays as it is. This does nothing while Use KOReader's keyboard is on."),
                checked_func = function() return Core.roundedKeyboard(self.settings) end,
                callback = function()
                    self.settings.rounded_keyboard = not Core.roundedKeyboard(self.settings)
                    self:saveSettings()
                    if shared.view then shared.view:setRoundedKeyboard(self.settings.rounded_keyboard) end
                end,
            },
            {
                text = _("Use KOReader's keyboard"),
                help_text = _("Search opens KOReader's own text box and keyboard instead of the Library's. Leave this off to keep the Library keyboard."),
                checked_func = function() return Core.useKoreaderKeyboard(self.settings) end,
                callback = function()
                    self.settings.use_koreader_keyboard = not Core.useKoreaderKeyboard(self.settings)
                    self:saveSettings()
                    if shared.view then shared.view:setUseKoreaderKeyboard(self.settings.use_koreader_keyboard) end
                end,
            },
            {
                text = _("Show clock"),
                help_text = _("Show the time beside the search bar. It updates when the Library repaints, and once a minute while it is on screen."),
                checked_func = function() return Core.showClock(self.settings) end,
                callback = function()
                    self.settings.show_clock = not Core.showClock(self.settings)
                    self:saveSettings()
                    if shared.view then shared.view:setShowClock(self.settings.show_clock) end
                end,
            },
            {
                text = _("Show battery"),
                help_text = _("Show the battery beside the search bar. It updates with the clock, not on its own timer."),
                checked_func = function() return Core.showBattery(self.settings) end,
                callback = function()
                    self.settings.show_battery = not Core.showBattery(self.settings)
                    self:saveSettings()
                    if shared.view then shared.view:setShowBattery(self.settings.show_battery) end
                end,
            },
            self:statusStyleMenu(),
            self:themeMenu(),
            {
                text_func = function()
                    local size = require("librarystatus").barSize(self.settings)
                    return T(_("Status bar text: %1"), size == "match" and _("Match clock") or _("Small"))
                end,
                help_text = _("The size of the clock and the percentage when Clock and battery is set to Status bar. Small is the original face. Match clock uses the same size and weight as the battery-icon clock. The battery symbol stays KOReader's status-bar icon."),
                sub_item_table = {
                    {
                        text = _("Small"),
                        radio = true,
                        checked_func = function() return require("librarystatus").barSize(self.settings) == "small" end,
                        callback = function()
                            self.settings.status_bar_size = "small"
                            self:saveSettings()
                            if shared.view and shared.view.setStatusBarSize then shared.view:setStatusBarSize("small") end
                        end,
                    },
                    {
                        text = _("Match clock"),
                        radio = true,
                        checked_func = function() return require("librarystatus").barSize(self.settings) == "match" end,
                        callback = function()
                            self.settings.status_bar_size = "match"
                            self:saveSettings()
                            if shared.view and shared.view.setStatusBarSize then shared.view:setStatusBarSize("match") end
                        end,
                    },
                },
            },
            {
                text_func = function()
                    local mode = Core.layoutButton(self.settings)
                    return T(_("Layout button: %1"), mode == "layouts" and _("Layouts only") or _("Classic"))
                end,
                help_text = _("What the footer layout button cycles. Classic is the original four steps: cover grid, list, compact, and compact in two columns. Layouts only is cover grid, list, and a two-column list, and it does not change how big the rows are. Compact, Cover only, and List · 2 columns stay in the view menu either way. The size button always steps large, medium, small, and does not change the layout."),
                sub_item_table = {
                    {
                        text = _("Classic"),
                        radio = true,
                        checked_func = function() return Core.layoutButton(self.settings) == "classic" end,
                        callback = function()
                            self.settings.layout_button = "classic"
                            self:saveSettings()
                            if shared.view and shared.view.setLayoutButton then shared.view:setLayoutButton("classic") end
                        end,
                    },
                    {
                        text = _("Layouts only"),
                        radio = true,
                        checked_func = function() return Core.layoutButton(self.settings) == "layouts" end,
                        callback = function()
                            self.settings.layout_button = "layouts"
                            self:saveSettings()
                            if shared.view and shared.view.setLayoutButton then shared.view:setLayoutButton("layouts") end
                        end,
                    },
                },
            },
            {
                text_func = function()
                    local mode = require("librarywidgets").coverMode(self.settings)
                    return T(_("Widget covers: %1"), mode == "fill" and _("Fill") or _("Compact"))
                end,
                help_text = _("How big the covers are in Continue Reading, Recently added, and the other home widgets. Compact is the original cap of 120 pixels. Fill uses the space under the widget title. Compact is what v0.7.7 showed."),
                sub_item_table = {
                    {
                        text = _("Compact"),
                        radio = true,
                        checked_func = function() return require("librarywidgets").coverMode(self.settings) == "compact" end,
                        callback = function()
                            self.settings.widget_covers = "compact"
                            self:saveSettings()
                            if shared.view and shared.view.setWidgetCovers then shared.view:setWidgetCovers("compact") end
                        end,
                    },
                    {
                        text = _("Fill"),
                        radio = true,
                        checked_func = function() return require("librarywidgets").coverMode(self.settings) == "fill" end,
                        callback = function()
                            self.settings.widget_covers = "fill"
                            self:saveSettings()
                            if shared.view and shared.view.setWidgetCovers then shared.view:setWidgetCovers("fill") end
                        end,
                    },
                },
            },
            {
                text = _("Filter expands shelf"),
                help_text = _("On, choosing Unread, Reading or another filter hides the widgets so the book list uses that space. Off, a filter leaves the shelf expanded or collapsed exactly as it was. On is the behaviour this plugin shipped with."),
                checked_func = function() return Core.filterExpands(self.settings) end,
                callback = function()
                    self.settings.filter_expands = not Core.filterExpands(self.settings)
                    self:saveSettings()
                    if shared.view and shared.view.setFilterExpands then
                        shared.view:setFilterExpands(Core.filterExpands(self.settings))
                    end
                end,
            },
            {
                text_func = function()
                    return T(_("A–Z when short: %1"), AZ_LAYOUT_LABEL[Core.azLayout(self.settings)])
                end,
                help_text = _("One side is the original column on the right, including when the shelf is short. Auto splits the alphabet across both edges only when that column would be too short for every letter. Always split uses both edges even on a tall shelf."),
                sub_item_table = {
                    { text = _("One side"), radio = true,
                        checked_func = function() return Core.azLayout(self.settings) == "one" end,
                        callback = function() self:applyAzLayout("one") end },
                    { text = _("Auto"), radio = true,
                        checked_func = function() return Core.azLayout(self.settings) == "auto" end,
                        callback = function() self:applyAzLayout("auto") end },
                    { text = _("Always split"), radio = true,
                        checked_func = function() return Core.azLayout(self.settings) == "split" end,
                        callback = function() self:applyAzLayout("split") end },
                },
            },
            {
                text_func = function()
                    return T(_("A–Z letters: %1"), AZ_STYLE_LABEL[Core.azStyle(self.settings)])
                end,
                help_text = _("How the letters on the A–Z side strip are drawn. Bold is the original look. Regular removes the bold weight. Small uses a smaller, non-bold face while keeping the same wide touch target."),
                sub_item_table = {
                    { text = _("Bold"), radio = true,
                        checked_func = function() return Core.azStyle(self.settings) == "bold" end,
                        callback = function() self:applyAzStyle("bold") end },
                    { text = _("Regular"), radio = true,
                        checked_func = function() return Core.azStyle(self.settings) == "regular" end,
                        callback = function() self:applyAzStyle("regular") end },
                    { text = _("Small"), radio = true,
                        checked_func = function() return Core.azStyle(self.settings) == "small" end,
                        callback = function() self:applyAzStyle("small") end },
                },
            },
            {
                text = _("Letter tap keeps shelf expanded"),
                help_text = _("On, tapping a letter leaves an expanded shelf expanded. Off, a letter tap collapses it, the same as turning the page. Swipe up to expand keeps working either way."),
                checked_func = function() return Core.letterKeepsShelf(self.settings) end,
                callback = function()
                    self.settings.letter_keeps_shelf = not Core.letterKeepsShelf(self.settings)
                    self:saveSettings()
                    if shared.view and shared.view.setLetterKeepsShelf then
                        shared.view:setLetterKeepsShelf(Core.letterKeepsShelf(self.settings))
                    end
                end,
            },
            {
                text = _("Tabs along the bottom"),
                help_text = _("Move Books, Collections, Authors and Series under the footer, where a thumb can reach them. Off, they stay under the search bar. The filters and the widgets stay where they are."),
                checked_func = function() return Core.tabRow(self.settings.tab_row) == "bottom" end,
                callback = function()
                    local next_pos = Core.tabRow(self.settings.tab_row) == "bottom" and "top" or "bottom"
                    self.settings.tab_row = next_pos
                    self:saveSettings()
                    if shared.view and shared.view.setTabRow then shared.view:setTabRow(next_pos) end
                end,
            },
            {
                text = _("A–Z strip"),
                help_text = _("A letter strip down the right edge. Tap or drag a letter to jump to the first page that starts with it. Shown when books are already sorted by title, author, author then year, or series (a cover grid or single-column Compact included), and on the Authors, Collections and Genres lists. The Series list shows it when that list runs past one page. Hidden for Date added, Last read and Size, inside one series, on Compact · 2 columns, and when a search fits on one page. Showing the strip does not change the sort."),
                checked_func = function() return Core.showScrubber(self.settings) end,
                callback = function()
                    self.settings.show_scrubber = not Core.showScrubber(self.settings)
                    self:saveSettings()
                    if shared.view and shared.view.setShowScrubber then
                        shared.view:setShowScrubber(Core.showScrubber(self.settings))
                    end
                end,
            },
            {
                text = _("Word suggestions"),
                help_text = _("While you type in the search bar, a row of words from your library (titles, authors, series) appears above the keyboard. Tap one to finish the word."),
                checked_func = function() return self.settings.search_suggestions ~= false end,
                callback = function()
                    self.settings.search_suggestions = self.settings.search_suggestions == false
                    self:saveSettings()
                    if shared.view then shared.view:setSearchSuggestions(self.settings.search_suggestions) end
                end,
            },
            {
                text = _("Typo-tolerant search"),
                help_text = _("Search also finds close matches: accents and punctuation are ignored (bronte finds Brontë) and small typos are forgiven (harry poter finds Harry Potter). Exact matches stay at the top."),
                checked_func = function() return Core.fuzzySearch(self.settings) end,
                callback = function()
                    self.settings.fuzzy_search = not Core.fuzzySearch(self.settings)
                    self:saveSettings()
                    if shared.view then shared.view:setFuzzySearch(self.settings.fuzzy_search) end
                end,
            },
            self:rememberViewsMenu(),
            self:controlsMenu(),
            self:edgeBrightnessMenu(),
            self:gestureSettingsMenu(),
            self:settingsBackupMenu(),
            {
                text = _("Timing log (for testing)"),
                help_text = T(_("Write how long the Library takes to open, turn a page, switch a filter and show search results to %1, one line each. Off by default; nothing is timed while it is off."), self:timingLogPath()),
                checked_func = function() return self.settings.timing_log == true end,
                callback = function()
                    self.settings.timing_log = self.settings.timing_log ~= true or nil
                    self:saveSettings()
                    if shared.view then shared.view.timing = self:timer() end
                end,
            },
            self:topTapMenu(),
            {
                text = _("Reading presets"),
                help_text = _("Switch between Daylight Crisp, Bedtime Warm, Comic / Manga, or your saved Custom preset (contrast, font weight, spacing, margins, full refresh, frontlight, warmth and night mode). Hold Readability in the top reader bar to open this directly."),
                callback = function() self:showReadingPresetsDialog() end,
            },
            self:bezelLiftMenuItem(),
            self:footerPageTotalMenuItem(),
            self:flashGhostingMenu(),
            {
                text = _("Next in series skips finished books"),
                help_text = _("Next in series opens the next book you have not finished. Turn this off to always open the very next book."),
                checked_func = function() return self.settings.series_skip_finished ~= false end,
                callback = function()
                    self.settings.series_skip_finished = self.settings.series_skip_finished == false
                    self:saveSettings()
                end,
            },
            {
                text = _("Put Library menu in Tools → More tools"),
                help_text = _("Move the Library submenu and reader shortcuts out of KOReader's stock ☰ menu into Tools → More tools, keeping Exit on the first page of ☰. The Library book icon in the top bar stays."),
                enabled_func = function() return not Core.libraryOnlyMode(self.settings) end,
                checked_func = function() return Core.menuInTools(self.settings) end,
                callback = function() self:toggleMenuInTools() end,
            },
            {
                text = _("Library view only"),
                help_text = _("Keep only the clean metadata Library view and the Library book icon in the top menu bar. Moves all plugin menu items out of stock ☰ into Tools → More tools (keeping Exit on page 1) and turns off Colorsoft skinning, top-tap reader bar, status-bar changes, Controls panel, Book Finished modal, Reading Log shortcuts, and Sleep Screen Studio without erasing your saved choices."),
                checked_func = function() return Core.libraryOnlyMode(self.settings) end,
                callback = function() self:toggleLibraryOnlyMode() end,
            },
            self:updatesMenu(),
        },
    }
    if self.ui.document then
        if in_tools then
            self:removeReaderMainItems()
        else
            self:addReaderItem(menu_items)
            self:addBookDetailsItem(menu_items)
        end
        self:addReaderTab(menu_items)
        -- inside a book: Next / Previous in series right under Open Library
        local next_item, prev_item = self:seriesMenuItems()
        table.insert(menu_items.library.sub_item_table, 2, next_item)
        table.insert(menu_items.library.sub_item_table, 3, prev_item)
    end
end

----------------------------------------------------------------------------
-- Simple reader menu (libraryreaderpanel.lua, loaded on first use)
----------------------------------------------------------------------------

--- Tapping the top of a page opens the Library GUI bar, or KOReader's own
-- reader menu, depending on "Top tap opens". KOReader's top tap zones
-- ("readermenu_tap", "readermenu_ext_tap") call `ReaderMenu:onTapShowMenu(ges)`
-- through a method lookup, so we shadow that one method on this book's
-- ReaderMenu instance. "KOReader menu" calls that original method: the same
-- action KOReader uses for its top menu. Nothing else changes: zone order
-- and sizes, corner taps and Gesture manager actions, the swipe down from
-- the top, the Menu key and the "Show menu" action all keep KOReader's
-- behaviour, and the hook goes away with the book. KOReader's "Activate menu"
-- set to swipe only still lets the original method decide (a tap opens nothing).
function Library:hookReaderMenuTap()
    local menu = self.ui and self.ui.menu
    if not menu or rawget(menu, "_library_tap_hook") then return end
    local original = menu.onTapShowMenu
    if type(original) ~= "function" then return end
    local plugin = self
    menu._library_tap_hook = original
    menu.onTapShowMenu = function(m, ges)
        local RM = require("libraryreadermenu")
        if RM.opensLibraryBar(plugin.settings, m.activation_menu)
                and plugin:showSimpleMenu(function() return original(m, ges) end) then
            return true
        end
        return original(m, ges)
    end
end

--- Title of the open book, without building the index on a tap.
function Library:openBookTitle()
    local ui = self.ui
    local doc = ui and ui.document
    if not doc then return "" end
    local props = ui.doc_props
    if type(props) == "table" then
        local t = props.display_title or props.title
        if type(t) == "string" and t ~= "" then return t end
    end
    local index = shared.index
    local book = index and index.by_path and index.by_path[doc.file]
    if book and book.title then return book.title end
    local name = type(doc.file) == "string" and (doc.file:match("[^/]+$") or doc.file) or ""
    return Core.stem(name)
end

function Library:openBookProgress()
    local ui = self.ui
    local ok, page = pcall(function() return ui:getCurrentPage() end)
    local ok2, total = pcall(function() return ui.document:getPageCount() end)
    page = ok and tonumber(page) or nil
    total = ok2 and tonumber(total) or nil
    local pct = (page and total and total > 0) and page / total or nil
    local RM = require("libraryreadermenu")
    return RM.progressText(page, total, pct, { page_of = _("Page %d of %d") })
end

function Library:isPageBookmarked()
    local bm = self.ui and self.ui.bookmark
    if not bm or not bm.isPageBookmarked then return false end
    local ok, on = pcall(bm.isPageBookmarked, bm)
    return ok and on or false
end

--- The panel's buttons, in panel order, leaving out what this reader lacks.
function Library:simpleMenuActions()
    local ui = self.ui
    local RM = require("libraryreadermenu")
    local function send(name, ...)
        local args = { ... }
        return function() ui:handleEvent(Event:new(name, unpack(args))) end
    end
    local defs = {
        library = { label = _("Library"), icon = "book.opened",
            run = function() self:onShowLibrary() end },
        toc = { label = _("Contents"), icon = "appbar.navigation", run = send("ShowToc") },
        ["goto"] = { label = _("Go to page"), icon = "appbar.pageview", run = send("ShowGotoDialog") },
        search = { label = _("Search"), icon = "appbar.search", run = send("ShowFulltextSearchInput") },
        -- KOReader's own bottom panel: font, size, margins, spacing
        font = { label = _("Font & size"), glyph = "Aa", bold_glyph = true, run = send("ShowConfigMenu") },
        -- one tap: darker, bolder, roomier text; tap again to undo; hold: reading presets picker (libraryreadability.lua)
        readability = { label = _("Readability"), label_on = _("Undo"), glyph = "A+", bold_glyph = true,
            on = function() return self:readabilityIsOn() end,
            run = function() self:toggleReadability() end,
            hold = function() self:showReadingPresetsDialog() end },
        light = { label = _("Light"), glyph = "\u{EC98}",
            run = function()
                if not self:openControls() then
                    -- Controls panel turned off: KOReader's light dialog
                    ui:handleEvent(Event:new("ShowFlDialog"))
                end
            end },
        bookmark = { label = _("Bookmark"), label_on = _("Bookmarked"), icon = "bookmark",
            on = function() return self:isPageBookmarked() end, run = send("ToggleBookmark") },
        details = { label = _("Book details"), icon = "info",
            run = function()
                local book = self:currentBook()
                if book then self:showBookDetails(book, nil, { already_open = true }) end
            end },
    }
    local ids = RM.items({
        toc = ui.toc ~= nil,
        search = ui.search ~= nil,
        config = ui.config ~= nil,
        readability = self:readabilityAvailable(),
        light = Device:hasFrontlight() and true or false,
        bookmark = ui.bookmark ~= nil,
    })
    local out = {}
    for _, id in ipairs(ids) do
        local a = defs[id]; a.id = id
        out[#out + 1] = a
    end
    return out
end

--- Open the simple reader menu. `on_more` opens KOReader's full menu the way
-- the top tap always did. Returns true when the panel is (already) open.
function Library:showSimpleMenu(on_more)
    if shared.reader_panel then return true end
    if not (self.ui and self.ui.document) then return false end
    local ok, Panel = pcall(require, "libraryreaderpanel")
    if not ok then
        logger.warn("Library: simple reader menu unavailable", Panel)
        return false
    end
    local panel = Panel:new{
        title = self:openBookTitle(),
        subtitle = self:openBookProgress(),
        actions = self:simpleMenuActions(),
        on_more = on_more,
        on_exit = function() self:confirmExit() end,
        on_close = function(p) if shared.reader_panel == p then shared.reader_panel = nil end end,
    }
    shared.reader_panel = panel
    panel:show()
    return true
end

--- Exit KOReader, after a quick "are you sure". Same path as KOReader's own
-- ☰ → Exit: the "Exit" event (DeviceListener → menu:exitOrRestart), which
-- saves and closes the book or file browser. Our own windows are closed
-- first so nothing is left on screen to keep KOReader running.
function Library:confirmExit()
    local ConfirmBox = require("ui/widget/confirmbox")
    self:showOverLibrary(ConfirmBox:new{
        text = _("Exit KOReader?"),
        ok_text = _("Exit"),
        ok_callback = function() self:exitKOReader() end,
    })
end

function Library:exitKOReader()
    if shared.controls then UIManager:close(shared.controls); shared.controls = nil end
    if shared.reader_panel then UIManager:close(shared.reader_panel); shared.reader_panel = nil end
    local view = shared.view
    if view then
        UIManager:close(view)
        shared.view = nil
    end
    self:sendUIEvent(Event:new("Exit"))
end

local TOP_TAP_NAMES = {
    bar = _("Library GUI bar"),
    koreader = _("KOReader menu"),
}

function Library:setTopTapMode(mode)
    require("libraryreadermenu").setTopTapMode(self.settings, mode)
    self:saveSettings()
end

--- ☰ → Library → Top tap opens: the Library GUI bar (default) or KOReader's menu.
function Library:topTapMenu()
    local RM = require("libraryreadermenu")
    local items = {}
    for _, mode in ipairs(RM.TOP_TAP_MODES) do
        table.insert(items, {
            text = TOP_TAP_NAMES[mode],
            radio = true,
            checked_func = function() return RM.topTapMode(self.settings) == mode end,
            callback = function() self:setTopTapMode(mode) end,
        })
    end
    return {
        text_func = function()
            return T(_("Top tap opens: %1"), TOP_TAP_NAMES[RM.topTapMode(self.settings)])
        end,
        help_text = _("What a tap at the top of the page does while you are reading. Library GUI bar opens the small menu (Library, Contents, Go to page, Search, Font & size, Readability, Light, Bookmark, Book details and Exit); More… there opens KOReader's full reader menu. KOReader menu opens KOReader's own reader menu on that tap. A swipe down from the top opens KOReader's menu with either choice. The Library screen stays as it is, and the search keyboard follows Use KOReader's keyboard."),
        sub_item_table = items,
    }
end

----------------------------------------------------------------------------
-- Readability (simple reader menu), see libraryreadability.lua
----------------------------------------------------------------------------

--- Only for reflowable books (EPUB, FB2, HTML…): their font, spacing and
-- margins are KOReader's "configurable" options. PDFs and comics have none.
function Library:readabilityAvailable()
    local ui = self.ui
    local doc = ui and ui.document
    return (doc and ui.rolling and ui.font and ui.typeset and type(doc.configurable) == "table") and true or false
end

function Library:readabilityState()
    local ds = self.ui and self.ui.doc_settings
    return ds and ds:readSetting("library_readability")
end

function Library:readingPresetState()
    local ds = self.ui and self.ui.doc_settings
    if ds and type(ds.readSetting) == "function" then
        return ds:readSetting("library_readability")
    end
    return self.settings and self.settings.reading_preset_state or nil
end

function Library:saveReadingPresetState(state)
    local ds = self.ui and self.ui.doc_settings
    if ds and type(ds.saveSetting) == "function" then
        if state == nil then
            if type(ds.delSetting) == "function" then ds:delSetting("library_readability") end
        else
            ds:saveSetting("library_readability", state)
        end
        return
    end
    if self.settings then
        self.settings.reading_preset_state = state
        self:saveSettings()
    end
end

function Library:readabilityIsOn()
    return require("libraryreadability").isOn(self:readabilityState())
end

--- Hardware frontlight bounds (fl_min, fl_max), or nil when unavailable.
function Library:readingLightBounds()
    if not Device:hasFrontlight() then return nil end
    local ok, p = pcall(Device.getPowerDevice, Device)
    if not ok or type(p) ~= "table" then return nil end
    local lo, hi = tonumber(p.fl_min), tonumber(p.fl_max)
    if not lo or not hi or hi <= lo then return nil end
    return { fl_min = lo, fl_max = hi }
end

--- The book's current values, read from KOReader.
function Library:readabilitySnapshot()
    local ui = self.ui
    local c = ui.document.configurable
    local s = {
        font_gamma = c.font_gamma,
        font_base_weight = c.font_base_weight,
        line_spacing = c.line_spacing,
        t_page_margin = c.t_page_margin,
        b_page_margin = c.b_page_margin,
        sync_t_b_page_margins = c.sync_t_b_page_margins,
    }
    if type(c.h_page_margins) == "table" then s.h_page_margins = { c.h_page_margins[1], c.h_page_margins[2] } end
    if ui.typography and ui.typography.hyphenation ~= nil then s.hyphenation = ui.typography.hyphenation and true or false end
    if type(UIManager.getRefreshRate) == "function" then
        local ok, rate = pcall(UIManager.getRefreshRate, UIManager)
        if ok and tonumber(rate) then s.full_refresh_count = tonumber(rate) end
    end
    return s
end

--- Full reading preset snapshot: typography (when reflowable) + refresh rate +
-- frontlight intensity/warmth + night mode.
function Library:readingPresetSnapshot()
    local s = self:readabilityAvailable() and self:readabilitySnapshot() or {}
    if s.full_refresh_count == nil and type(UIManager.getRefreshRate) == "function" then
        local ok, rate = pcall(UIManager.getRefreshRate, UIManager)
        if ok and tonumber(rate) then s.full_refresh_count = tonumber(rate) end
    end
    if Device:hasFrontlight() then
        local ok, p = pcall(Device.getPowerDevice, Device)
        if ok and type(p) == "table" and type(p.frontlightIntensity) == "function" then
            local ok_i, v = pcall(p.frontlightIntensity, p)
            if ok_i and tonumber(v) then s.frontlight_intensity = tonumber(v) end
        end
    end
    if Device:hasNaturalLight() then
        local ok, p = pcall(Device.getPowerDevice, Device)
        if ok and type(p) == "table" and type(p.frontlightWarmth) == "function" then
            local ok_w, v = pcall(p.frontlightWarmth, p)
            if ok_w and tonumber(v) then s.frontlight_warmth = tonumber(v) end
        end
    end
    if G_reader_settings and type(G_reader_settings.isTrue) == "function" then
        s.night_mode = G_reader_settings:isTrue("night_mode") and true or false
    end
    return s
end

--- Set values the way KOReader's own bottom menu does: its events (which
-- also update the book's saved options), wrapped in BatchedUpdate so the
-- book is laid out again once, not once per setting. Also applies refresh
-- rate, frontlight, warmth and night mode when present in `ch`.
function Library:applyReadabilityValues(ch)
    if type(ch) ~= "table" then return end
    local ui = self.ui
    local has_typo = ch.font_gamma ~= nil or ch.font_base_weight ~= nil or ch.line_spacing ~= nil
        or ch.h_page_margins ~= nil or ch.t_page_margin ~= nil or ch.b_page_margin ~= nil
        or ch.sync_t_b_page_margins ~= nil or ch.hyphenation ~= nil
    if has_typo and self:readabilityAvailable() then
        local c = ui.document.configurable
        local function send(name, ...) ui:handleEvent(Event:new(name, ...)) end
        send("BatchedUpdate")
        if ch.font_gamma ~= nil then send("SetFontGamma", ch.font_gamma) end
        if ch.font_base_weight ~= nil then send("SetFontBaseWeight", ch.font_base_weight) end
        if ch.line_spacing ~= nil then send("SetLineSpace", ch.line_spacing) end
        if ch.h_page_margins ~= nil or ch.t_page_margin ~= nil or ch.b_page_margin ~= nil then
            local h = ch.h_page_margins or c.h_page_margins or { 10, 10 }
            local t = ch.t_page_margin ~= nil and ch.t_page_margin or c.t_page_margin
            local b = ch.b_page_margin ~= nil and ch.b_page_margin or c.b_page_margin
            -- the bottom menu stores these itself; events alone do not
            c.h_page_margins = { h[1], h[2] }
            c.t_page_margin, c.b_page_margin = t, b
            send("SetPageHorizMargins", { h[1], h[2] })
            send("SetPageTopAndBottomMargin", { t, b })
        end
        if ch.sync_t_b_page_margins ~= nil then
            c.sync_t_b_page_margins = ch.sync_t_b_page_margins
            if ui.typeset then ui.typeset.sync_t_b_page_margins = ch.sync_t_b_page_margins == 1 end
        end
        if ch.hyphenation ~= nil and ui.typography then
            -- no event for this one: same two calls as KOReader's Hyphenation menu
            ui.typography.hyphenation = ch.hyphenation
            pcall(ui.document.setTextHyphenation, ui.document, ch.hyphenation)
            send("UpdatePos")
        end
        send("BatchedUpdateDone")
    end
    if ch.full_refresh_count ~= nil and type(UIManager.setRefreshRate) == "function" then
        UIManager:setRefreshRate(ch.full_refresh_count)
    end
    if ch.frontlight_intensity ~= nil and Device:hasFrontlight() then
        local ok, p = pcall(Device.getPowerDevice, Device)
        if ok and type(p) == "table" then
            local v = tonumber(ch.frontlight_intensity)
            local fl_min = tonumber(p.fl_min) or 0
            if v then
                if v <= fl_min and type(p.turnOffFrontlight) == "function" then
                    pcall(p.turnOffFrontlight, p)
                else
                    if type(p.setIntensity) == "function" then pcall(p.setIntensity, p, v) end
                    if type(p.isFrontlightOff) == "function" and p:isFrontlightOff()
                            and type(p.turnOnFrontlight) == "function" then
                        pcall(p.turnOnFrontlight, p)
                    end
                end
                if type(p.updateResumeFrontlightState) == "function" then
                    pcall(p.updateResumeFrontlightState, p)
                end
            end
        end
    end
    if ch.frontlight_warmth ~= nil and Device:hasNaturalLight() then
        local ok, p = pcall(Device.getPowerDevice, Device)
        if ok and type(p) == "table" and type(p.setWarmth) == "function" then
            local v = tonumber(ch.frontlight_warmth)
            if v then pcall(p.setWarmth, p, v) end
        end
    end
    if ch.night_mode ~= nil and G_reader_settings and type(G_reader_settings.isTrue) == "function" then
        local cur_night = G_reader_settings:isTrue("night_mode") and true or false
        if cur_night ~= (ch.night_mode and true or false) then
            self:sendUIEvent(Event:new("ToggleNightMode"))
        end
    end
end

--- One tap: apply the preset (remembering this book's values), or undo it.
function Library:toggleReadability()
    if not self:readabilityAvailable() then return end
    local R = require("libraryreadability")
    local ds = self.ui.doc_settings
    local state = self:readabilityState()
    local msg
    if R.isOn(state) then
        local ch
        if state.profile then
            ch = R.restoreProfile(state, self:readingPresetSnapshot())
        else
            ch = R.restore(state, self:readabilitySnapshot())
        end
        ds:delSetting("library_readability")
        self:applyReadabilityValues(ch)
        msg = _("Readability off: this book's own settings are back.")
    else
        local cur = self:readabilitySnapshot()
        local ch, new_state = R.apply(cur)
        if not ch then
            msg = _("This book already reads that way.")
        else
            ds:saveSetting("library_readability", new_state)
            self:applyReadabilityValues(ch)
            msg = _("Readability on: darker, bolder text with more space. Tap Readability again to undo, or hold for presets.")
        end
    end
    self:showOverLibrary(InfoMessage:new{ text = msg, timeout = 2 })
end

local READING_PRESET_LABELS = {
    daylight = _("Daylight Crisp"),
    bedtime = _("Bedtime Warm"),
    comic = _("Comic / Manga"),
    custom = _("Custom"),
}

local READING_PRESET_HINTS = {
    daylight = _("crisp text, cool light"),
    bedtime = _("night mode, warm light"),
    comic = _("every-page refresh, bright light"),
    custom = _("saved settings"),
}

--- Apply a named multi-profile reading preset (daylight | bedtime | comic | custom).
function Library:applyReadingPreset(profile_id)
    local R = require("libraryreadability")
    local custom = self.settings and self.settings.custom_reading_preset or nil
    local cur = self:readingPresetSnapshot()
    local bounds = self:readingLightBounds()
    local existing = self:readingPresetState()
    local label = READING_PRESET_LABELS[profile_id] or profile_id
    if profile_id == "custom" and (type(custom) ~= "table" or next(custom) == nil) then
        self:showOverLibrary(InfoMessage:new{ text = _("No custom preset saved yet."), timeout = 2 })
        return false
    end
    local ch, new_state = R.applyProfile(profile_id, cur, custom, bounds, existing)
    if not ch then
        self:showOverLibrary(InfoMessage:new{ text = T(_("Already using %1."), label), timeout = 2 })
        return false
    end
    self:saveReadingPresetState(new_state)
    self:applyReadabilityValues(ch)
    self:showOverLibrary(InfoMessage:new{ text = T(_("Reading preset: %1"), label), timeout = 2 })
    return true
end

--- Save the current reading settings as the reusable Custom preset.
function Library:saveCustomReadingPreset()
    local R = require("libraryreadability")
    local snap = R.captureCustom(self:readingPresetSnapshot())
    if not snap then
        self:showOverLibrary(InfoMessage:new{ text = _("Nothing to save."), timeout = 2 })
        return false
    end
    self.settings = self.settings or {}
    self.settings.custom_reading_preset = snap
    self:saveSettings()
    self:showOverLibrary(InfoMessage:new{ text = _("Saved current settings as Custom preset."), timeout = 2 })
    return true
end

--- Restore the original settings saved before the active reading preset was applied.
function Library:restoreReadingPreset()
    local R = require("libraryreadability")
    local state = self:readingPresetState()
    if not R.isOn(state) then return false end
    local ch = R.restoreProfile(state, self:readingPresetSnapshot())
    self:saveReadingPresetState(nil)
    self:applyReadabilityValues(ch)
    self:showOverLibrary(InfoMessage:new{ text = _("Original reading settings restored."), timeout = 2 })
    return true
end

--- Picker dialog for Multi-Profile Reading Presets (Daylight Crisp, Bedtime Warm,
-- Comic / Manga, Custom, Save current as Custom, Restore original).
function Library:showReadingPresetsDialog()
    local R = require("libraryreadability")
    local state = self:readingPresetState()
    local active = R.activeProfile(state)
    local has_custom = type(self.settings and self.settings.custom_reading_preset) == "table"
        and next(self.settings.custom_reading_preset) ~= nil
    local dialog
    local function close() self:closeOverLibrary(dialog) end
    local rows = {}
    local function addProfileRow(id)
        local mark = (active == id) and "✓ " or ""
        local title = READING_PRESET_LABELS[id] or id
        local hint = READING_PRESET_HINTS[id]
        local label = hint and (mark .. title .. " — " .. hint) or (mark .. title)
        rows[#rows + 1] = {
            {
                text = label,
                callback = function()
                    close()
                    self:applyReadingPreset(id)
                end,
            },
        }
    end
    for _, id in ipairs(R.PROFILE_ORDER) do
        if id ~= "custom" or has_custom then
            addProfileRow(id)
        end
    end
    rows[#rows + 1] = {
        {
            text = has_custom and _("Update Custom from current") or _("Save current as Custom"),
            callback = function()
                close()
                self:saveCustomReadingPreset()
            end,
        },
    }
    if R.isOn(state) then
        rows[#rows + 1] = {
            {
                text = _("Restore original settings"),
                callback = function()
                    close()
                    self:restoreReadingPreset()
                end,
            },
        }
    end
    dialog = ButtonDialog:new{
        title = _("Reading presets"),
        title_align = "center",
        buttons = rows,
    }
    self:showOverLibrary(dialog)
    return dialog
end

function Library:onShowReadingPresets()
    self:showReadingPresetsDialog()
    return true
end

----------------------------------------------------------------------------
-- Status bar above the bezel (Kindle Colorsoft), see librarybezel.lua
----------------------------------------------------------------------------

function Library:readerFooter()
    local view = self.ui and self.ui.view
    local footer = view and view.footer
    if footer and type(footer.settings) == "table" then return footer end
end

--- Set KOReader's status bar bottom margin the same way its own
-- "Bottom margin" spinner does, so the change is a normal KOReader setting.
function Library:setFooterBottomMargin(footer, value)
    footer.settings.container_bottom_padding = value
    footer.bottom_padding = Device.screen:scaleBySize(value)
    if type(footer.refreshFooter) == "function" then
        pcall(footer.refreshFooter, footer, true, true)
    end
end

function Library:liftFooterAboveBezel()
    local footer = self:readerFooter()
    if not footer then return end
    local Bezel = require("librarybezel")
    local current = footer.settings.container_bottom_padding
    local value = Bezel.plan{
        model = Device.model,
        enabled = self.settings.bezel_lift,
        current = current,
        prev = self.settings.bezel_prev,
    }
    if not value then return end
    self.settings.bezel_prev = tonumber(current) or Bezel.DEFAULT
    self:saveSettings()
    self:setFooterBottomMargin(footer, value)
end

function Library:onReaderReady()
    if Core.libraryOnlyMode(self.settings) then return end
    self:liftFooterAboveBezel()
    self:applyFooterPageTotal()
    self:hookFooterGestures()
end

function Library:bezelLiftMenuItem()
    local Bezel = require("librarybezel")
    return {
        text = _("Keep status bar above the bezel"),
        help_text = _("On the Kindle Colorsoft the screen runs a few pixels under the frame, so the status bar at the bottom of the page is partly hidden. This raises KOReader's status bar bottom margin a little, once, if you have not changed it yourself. Turning it off puts the old margin back. You can also set it by hand in the reader's settings: Status bar > Configure items > Bottom margin."),
        enabled_func = function() return Bezel.affected(Device.model) end,
        checked_func = function() return self.settings.bezel_lift ~= false end,
        callback = function()
            local turning_on = self.settings.bezel_lift == false
            self.settings.bezel_lift = turning_on
            local footer = self:readerFooter()
            if turning_on then
                self:saveSettings()
                self:liftFooterAboveBezel()
                return
            end
            local current = footer and footer.settings.container_bottom_padding
            if not footer then
                local stored = G_reader_settings:readSetting("footer")
                current = type(stored) == "table" and stored.container_bottom_padding or nil
            end
            local back = Bezel.restore(current, self.settings.bezel_prev)
            self.settings.bezel_prev = nil
            self:saveSettings()
            if back then
                if footer then
                    self:setFooterBottomMargin(footer, back)
                else
                    G_reader_settings:readSetting("footer").container_bottom_padding = back
                end
            end
        end,
    }
end

----------------------------------------------------------------------------
-- Reader status bar: page out of total, short tap cycle (libraryfooter.lua)
----------------------------------------------------------------------------

local FOOTER_VIEW_NAMES = {
    page_progress = _("Current page"),
    chapter_time_to_read = _("Time left in chapter"),
    book_time_to_read = _("Time left in book"),
    percentage = _("Percent read"),
    pages_left = _("Pages left in chapter"),
    time = _("Clock"),
}

function Library:footerModeName(footer)
    local Footer = require("libraryfooter")
    local name = Footer.modeName(footer, G_reader_settings:readSetting("reader_footer_mode"))
    if footer and (footer.mode == 0 or (footer.mode_list and footer.mode == footer.mode_list.off)) then
        return "off"
    end
    return name
end

--- Switch KOReader's status bar to one named view, the same way tapping
-- the bar does, and remember it so it is still there in the next book.
function Library:setFooterMode(footer, name)
    local Footer = require("libraryfooter")
    local mode = Footer.MODE[name]
    if footer then
        if type(footer.settings) == "table" and name ~= "off" then
            footer.settings[name] = true
        end
        if type(footer.mode_list) == "table" and footer.mode_list[name] ~= nil then
            mode = footer.mode_list[name]
        end
        if type(footer.applyFooterMode) == "function" then
            pcall(footer.applyFooterMode, footer, mode)
        else
            footer.mode = mode
        end
        if type(footer.onUpdateFooter) == "function" then
            pcall(footer.onUpdateFooter, footer, true)
        elseif type(footer.refreshFooter) == "function" then
            pcall(footer.refreshFooter, footer, true, true)
        end
        if footer.settings then
            G_reader_settings:saveSetting("footer", footer.settings)
        end
    elseif name ~= "off" then
        local stored = G_reader_settings:readSetting("footer")
        if type(stored) == "table" then
            stored[name] = true
            G_reader_settings:saveSetting("footer", stored)
        end
    end
    G_reader_settings:saveSetting("reader_footer_mode", mode)
end

function Library:applyFooterPageTotal()
    local Footer = require("libraryfooter")
    local footer = self:readerFooter()
    local current = Footer.modeName(footer, G_reader_settings:readSetting("reader_footer_mode"))
    local all_at_once = footer and footer.settings and footer.settings.all_at_once
    local value = Footer.plan{
        enabled = self.settings.footer_page_total,
        current = current,
        prev = self.settings.footer_page_total_prev,
        all_at_once = all_at_once,
    }
    if not value then return end
    self.settings.footer_page_total_prev = current
    self:saveSettings()
    self:setFooterMode(footer, value)
end

function Library:hookFooterGestures()
    local footer = self:readerFooter()
    if not footer or rawget(footer, "_library_footer_hook") then return end
    footer._library_footer_hook = true
    local plugin = self
    local original_hold = footer.onHoldFooter
    local original_cycle = footer.onToggleFooterMode

    footer.onHoldFooter = function(f, ges)
        local Footer = require("libraryfooter")
        local view = plugin.ui and plugin.ui.view
        local content = f.footer_content
        local dimen = content and content.dimen
        local has_dimen = type(dimen) == "table" and type(dimen.contains) == "function"
        local inside = false
        if has_dimen and ges and ges.pos then
            local ok, hit = pcall(dimen.contains, dimen, ges.pos)
            inside = ok and hit == true
        end
        if Footer.shouldClaimHold{
            enabled = plugin.settings.footer_page_total,
            footer_visible = view and view.footer_visible,
            has_dimen = has_dimen,
            inside = inside,
        } then
            plugin:showFooterPicker()
            return true
        end
        if type(original_hold) == "function" then
            return original_hold(f, ges)
        end
    end

    footer.onToggleFooterMode = function(f, ...)
        local Footer = require("libraryfooter")
        if not Footer.shouldCycle{
            enabled = plugin.settings.footer_page_total,
            all_at_once = f.settings and f.settings.all_at_once,
        } then
            if type(original_cycle) == "function" then
                return original_cycle(f, ...)
            end
            return
        end
        local current = plugin:footerModeName(f)
        local nxt = Footer.next(Footer.enabledSet(plugin.settings.footer_cycle), current)
        if not nxt then return true end
        plugin:setFooterMode(f, nxt)
        return true
    end
end

function Library:footerMinutesForPages(stats, pages)
    if not stats or not pages then return nil end
    local avg = tonumber(stats.avg_time)
    if avg then return pages * avg / 60 end
    if type(stats.getTimeForPages) == "function" then
        local ok, s = pcall(stats.getTimeForPages, stats, pages)
        if not ok then return nil end
        if type(s) == "number" then return s / 60 end
        return require("libraryfooter").parseClockToMinutes(s)
    end
end

function Library:footerLabelInfo(footer)
    local info = {}
    if not footer then return info end
    info.page = tonumber(footer.pageno)
    info.pages = tonumber(footer.pages)
    info.percent = tonumber(footer.percent_finished)
    local twelve = G_reader_settings.isTrue and G_reader_settings:isTrue("twelve_hour_clock")
    info.clock = os.date(twelve and "%I:%M %p" or "%H:%M")
    if twelve then info.clock = info.clock:gsub("^0", "") end
    local ui = self.ui
    local toc = ui and ui.toc
    if toc and type(toc.getChapterPagesLeft) == "function" and footer.pageno then
        local ok, left = pcall(toc.getChapterPagesLeft, toc, footer.pageno)
        if ok then info.chapter_left = tonumber(left) end
    end
    local stats = ui and ui.statistics
    local doc = ui and ui.document
    if stats then
        if info.chapter_left then
            info.chapter_min = self:footerMinutesForPages(stats, info.chapter_left)
        end
        if doc and type(doc.getTotalPagesLeft) == "function" and footer.pageno then
            local ok, left = pcall(doc.getTotalPagesLeft, doc, footer.pageno)
            if ok then info.book_min = self:footerMinutesForPages(stats, tonumber(left)) end
        end
    end
    return info
end

function Library:showFooterPicker()
    local Footer = require("libraryfooter")
    local footer = self:readerFooter()
    local info = self:footerLabelInfo(footer)
    local enabled = Footer.enabledSet(self.settings.footer_cycle)
    local current = self:footerModeName(footer)
    local dialog
    local buttons = {}
    for _, v in ipairs(Footer.VIEWS) do
        local id = v.id
        local label = Footer.viewLabel(id, info) or FOOTER_VIEW_NAMES[id] or id
        if current == id then
            label = "\u{2713} " .. label
        end
        local mark = enabled[id] and "\u{2611}" or "\u{2610}"
        buttons[#buttons + 1] = {
            {
                text = label,
                callback = function()
                    UIManager:close(dialog)
                    self:setFooterMode(footer, id)
                end,
            },
            {
                text = "  " .. mark .. "  ",
                callback = function()
                    local new_set = Footer.toggle(self.settings.footer_cycle, id)
                    if not new_set then return end
                    self.settings.footer_cycle = new_set
                    self:saveSettings()
                    if current ~= "off" then
                        local show = Footer.currentAfterToggle(new_set, current, id)
                        if show and show ~= current then
                            self:setFooterMode(footer, show)
                        end
                    end
                    UIManager:close(dialog)
                    self:showFooterPicker()
                end,
            },
        }
    end
    local function act(text, ev)
        buttons[#buttons + 1] = { {
            text = text,
            callback = function()
                UIManager:close(dialog)
                if ev then
                    if self.ui then self.ui:handleEvent(Event:new(ev)) end
                else
                    self:setFooterMode(footer, "off")
                end
            end,
        } }
    end
    act(_("Skim\u{2026}"), "ShowSkimtoDialog")
    act(_("Go to page\u{2026}"), "ShowGotoDialog")
    act(_("Show nothing"))
    dialog = ButtonDialog:new{
        title = _("Status bar"),
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(dialog)
    return dialog
end

function Library:footerPageTotalMenuItem()
    return {
        text = _("Show page number out of total"),
        help_text = _("When you open a book, the status bar at the bottom of the page shows the current page out of the total (for example 42 / 310), once, if it was showing pages left and you have not changed it yourself. Turning this off puts the old item back. Long-press the status bar to pick what it shows and which items a tap cycles through: current page, time left in the chapter, time left in the book, percent read, pages left in the chapter, and the clock. The same list has Skim, Go to page, and Show nothing (a tap brings the bar back)."),
        checked_func = function() return self.settings.footer_page_total ~= false end,
        callback = function()
            local Footer = require("libraryfooter")
            local turning_on = self.settings.footer_page_total == false
            self.settings.footer_page_total = turning_on
            local footer = self:readerFooter()
            if turning_on then
                self:saveSettings()
                self:applyFooterPageTotal()
                return
            end
            local current = Footer.modeName(footer, G_reader_settings:readSetting("reader_footer_mode"))
            local back = Footer.restore(current, self.settings.footer_page_total_prev)
            self.settings.footer_page_total_prev = nil
            self:saveSettings()
            if back then
                self:setFooterMode(footer, back)
            end
        end,
    }
end

function Library:flashGhostingMenu()
    local Refresh = require("libraryrefresh")
    local names = {
        [Refresh.ALWAYS] = _("every page"),
        [Refresh.NEVER] = _("never"),
    }
    local function everyLabel()
        local n = Refresh.DEFAULT_EVERY
        if type(UIManager.getRefreshRate) == "function" then
            local ok, rate = pcall(UIManager.getRefreshRate, UIManager)
            if ok and tonumber(rate) ~= nil then n = tonumber(rate) end
        elseif _G.G_reader_settings and type(G_reader_settings.readSetting) == "function" then
            n = tonumber(G_reader_settings:readSetting("full_refresh_count")) or n
        end
        if n <= 0 then return _("KOReader setting (no page flashes)") end
        return T(_("every %1 pages (KOReader setting)"), n)
    end
    local items = {}
    for _, choice in ipairs(Refresh.CHOICES) do
        table.insert(items, {
            text_func = function()
                if choice == Refresh.SETTING then return everyLabel() end
                return names[choice]
            end,
            radio = true,
            checked_func = function()
                return Refresh.choice(self.settings.flash_ghosting) == choice
            end,
            callback = function()
                self.settings.flash_ghosting = choice
                self:saveSettings()
            end,
        })
    end
    return {
        text_func = function()
            local current = Refresh.choice(self.settings.flash_ghosting)
            local label = current == Refresh.SETTING and everyLabel() or names[current]
            return T(_("Flash to clear ghosting: %1"), label)
        end,
        help_text = _("On e-ink, a flashing refresh clears leftover cover images. By default this follows KOReader's own full-refresh setting (every 6 pages unless you changed that): the Library flashes every N page turns, and whenever you switch tabs or open a shelf. Choose every page, KOReader's setting, or never. Closing a menu or dialog over the Library always flashes the whole screen, including the A–Z strip, and Never does not turn that off. Does nothing on LCD screens or the emulator for page turns. Dragging the A–Z strip keeps its fast refresh."),
        enabled_func = function()
            return Device and type(Device.hasEinkScreen) == "function" and Device:hasEinkScreen() == true
        end,
        sub_item_table = items,
    }
end

----------------------------------------------------------------------------
-- Keep the index fresh
----------------------------------------------------------------------------

--- While a book is open: save where its text starts and where its first
-- chapter ends (from the table of contents) in the book's sidecar, so the
-- Library can tell Unread / Barely started / Reading without opening books.
-- Worked out once per book layout. Runs on CloseDocument (the sidecar is
-- written right after it) and on SaveSettings while the book is still open
-- (suspend, autosave).
function Library:saveChapterMarks()
    local doc, toc, ds = self.ui.document, self.ui.toc, self.ui.doc_settings
    if not (doc and toc and ds and toc.fillToc) then return end
    local ok, pages = pcall(doc.getPageCount, doc)
    if not ok or not pages then return end
    local key = tostring(doc.file) .. ":" .. tostring(pages)
    if self._marks_for == key then return end
    local ok2, marks = pcall(function()
        toc:fillToc()
        return Core.tocMarks(toc.toc, pages)
    end)
    if not ok2 then logger.warn("Library: chapter marks failed:", marks); return end
    self._marks_for = key
    if Core.sameMarks(ds:readSetting("library_marks"), marks) then return end
    if marks then ds:saveSetting("library_marks", marks) else ds:delSetting("library_marks") end
end

function Library:onSaveSettings() self:saveChapterMarks() end

function Library:onCloseDocument()
    self:saveChapterMarks()
    if self.ui.document and shared.index then
        shared.index:refreshBook(self.ui.document.file)
    end
    -- Any close, including one that did not start in the Library. The file
    -- browser that comes next reads this once.
    shared.closed_book = true
    require("librarystats").invalidate()
end

function Library:onResume()
    require("librarystats").invalidate()
end

--- A custom cover was set or removed in Book information: drop our thumbnail.
function Library:onInvalidateMetadataCache(file)
    if not file then return end
    local Covers = require("librarycovers")
    Covers.getStore():forget(file)
    if shared.view then
        shared.view.cover_cache:clear()
        shared.view:refreshBody()
    end
end

function Library:clearCoverCache()
    local Covers = require("librarycovers")
    local store = Covers.getStore()
    Covers.kill()
    local n, bytes = store:usage()
    store:clear()
    if shared.view then
        shared.view.cover_cache:clear()
        shared.view:refreshBody(true)
    end
    self:showOverLibrary(InfoMessage:new{
        text = T(_("Removed %1 cover thumbnails (%2)."), n, Core.formatSize(bytes)),
        timeout = 2,
    })
end

function Library:onBookMetadataChanged()
    -- Edited title/author: re-read all metadata next time.
    if shared.index then
        shared.index.needs_build = true
        shared.index.force_next = true
    end
end

return Library

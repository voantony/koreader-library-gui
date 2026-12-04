--[[--
Pure data logic for the Library plugin.

This module has no KOReader dependencies so it can be unit-tested with a
plain LuaJIT interpreter. Everything that touches the device (file system,
metadata, reading status) is passed in as a function.
]]

local Year = require("libraryyear")

local Core = {}

Core.UNKNOWN = "\u{FFFF}" -- sorts after every real name

--- A 4-digit publication year, or nil. See libraryyear.lua.
Core.publicationYear = Year.fromValue
Core.yearFromProps = Year.fromProps
Core.yearFromOpf = Year.fromOpf
Core.epubPublicationYear = Year.fromEpub

Core.GROUPINGS = { "author", "series", "status", "format", "folder" }

Core.STATUSES = { "reading", "new", "abandoned", "complete" }

----------------------------------------------------------------------------
-- Small helpers
----------------------------------------------------------------------------

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function lower(s)
    return s and s:lower() or ""
end

--- Split a path into directory and file name.
function Core.splitPath(path)
    local dir, name = path:match("^(.*)/([^/]+)$")
    if not dir then
        return "", path
    end
    return dir, name
end

--- Lower-cased extension of a file name, or "" when there is none.
function Core.extension(name)
    local ext = name:match("%.([^./]+)$")
    return ext and ext:lower() or ""
end

--- File name without its extension.
function Core.stem(name)
    return name:match("^(.+)%.[^./]+$") or name
end

--- Path of `path` relative to `root`, or "" when it is the root itself.
function Core.relativeDir(root, path)
    root = root:gsub("/+$", "")
    if path == root then return "" end
    local prefix = root .. "/"
    if path:sub(1, #prefix) == prefix then
        return path:sub(#prefix + 1)
    end
    return path
end

--- KOReader stores several authors as one string joined with newlines.
-- Calibre and some EPUBs use ";" or " & " instead. Returns a list.
function Core.splitAuthors(authors)
    local list = {}
    if type(authors) ~= "string" or authors == "" then
        return list
    end
    local normalized = authors:gsub("\r", ""):gsub(";", "\n"):gsub(" & ", "\n")
    local seen = {}
    for part in normalized:gmatch("[^\n]+") do
        part = trim(part)
        if part ~= "" and not seen[part] then
            seen[part] = true
            table.insert(list, part)
        end
    end
    return list
end

----------------------------------------------------------------------------
-- What counts as a book
----------------------------------------------------------------------------

-- Book formats the Library lists. KOReader's DocumentRegistry also accepts
-- scripts and config files (crengine registers .sh, .lua, .py, .js, .json,
-- .ini, .log ... as plain text), so "KOReader can open it" is not enough.
-- TXT, HTML, Markdown and JSON are plain text and web files: off unless
-- "Show plain text and web files" is on (opts.plain).
Core.BOOK_EXTENSIONS = {
    epub = true, pdf = true, mobi = true, azw3 = true, azw = true, prc = true, kfx = true,
    fb2 = true, cbz = true, cbr = true, cb7 = true, djvu = true, djv = true,
    xps = true, chm = true, docx = true, rtf = true, odt = true,
}

Core.PLAIN_EXTENSIONS = {
    txt = true, html = true, htm = true, md = true, markdown = true, json = true,
}

-- Never books, even if a later edit adds them above by mistake.
Core.NON_BOOK_EXTENSIONS = {
    sh = true, lua = true, py = true, js = true, ini = true, log = true,
}

--- A plain-text export of highlights or annotations, not a book.
-- Only TXT / HTML / Markdown / JSON. An EPUB whose title contains the word
-- is still a book.
function Core.isExportedNote(name)
    if type(name) ~= "string" then return false end
    local _, base = Core.splitPath(name)
    local ext = Core.extension(base)
    if not Core.PLAIN_EXTENSIONS[ext] then return false end
    local stem = Core.stem(base):lower():gsub("_", " ")
    if stem == "my clippings" or stem == "clippings" or stem == "annotations"
            or stem == "annotation" or stem == "highlights" or stem == "highlight" then
        return true
    end
    if stem:find("annotations", 1, true) or stem:find("annotation", 1, true)
            or stem:find("highlights", 1, true) or stem:find("clippings", 1, true) then
        return true
    end
    return false
end

--- True when the file name has a book format extension (case-insensitive).
-- `foo.fb2.zip` counts; a bare `.zip` does not.
-- `opts.plain` also accepts TXT, HTML, Markdown and JSON, except exported notes.
function Core.isBookName(name, opts)
    if type(name) ~= "string" then return false end
    local _, base = Core.splitPath(name)
    local l = base:lower()
    if l:match("%.fb2%.zip$") then return true end
    local ext = Core.extension(l)
    if Core.NON_BOOK_EXTENSIONS[ext] then return false end
    if Core.PLAIN_EXTENSIONS[ext] then
        if not (opts and opts.plain == true) then return false end
        return not Core.isExportedNote(name)
    end
    return Core.BOOK_EXTENSIONS[ext] == true
end

--- Build an `is_book(path)` predicate: a book format AND openable by KOReader.
-- @tparam[opt] function has_provider `function(path) -> bool`
-- @tparam[opt] table opts `{ plain = true }` to include TXT, HTML, Markdown and JSON
function Core.makeIsBook(has_provider, opts)
    return function(path)
        if not Core.isBookName(path, opts) then return false end
        if has_provider then
            local ok, res = pcall(has_provider, path)
            return ok and res and true or false
        end
        return true
    end
end

--- Folder names the library does not walk, unless the user replaces the list.
-- Hidden dot-folders are already left out unless "Include hidden folders" is on.
-- `.sdr` sidecar directories are always skipped, on top of this list.
function Core.defaultSkipDirs()
    return {
        "koreader", "node_modules", ".git", ".svn", ".hg",
        "build", "dist", "target", "venv", ".venv", "__pycache__",
        "system", "android",
        "highlights", "annotations", "clippings", "clipboard",
        ".cache", "__macosx", ".gradle", ".idea", ".vscode",
        "coverage", ".tox", "site-packages", "lost+found",
        ".active-content-data",
    }
end

-- Kept for callers that still read the old name. The scan uses defaultSkipDirs.
Core.SKIP_DIR_NAMES = { koreader = true }

--- Folder names from a comma-separated settings string. Empty parts are dropped.
-- An empty string means "use the defaults" (the caller stores nil).
function Core.parseSkipFolders(text)
    local list = {}
    if type(text) ~= "string" then return list end
    for part in text:gmatch("[^,]+") do
        part = trim(part)
        if part ~= "" and part ~= "." and part ~= ".." and not part:find("/", 1, true) then
            list[#list + 1] = part
        end
    end
    return list
end

function Core.skipFolderText(list)
    if type(list) ~= "table" then return "" end
    return table.concat(list, ", ")
end

function Core.skipDirSet(names)
    local set = {}
    for _, n in ipairs(names or Core.defaultSkipDirs()) do
        if type(n) == "string" and n ~= "" then set[n:lower()] = true end
    end
    return set
end

--- True for sidecar dirs and for names on the skip list (case-insensitive).
function Core.isSkippedDirName(name, set)
    if type(name) ~= "string" or name == "" then return false end
    if name:lower():match("%.sdr$") then return true end
    set = set or Core.skipDirSet()
    return set[name:lower()] == true
end

----------------------------------------------------------------------------
-- Scanning
----------------------------------------------------------------------------

--- Walk `root` and collect book files.
-- @tparam string root folder to scan
-- @tparam table fs `{ dir = function(path) -> iterator over names,
--   attributes = function(path) -> { mode=, size=, modification= } | nil }`
--   (shape-compatible with LuaFileSystem). `symlinkattributes`, when present,
--   is used to notice a symlink without following it.
-- @tparam function is_book `function(path) -> bool`
-- @tparam[opt] table opts `{ max_depth = 10, show_hidden = false, limit = 20000,
--   skip_dirs = { "/abs/path", ... }, skip_dir_names = { "node_modules", ... } }`.
--   Hidden dot-folders are skipped unless `show_hidden`. Names in
--   `skip_dir_names` (default: KOReader, dev and system folders) and every
--   `*.sdr` directory are never walked, and neither is a path in `skip_dirs`.
--   The same file reached twice (symlink, `/mnt/us` and `/mnt/base-us`, or a
--   path that differs only by case on those volumes) is one record.
-- @treturn table list of book records
-- @treturn bool true when the scan stopped early because of `limit`
function Core.scan(root, fs, is_book, opts)
    opts = opts or {}
    local max_depth = opts.max_depth or 10
    local limit = opts.limit or 20000
    local show_hidden = opts.show_hidden
    root = root:gsub("/+$", "")
    local skip = {}
    for _, d in ipairs(opts.skip_dirs or {}) do
        if type(d) == "string" and d ~= "" then
            skip[Core.canonicalPath(d)] = true
        end
    end
    local skip_names = Core.skipDirSet(opts.skip_dir_names)
    local books = {}
    local truncated = false
    local seen_dir = {}

    local function link_info(path, attr)
        local symlink = attr and (attr.symlink == true or attr.mode == "link")
        local target = attr and type(attr.target) == "string" and attr.target or nil
        if fs.symlinkattributes then
            local ok, s = pcall(fs.symlinkattributes, path)
            if ok and type(s) == "table" then
                if s.mode == "link" then symlink = true end
                if type(s.target) == "string" and s.target ~= "" then target = s.target end
            end
        end
        return symlink, target
    end

    local function mark_dir(path, attr)
        local keys = { Core.fileKey(path) }
        if attr and attr.dev ~= nil and attr.ino ~= nil then
            keys[#keys + 1] = "i:" .. tostring(attr.dev) .. ":" .. tostring(attr.ino)
        end
        for _, k in ipairs(keys) do
            if seen_dir[k] then return true end
        end
        for _, k in ipairs(keys) do seen_dir[k] = true end
        return false
    end

    local function walk(dir, depth)
        if truncated then return end
        local dir_attr = fs.attributes(dir)
        if dir ~= root and mark_dir(dir, dir_attr) then return end
        if dir == root then mark_dir(dir, dir_attr) end
        local ok, iter, state, init = pcall(fs.dir, dir)
        if not ok or not iter then return end
        local names = {}
        for name in iter, state, init do
            if name ~= "." and name ~= ".." then
                table.insert(names, name)
            end
        end
        table.sort(names)
        for _, name in ipairs(names) do
            if truncated then return end
            local hidden = name:sub(1, 1) == "."
            local path = dir .. "/" .. name
            if Core.isSkippedDirName(name, skip_names) or skip[Core.canonicalPath(path)] then
                -- named skips and absolute skips, including when hidden folders are shown
            elseif show_hidden or not hidden then
                local attr = fs.attributes(path)
                if attr then
                    local followed = attr
                    if attr.mode == "link" and type(attr.target) == "string" and attr.target ~= "" then
                        -- attributes() normally follows links; a fake may report the link itself
                        local ok_t, target_attr = pcall(fs.attributes, attr.target)
                        if ok_t and type(target_attr) == "table" and target_attr.mode ~= "link" then
                            followed = target_attr
                        end
                    end
                    local mode = followed and followed.mode or attr.mode
                    if mode == "directory" then
                        if depth < max_depth then walk(path, depth + 1) end
                    elseif mode == "file" and is_book(path) then
                        if #books >= limit then
                            truncated = true
                            return
                        end
                        local symlink, target = link_info(path, attr)
                        table.insert(books, {
                            path = path,
                            name = name,
                            dir = dir,
                            folder = Core.relativeDir(root, dir),
                            ext = Core.extension(name),
                            size = (followed and followed.size) or attr.size or 0,
                            modification = (followed and followed.modification) or attr.modification or 0,
                            dev = (followed and followed.dev) or attr.dev,
                            ino = (followed and followed.ino) or attr.ino,
                            target = target,
                            symlink = symlink or nil,
                        })
                    end
                end
            end
        end
    end

    walk(root, 0)
    return Core.collapseSameFile(books), truncated
end

----------------------------------------------------------------------------
-- One file, one book (symlinks, mount aliases, case, trailing slashes)
----------------------------------------------------------------------------

-- Volumes that are case-insensitive. Two paths that differ only by case
-- under these prefixes are the same file (Kindle FAT, Kobo, PocketBook).
local CASE_INSENSITIVE_ROOTS = { "/mnt/us", "/mnt/onboard", "/mnt/ext1" }

--- Collapse slashes, `.` and `..`, and a trailing slash. `/mnt/base-us` is
-- the same volume as `/mnt/us` on a Kindle.
function Core.canonicalPath(path)
    if type(path) ~= "string" or path == "" then return "" end
    path = path:gsub("\\", "/"):gsub("/+", "/")
    local abs = path:sub(1, 1) == "/"
    local parts = {}
    for part in path:gmatch("[^/]+") do
        if part == ".." then
            if #parts > 0 and parts[#parts] ~= ".." then
                table.remove(parts)
            elseif not abs then
                parts[#parts + 1] = ".."
            end
        elseif part ~= "." then
            parts[#parts + 1] = part
        end
    end
    local out = (abs and "/" or "") .. table.concat(parts, "/")
    if out == "" then out = abs and "/" or "." end
    if out == "/mnt/base-us" then return "/mnt/us" end
    if out:sub(1, 13) == "/mnt/base-us/" then return "/mnt/us" .. out:sub(13) end
    return out
end

local function underPrefix(path, prefix)
    return path == prefix or path:sub(1, #prefix + 1) == prefix .. "/"
end

--- Identity of a path: canonical form, lower-cased on case-insensitive volumes.
function Core.fileKey(path)
    local p = Core.canonicalPath(path)
    for _, pre in ipairs(CASE_INSENSITIVE_ROOTS) do
        if underPrefix(p, pre) then return p:lower() end
    end
    return p
end

--- Paths that name the same Kindle file. The scanned path is first.
function Core.pathAliases(path)
    local out, seen = {}, {}
    local function add(p)
        if type(p) ~= "string" or p == "" or seen[p] then return end
        seen[p] = true
        out[#out + 1] = p
    end
    add(path)
    local c = Core.canonicalPath(path)
    add(c)
    if underPrefix(c, "/mnt/us") then
        add("/mnt/base-us" .. c:sub(8)) -- "/mnt/us" is 7 characters; sub(8) keeps the slash
    end
    return out
end

--- Prefer the path KOReader should open: not a symlink, and `/mnt/us`
-- rather than `/mnt/base-us`.
function Core.pathBeats(a, b)
    local as = a and a.symlink and true or false
    local bs = b and b.symlink and true or false
    if as ~= bs then return not as end
    local function rank(p)
        p = p or ""
        if underPrefix(p, "/mnt/us") then return 0 end
        if p == "/mnt/base-us" or p:sub(1, 13) == "/mnt/base-us/" then return 1 end
        return 2
    end
    local ar, br = rank(a and a.path), rank(b and b.path)
    if ar ~= br then return ar < br end
    return (a and a.path or "") < (b and b.path or "")
end

--- Collapse records that are the same file. The kept record's `alt_paths`
-- lists the other paths. Order of first occurrence is kept.
function Core.collapseSameFile(books)
    if type(books) ~= "table" then return {} end
    local parent = {}
    for i = 1, #books do parent[i] = i end
    local function find(i)
        local p = i
        while parent[p] ~= p do p = parent[p] end
        local x = i
        while parent[x] ~= p do
            local n = parent[x]
            parent[x] = p
            x = n
        end
        return p
    end
    local function unite(a, b)
        a, b = find(a), find(b)
        if a ~= b then parent[b] = a end
    end
    local by_key, by_ino = {}, {}
    for i, b in ipairs(books) do
        local k = Core.fileKey(b.path)
        if by_key[k] then unite(i, by_key[k]) else by_key[k] = i end
        if type(b.target) == "string" and b.target ~= "" then
            local tk = Core.fileKey(b.target)
            if by_key[tk] then unite(i, by_key[tk]) else by_key[tk] = i end
        end
        if b.dev ~= nil and b.ino ~= nil then
            local ik = tostring(b.dev) .. ":" .. tostring(b.ino)
            if by_ino[ik] then unite(i, by_ino[ik]) else by_ino[ik] = i end
        end
    end
    local groups, order = {}, {}
    for i = 1, #books do
        local r = find(i)
        if not groups[r] then
            groups[r] = {}
            order[#order + 1] = r
        end
        groups[r][#groups[r] + 1] = books[i]
    end
    local out = {}
    for _, r in ipairs(order) do
        local g = groups[r]
        local primary = g[1]
        for j = 2, #g do
            if Core.pathBeats(g[j], primary) then primary = g[j] end
        end
        local alts, seen = {}, {}
        local function add_alt(p)
            if type(p) == "string" and p ~= "" and p ~= primary.path and not seen[p] then
                seen[p] = true
                alts[#alts + 1] = p
            end
        end
        for _, b in ipairs(g) do
            add_alt(b.path)
            if type(b.alt_paths) == "table" then
                for _, p in ipairs(b.alt_paths) do add_alt(p) end
            end
        end
        primary.alt_paths = #alts > 0 and alts or nil
        out[#out + 1] = primary
    end
    return out
end

--- The path to open. A reading sidecar or history entry stored under another
-- alias of this file (`open_path`) wins, so KOReader finds the saved page.
function Core.openPath(book)
    if type(book) ~= "table" then return nil end
    if type(book.open_path) == "string" and book.open_path ~= "" then return book.open_path end
    return book.path
end

----------------------------------------------------------------------------
-- Copies of one book (several formats or folders)
----------------------------------------------------------------------------

-- Lower rank is preferred when nothing else distinguishes two copies.
Core.FORMAT_RANK = {
    epub = 1, azw3 = 2, azw = 3, mobi = 4, prc = 4, kfx = 5, pdf = 6,
    fb2 = 7, djvu = 8, djv = 8, docx = 9, rtf = 10, odt = 10, chm = 11,
    cbz = 20, cbr = 21, cb7 = 22, xps = 23,
}

local FORMAT_WORDS = {
    pdf = true, epub = true, mobi = true, azw = true, azw3 = true, kfx = true,
    fb2 = true, djvu = true, docx = true, rtf = true, chm = true,
    cbz = true, cbr = true, cb7 = true,
}

--- Title or author text for grouping: lower case, accents folded, punctuation
-- and underscores turned into spaces, and a trailing format word dropped
-- ("Title (pdf)" matches "Title").
function Core.identityText(s)
    if type(s) ~= "string" then return "" end
    local n = Core.normalizeText(s)
    if n:find("_", 1, true) then n = n:gsub("_", " ") end
    n = trim((n:gsub("%s+", " ")))
    local word = n:match("%s(%S+)$")
    if word and FORMAT_WORDS[word] then n = trim(n:sub(1, -(#word + 2))) end
    return n
end

function Core.authorKey(book)
    local names = Core.authorNames(book)
    local parts = {}
    for _, n in ipairs(names) do
        local id = Core.identityText(n)
        if id ~= "" then parts[#parts + 1] = id end
    end
    table.sort(parts)
    return table.concat(parts, "|")
end

--- "title\\0authors", or nil when there is no title. Authors may be empty
-- (two files with the same title and no author still match).
function Core.titleAuthorKey(book)
    if type(book) ~= "table" then return nil end
    local title = Core.identityText(book.title or book.name)
    if title == "" then return nil end
    return title .. "\0" .. Core.authorKey(book)
end

function Core.normalizeIsbn(s)
    if type(s) ~= "string" then return nil end
    local n = s:upper():gsub("[%s%-]", "")
    if not n:match("^[%dX]+$") or #n < 10 then return nil end
    return n
end

--- Started, finished, or on hold, or a percent past the cover.
function Core.hasReadingProgress(book)
    if type(book) ~= "table" then return false end
    local s = book.status
    if s == "complete" or s == "reading" or s == "abandoned" then return true end
    local p = tonumber(book.percent)
    return p ~= nil and p > 0
end

--- True when `a` should be the tile instead of `b`: reading progress, then
-- most recently read, then EPUB, AZW3, MOBI, PDF.
function Core.copyBeats(a, b)
    if type(a) ~= "table" then return false end
    if type(b) ~= "table" then return true end
    local ap, bp = Core.hasReadingProgress(a), Core.hasReadingProgress(b)
    if ap ~= bp then return ap end
    local at, bt = tonumber(a.last_opened) or 0, tonumber(b.last_opened) or 0
    if at ~= bt then return at > bt end
    local ar = Core.FORMAT_RANK[a.ext] or 100
    local br = Core.FORMAT_RANK[b.ext] or 100
    if ar ~= br then return ar < br end
    return (a.path or "") < (b.path or "")
end

function Core.preferCopy(list)
    local best = list and list[1] or nil
    if not best then return nil end
    for i = 2, #list do
        if Core.copyBeats(list[i], best) then best = list[i] end
    end
    return best
end

local function isbnFromEntry(e)
    local id = e.identifiers or e.isbn
    if type(id) == "string" then return Core.normalizeIsbn(id:match("^[Ii][Ss][Bb][Nn]:(.+)$") or id) end
    if type(id) ~= "table" then return nil end
    if type(id.isbn) == "string" then return Core.normalizeIsbn(id.isbn) end
    if type(id.ISBN) == "string" then return Core.normalizeIsbn(id.ISBN) end
    for k, v in pairs(id) do
        if type(k) == "string" and k:lower() == "isbn" and type(v) == "string" then
            return Core.normalizeIsbn(v)
        end
        if type(v) == "string" then
            local n = v:match("^[Ii][Ss][Bb][Nn]:(.+)$")
            if n then return Core.normalizeIsbn(n) end
        elseif type(v) == "table" then
            local kind = type(v.type) == "string" and v.type or v[1]
            local val = type(v.value) == "string" and v.value or v[2]
            if type(kind) == "string" and kind:lower() == "isbn" then
                return Core.normalizeIsbn(val)
            end
        end
    end
    return nil
end

--- One tile per work. Same Calibre UUID, same ISBN, or the same normalized
-- title and authors. The preferred copy stays the record; `copies` lists the
-- others, in the same preference order. The input list is not required to
-- stay unchanged (records are reused, not copied).
function Core.mergeCopies(books)
    if type(books) ~= "table" then return {} end
    local parent = {}
    for i = 1, #books do parent[i] = i end
    local function find(i)
        local p = i
        while parent[p] ~= p do p = parent[p] end
        local x = i
        while parent[x] ~= p do
            local n = parent[x]
            parent[x] = p
            x = n
        end
        return p
    end
    local function unite(a, b)
        a, b = find(a), find(b)
        if a ~= b then parent[b] = a end
    end
    local by_uuid, by_isbn, by_title = {}, {}, {}
    for i, b in ipairs(books) do
        b.copies = nil
        b.merged_into = nil
        if type(b.uuid) == "string" and b.uuid ~= "" then
            local k = "u:" .. b.uuid:lower()
            if by_uuid[k] then unite(i, by_uuid[k]) else by_uuid[k] = i end
        end
        if type(b.isbn) == "string" and b.isbn ~= "" then
            local k = "i:" .. b.isbn
            if by_isbn[k] then unite(i, by_isbn[k]) else by_isbn[k] = i end
        end
        local tk = Core.titleAuthorKey(b)
        if tk then
            if by_title[tk] then unite(i, by_title[tk]) else by_title[tk] = i end
        end
    end
    local groups, order = {}, {}
    for i = 1, #books do
        local r = find(i)
        if not groups[r] then
            groups[r] = {}
            order[#order + 1] = r
        end
        groups[r][#groups[r] + 1] = books[i]
    end
    local out = {}
    for _, r in ipairs(order) do
        local g = groups[r]
        local best = Core.preferCopy(g)
        local rest = {}
        for _, b in ipairs(g) do
            if b ~= best then rest[#rest + 1] = b end
        end
        table.sort(rest, function(a, b) return Core.copyBeats(a, b) end)
        for _, b in ipairs(rest) do b.merged_into = best end
        best.copies = #rest > 0 and rest or nil
        best.merged_into = nil
        out[#out + 1] = best
    end
    return out
end

--- "EPUB · 42% · Classics" for a row on the details card.
function Core.copyLabel(book)
    if type(book) ~= "table" then return "" end
    local ext = (book.ext or ""):upper()
    if ext == "" then ext = "FILE" end
    local bits = { ext }
    if Core.hasReadingProgress(book) then
        bits[#bits + 1] = tostring(Core.progressPercent(book)) .. "%"
    end
    local folder = book.folder
    if type(folder) ~= "string" or folder == "" then
        folder = select(1, Core.splitPath(book.path or ""))
    end
    if type(folder) == "string" and folder ~= "" then bits[#bits + 1] = folder end
    return table.concat(bits, " \u{00B7} ")
end

--- Other copies to show on the details card (not the copy the tile opens).
function Core.copyChoices(book)
    local list = {}
    if type(book) ~= "table" or type(book.copies) ~= "table" then return list end
    for _, c in ipairs(book.copies) do
        if type(c) == "table" and type(c.path) == "string" and c.path ~= "" then
            list[#list + 1] = { path = c.path, label = Core.copyLabel(c) }
        end
    end
    return list
end

--- KOReader's summary.status, with a few spellings that mean the same thing.
-- "complete" (and "finished" / "read") is a finished book.
function Core.normalizeDocStatus(status)
    if type(status) ~= "string" then return nil end
    status = trim(status):lower()
    if status == "complete" or status == "finished" or status == "read" then return "complete" end
    if status == "abandoned" or status == "onhold" or status == "on-hold" or status == "on_hold" then
        return "abandoned"
    end
    if status == "reading" or status == "new" then return status end
    return nil
end

----------------------------------------------------------------------------
-- Metadata
----------------------------------------------------------------------------

--- Fill in display fields from a metadata table (KOReader doc_props shape).
function Core.applyProps(book, props)
    props = props or {}
    local title = props.display_title or props.title
    if type(title) ~= "string" or trim(title) == "" then
        title = Core.stem(book.name)
    end
    book.title = trim(title)
    book.authors = Core.splitAuthors(props.authors)
    local series = props.series
    if type(series) == "string" and trim(series) ~= "" then
        book.series = trim(series)
        book.series_index = tonumber(props.series_index)
    else
        book.series = nil
        book.series_index = nil
    end
    book.keywords = type(props.keywords) == "string" and props.keywords or nil
    book.language = type(props.language) == "string" and props.language or nil
    if type(props.uuid) == "string" and trim(props.uuid) ~= "" then
        book.uuid = trim(props.uuid)
    else
        book.uuid = nil
    end
    book.isbn = Core.normalizeIsbn(props.isbn)
    book.year = Core.yearFromProps(props)
    return book
end

--- Enrich every book with metadata and status.
-- @tparam function get_props `function(path) -> props table | nil`
-- @tparam function get_status `function(path) -> "new"|"reading"|"abandoned"|"complete"`
function Core.enrich(books, get_props, get_status)
    for _, book in ipairs(books) do
        Core.applyProps(book, get_props and get_props(book.path))
        local status = get_status and get_status(book.path) or "new"
        book.status = Core.isKnownStatus(status) and status or "reading"
    end
    return books
end

function Core.isKnownStatus(status)
    for _, s in ipairs(Core.STATUSES) do
        if s == status then return true end
    end
    return false
end

----------------------------------------------------------------------------
-- Sorting
----------------------------------------------------------------------------

local function cmpText(a, b, collate)
    if collate then return collate(a, b) end
    return lower(a) < lower(b)
end

local function firstAuthor(book)
    return book.authors and book.authors[1] or Core.UNKNOWN
end

-- The ☰ menu's sort order: Author, Author then year, Title, Date added,
-- Last read, then Series.
Core.SORT_MENU = { "author", "author_year", "title", "added", "recent", "series" }
Core.SORTS = { "author", "author_year", "title", "added", "recent", "series", "size" }

--- Return a comparator for `mode`.
-- @tparam[opt] function collate locale-aware `a < b` for strings
function Core.comparator(mode, collate)
    local function byTitle(a, b)
        if a.title ~= b.title then return cmpText(a.title, b.title, collate) end
        return a.path < b.path
    end
    -- Author (unknown last), then title within an author.
    local function byAuthor(a, b)
        local aa, ba = firstAuthor(a), firstAuthor(b)
        if aa ~= ba then
            if aa == Core.UNKNOWN then return false end
            if ba == Core.UNKNOWN then return true end
            return cmpText(aa, ba, collate)
        end
        return byTitle(a, b)
    end
    -- Same author order as byAuthor, then publication year (oldest first).
    -- No year sorts after that author's dated books. Ties use the title, then the path.
    local function byAuthorYear(a, b)
        local aa, ba = firstAuthor(a), firstAuthor(b)
        if aa ~= ba then
            if aa == Core.UNKNOWN then return false end
            if ba == Core.UNKNOWN then return true end
            return cmpText(aa, ba, collate)
        end
        local ay = Core.publicationYear(a and a.year)
        local by = Core.publicationYear(b and b.year)
        if ay ~= by then
            if not ay then return false end
            if not by then return true end
            return ay < by
        end
        return byTitle(a, b)
    end
    if mode == "author" then
        return byAuthor
    elseif mode == "author_year" then
        return byAuthorYear
    elseif mode == "series" then
        return function(a, b)
            local as, bs = a.series or Core.UNKNOWN, b.series or Core.UNKNOWN
            if as ~= bs then
                if as == Core.UNKNOWN then return false end
                if bs == Core.UNKNOWN then return true end
                return cmpText(as, bs, collate)
            end
            local ai, bi = a.series_index, b.series_index
            if ai and bi and ai ~= bi then return ai < bi end
            if ai and not bi then return true end
            if bi and not ai then return false end
            return byTitle(a, b)
        end
    elseif mode == "recent" then
        -- Last opened first; never-opened books (and equal times) by author.
        return function(a, b)
            local ao, bo = a.last_opened or 0, b.last_opened or 0
            if ao ~= bo then return ao > bo end
            return byAuthor(a, b)
        end
    elseif mode == "added" then
        -- Newest first.
        return function(a, b)
            local am, bm = a.modification or 0, b.modification or 0
            if am ~= bm then return am > bm end
            return byTitle(a, b)
        end
    elseif mode == "size" then
        return function(a, b)
            if a.size ~= b.size then return a.size > b.size end
            return byTitle(a, b)
        end
    end
    return byTitle
end

--- Sort a copy of `books`.
function Core.sortBooks(books, mode, collate)
    local copy = {}
    for i, b in ipairs(books) do copy[i] = b end
    table.sort(copy, Core.comparator(mode, collate))
    return copy
end

----------------------------------------------------------------------------
-- Grouping
----------------------------------------------------------------------------

local function keysFor(book, grouping)
    if grouping == "author" then
        if book.authors and #book.authors > 0 then return book.authors end
        return { Core.UNKNOWN }
    elseif grouping == "series" then
        return { book.series or Core.UNKNOWN }
    elseif grouping == "status" then
        return { book.status or "new" }
    elseif grouping == "format" then
        return { book.ext ~= "" and book.ext or Core.UNKNOWN }
    elseif grouping == "folder" then
        return { book.folder or "" }
    end
    error("unknown grouping: " .. tostring(grouping))
end

--- Group books. A book with several authors appears under each of them.
-- @treturn table sorted list of `{ key = string, books = { ... } }`;
--   the unknown bucket (key == Core.UNKNOWN) always comes last.
function Core.group(books, grouping, collate)
    local buckets, order = {}, {}
    for _, book in ipairs(books) do
        for _, key in ipairs(keysFor(book, grouping)) do
            if not buckets[key] then
                buckets[key] = { key = key, books = {} }
                table.insert(order, buckets[key])
            end
            table.insert(buckets[key].books, book)
        end
    end
    local status_rank = {}
    for i, s in ipairs(Core.STATUSES) do status_rank[s] = i end
    table.sort(order, function(a, b)
        if a.key == Core.UNKNOWN then return false end
        if b.key == Core.UNKNOWN then return true end
        if grouping == "status" then
            return (status_rank[a.key] or 99) < (status_rank[b.key] or 99)
        end
        return cmpText(a.key, b.key, collate)
    end)
    return order
end

----------------------------------------------------------------------------
-- Genres (from the keywords / Calibre tags already in the index)
----------------------------------------------------------------------------

--- Split a keywords string into genre names: on new lines, commas and
-- semicolons (never on "&": "Mystery & Thriller" is one genre), trimmed.
function Core.splitKeywords(s)
    local out = {}
    if type(s) ~= "string" then return out end
    for part in s:gmatch("[^\n\r,;]+") do
        part = trim(part):gsub("%s+", " ")
        if part ~= "" then out[#out + 1] = part end
    end
    return out
end

--- Union of two keywords strings (e.g. Calibre tags and the book's own
-- subjects), split as above, without repeats (case-insensitive), joined by
-- new lines. Nil when both are empty.
function Core.mergeKeywords(a, b)
    local out, seen = {}, {}
    for i = 1, 2 do
        for _, k in ipairs(Core.splitKeywords(i == 1 and a or b)) do
            local key = k:lower()
            if not seen[key] then seen[key] = true; out[#out + 1] = k end
        end
    end
    return #out > 0 and table.concat(out, "\n") or nil
end

--- Group books by genre. Names are merged case-insensitively (`lower`, a
-- UTF-8 aware lower-caser, defaults to string.lower) and shown in their most
-- common spelling. A book with several genres is in each; books with none
-- are in one group (`unsorted = true`, named `unsorted_name`) at the end.
-- @treturn table list of `{ kind = "genres", name =, books = }`, by name
function Core.genreGroups(books, collate, lower, unsorted_name)
    lower = lower or string.lower
    local buckets, order, none = {}, {}, {}
    for _, book in ipairs(books) do
        local seen = {}
        for _, name in ipairs(Core.splitKeywords(book.keywords)) do
            local key = lower(name)
            if not seen[key] then
                seen[key] = true
                local g = buckets[key]
                if not g then
                    g = { kind = "genres", books = {}, spellings = {}, first = {} }
                    buckets[key] = g
                    order[#order + 1] = g
                end
                g.spellings[name] = (g.spellings[name] or 0) + 1
                if not g.first[name] then g.first[name] = #g.books + 1 end
                g.books[#g.books + 1] = book
            end
        end
        if not next(seen) then none[#none + 1] = book end
    end
    for _, g in ipairs(order) do
        local best
        for name, n in pairs(g.spellings) do
            local bn = best and g.spellings[best]
            if not best or n > bn or (n == bn and g.first[name] < g.first[best]) then best = name end
        end
        g.name = best
        g.spellings, g.first = nil, nil
    end
    table.sort(order, function(a, b)
        if a.name ~= b.name then return cmpText(a.name, b.name, collate) end
        return false
    end)
    if #none > 0 then
        order[#order + 1] = { kind = "genres", name = unsorted_name or "Unsorted", books = none, unsorted = true }
    end
    return order
end

--- Group books by their folder relative to the library root (`book.folder`).
-- Subfolders are sorted alphabetically; books sitting directly in the root
-- folder are collected into one group (`root = true`, named `root_name`) at
-- the end.
-- @treturn table list of `{ kind = "folders", name =, books = }`, by name
function Core.folderGroups(books, collate, root_name)
    local buckets, order, root_books = {}, {}, {}
    for _, book in ipairs(books or {}) do
        local folder = type(book.folder) == "string" and book.folder or ""
        folder = folder:gsub("\\", "/"):gsub("^/+", ""):gsub("/+$", "")
        if folder == "" then
            root_books[#root_books + 1] = book
        else
            local g = buckets[folder]
            if not g then
                g = { kind = "folders", name = folder, books = {} }
                buckets[folder] = g
                order[#order + 1] = g
            end
            g.books[#g.books + 1] = book
        end
    end
    if #order >= 2 then
        while true do
            local head = order[1].name:match("^([^/]+)/")
            if not head then break end
            local prefix = head .. "/"
            local shared = true
            for i = 2, #order do
                if order[i].name:sub(1, #prefix) ~= prefix then
                    shared = false
                    break
                end
            end
            if not shared then break end
            for _, g in ipairs(order) do
                g.name = g.name:sub(#prefix + 1)
            end
        end
    end
    table.sort(order, function(a, b)
        if a.name ~= b.name then return cmpText(a.name, b.name, collate) end
        return false
    end)
    if #root_books > 0 then
        order[#order + 1] = { kind = "folders", name = root_name or "Root", books = root_books, root = true }
    end
    return order
end

----------------------------------------------------------------------------
-- Search
----------------------------------------------------------------------------

--- True when `book` matches every whitespace-separated word of `query`
-- in its file name, title, authors, series or keywords.
function Core.matches(book, query, case_sensitive)
    if not query or trim(query) == "" then return true end
    local haystack = table.concat({
        book.name or "",
        book.title or "",
        table.concat(book.authors or {}, " "),
        book.series or "",
        book.keywords or "",
    }, "\n")
    if not case_sensitive then
        haystack = haystack:lower()
        query = query:lower()
    end
    for word in query:gmatch("%S+") do
        if not haystack:find(word, 1, true) then
            return false
        end
    end
    return true
end

function Core.search(books, query, case_sensitive)
    local results = {}
    for _, book in ipairs(books) do
        if Core.matches(book, query, case_sensitive) then
            table.insert(results, book)
        end
    end
    return results
end

----------------------------------------------------------------------------
-- Summaries
----------------------------------------------------------------------------

--- Most recently modified books first.
function Core.recent(books, n)
    local sorted = Core.sortBooks(books, "added")
    local out = {}
    for i = 1, math.min(n or 20, #sorted) do out[i] = sorted[i] end
    return out
end

--- Counts per status plus `all`.
function Core.countByStatus(books)
    local counts = { all = #books }
    for _, s in ipairs(Core.STATUSES) do counts[s] = 0 end
    for _, book in ipairs(books) do
        counts[book.status] = (counts[book.status] or 0) + 1
    end
    return counts
end

--- Human-readable byte size.
function Core.formatSize(bytes)
    bytes = bytes or 0
    if bytes < 1024 then return string.format("%d B", bytes) end
    local units = { "KB", "MB", "GB" }
    local value = bytes
    for _, unit in ipairs(units) do
        value = value / 1024
        if value < 1024 or unit == "GB" then
            return string.format("%.1f %s", value, unit)
        end
    end
end

--- Short label for a book in a list: "Title — Author".
function Core.label(book, show_series_index)
    local text = book.title or book.name
    if show_series_index and book.series_index then
        text = string.format("%s. %s", tostring(book.series_index):gsub("%.0$", ""), text)
    end
    if book.authors and book.authors[1] then
        text = text .. " — " .. table.concat(book.authors, ", ")
    end
    return text
end

----------------------------------------------------------------------------
-- Status filters (the chips under the search bar)
----------------------------------------------------------------------------

Core.FILTERS = { "all", "unread", "reading", "barely", "finished" }

--- Thresholds offered for "Barely started" (fractions of the book).
Core.BARELY_THRESHOLDS = { 0.05, 0.10, 0.20, 0.25 }
Core.BARELY_DEFAULT = 0.10

--- A saved threshold, or the default when it is not one of the offered values.
function Core.barelyThreshold(v)
    v = tonumber(v)
    for _, t in ipairs(Core.BARELY_THRESHOLDS) do
        if v and math.abs(v - t) < 1e-9 then return t end
    end
    return Core.BARELY_DEFAULT
end

----------------------------------------------------------------------------
-- Reading stage: Unread / Barely started / Reading
----------------------------------------------------------------------------
--
-- KOReader marks a book "reading" as soon as it is opened, so its status
-- alone cannot tell a book you only looked at from one you are reading.
-- The stage also looks at how far in you are:
--
--   unread   still at or before where the text starts (cover, title page,
--            table of contents): you opened it but did not start it
--   barely   past the start of the text, but not through the first chapter
--   reading  at least one chapter in
--
-- Where the text starts and where the first chapter ends come from the
-- book's table of contents. KOReader does not keep that in the sidecar, so
-- the reader part of this plugin saves two page numbers there
-- (`library_marks`, see Core.tocMarks) while the book is open. Books opened
-- before that, or without a usable table of contents, use percentages:
-- unread up to UNREAD_PERCENT or UNREAD_PAGES, barely started below the
-- "Barely started" threshold (5 / 10 / 20 / 25 %, default 10 %).

Core.UNREAD_PERCENT = 0.02  -- no table of contents: unread up to 2 % ...
Core.UNREAD_PAGES = 3       -- ... or up to page 3
Core.CHAPTER_CAP = 0.25     -- a first chapter longer than this counts as read at 25 % past its start

-- Table of contents entries that are front matter, not the text.
-- Whole titles (lower-cased, trimmed) ...
local FRONT_EXACT = {}
for _, t in ipairs({
    "cover", "front cover", "title", "title page", "half title", "half-title", "halftitle",
    "copyright", "copyright page", "contents", "table of contents", "toc", "dedication",
    "epigraph", "frontispiece", "map", "maps", "imprint", "colophon", "front matter",
    "frontmatter", "also by", "praise", "start", "series page",
    -- es / fr / de / it / pt
    "cubierta", "portada", "portadilla", "créditos", "creditos", "índice", "indice",
    "contenido", "contenidos", "sumario", "dedicatoria", "epígrafe", "epigrafe", "sinopsis",
    "couverture", "titre", "page de titre", "table des matières", "table des matieres",
    "sommaire", "dédicace", "dedicace", "titelseite", "titel", "inhalt",
    "inhaltsverzeichnis", "impressum", "widmung", "copertina", "frontespizio", "indice",
    "capa", "sumário", "folha de rosto",
}) do FRONT_EXACT[t] = true end
-- ... and title beginnings.
local FRONT_PREFIX = { "also by ", "praise for ", "books by ", "other books by ", "copyright ",
    "table of contents", "otros títulos", "otros libros", "del mismo autor", "du même auteur" }
-- A part heading whose chapters follow it in the table of contents.
local PART_PREFIX = { "part ", "book ", "volume ", "parte ", "libro ", "partie ", "livre ", "teil ", "buch " }

local function startsWithAny(s, list)
    for _, p in ipairs(list) do
        if s:sub(1, #p) == p then return true end
    end
    return false
end

local function tocTitle(entry)
    local t = type(entry.title) == "string" and entry.title or ""
    -- Upper-case accented letters that matter for the Spanish titles.
    t = lower(trim(t)):gsub("Í", "í"):gsub("É", "é"):gsub("À", "à"):gsub("Ú", "ú")
    return (t:gsub("[%s%.:]+$", ""))
end

function Core.isFrontMatter(title)
    local t = tocTitle({ title = title })
    if t == "" then return true end
    return FRONT_EXACT[t] == true or startsWithAny(t, FRONT_PREFIX)
end

--- Where the text starts and where its first chapter ends, from a table of
-- contents (KOReader's: a list of { title, page, depth } in page order).
-- Leading front matter entries (Cover, Title Page, Contents...) are skipped;
-- a part heading ("Part One") steps down to its first chapter.
-- @treturn table|nil { start = page, chapter = page or nil, pages = n }
--   `chapter` is the page the next chapter starts on (nil: no next chapter).
function Core.tocMarks(toc, pages)
    pages = tonumber(pages)
    if type(toc) ~= "table" or not pages or pages < 2 then return nil end
    local list = {}
    for _, e in ipairs(toc) do
        if type(e) == "table" and tonumber(e.page) then
            list[#list + 1] = { title = e.title, page = tonumber(e.page), depth = tonumber(e.depth) or 1 }
        end
    end
    local i = 1
    while list[i] and Core.isFrontMatter(list[i].title) do i = i + 1 end
    if not list[i] then return nil end
    while list[i + 1] and list[i + 1].depth > list[i].depth
            and startsWithAny(tocTitle(list[i]), PART_PREFIX) do
        i = i + 1
    end
    local first = list[i]
    if first.page > pages * 0.5 then return nil end -- a table of contents we cannot trust
    local chapter
    for j = i + 1, #list do
        if list[j].depth <= first.depth and list[j].page > first.page then
            chapter = list[j].page
            break
        end
    end
    return { start = math.max(1, first.page), chapter = chapter, pages = pages }
end

--- Two marks tables hold the same pages.
function Core.sameMarks(a, b)
    if a == nil or b == nil then return a == b end
    return a.start == b.start and a.chapter == b.chapter and a.pages == b.pages
end

--- Copy saved marks onto a book as fractions of the book (they survive a
-- font size change better than page numbers): book.m_start, book.m_chap.
function Core.applyMarks(book, marks)
    book.m_start, book.m_chap = nil, nil
    if type(marks) ~= "table" then return book end
    local pages, start = tonumber(marks.pages), tonumber(marks.start)
    if not pages or pages < 2 or not start then return book end
    book.m_start = start / pages
    book.m_chap = tonumber(marks.chapter) and tonumber(marks.chapter) / pages or nil
    return book
end

--- "unread", "barely", "reading", "finished" or "on_hold" (see above).
-- `threshold` is the "Barely started" setting, used when the book's
-- chapters are not known.
function Core.readingStage(book, threshold)
    local status = book.status or "new"
    if status == "complete" then return "finished" end
    if status == "abandoned" then return "on_hold" end
    if status == "new" then return "unread" end
    local p = tonumber(book.percent)
    if not p or p <= 0 then return "unread" end
    local start = tonumber(book.m_start)
    if start then
        local pages = tonumber(book.pages)
        local slack = pages and pages > 0 and 0.5 / pages or 0.001
        if p <= start + slack then return "unread" end
        local chap = tonumber(book.m_chap)
        if (chap and p >= chap - slack) or p >= start + Core.CHAPTER_CAP then return "reading" end
        return "barely"
    end
    local pages = tonumber(book.pages)
    if p <= Core.UNREAD_PERCENT or (pages and pages > 0 and p * pages <= Core.UNREAD_PAGES + 0.01) then
        return "unread"
    end
    if p < Core.barelyThreshold(threshold) then return "barely" end
    return "reading"
end

--- Past the start of the text but not a chapter in (see Core.readingStage).
function Core.isBarelyStarted(book, threshold)
    return Core.readingStage(book, threshold) == "barely"
end

local FILTER_STAGE = { unread = "unread", reading = "reading", barely = "barely", finished = "finished" }

local function wants(filter, book, threshold)
    local stage = FILTER_STAGE[filter]
    return stage ~= nil and Core.readingStage(book, threshold) == stage
end

--- Books matching a filter chip. `threshold` is for "barely".
function Core.filterStatus(books, filter, threshold)
    if not FILTER_STAGE[filter] then return books end
    local out = {}
    for _, b in ipairs(books) do
        if wants(filter, b, threshold) then table.insert(out, b) end
    end
    return out
end

function Core.countFilters(books, threshold)
    local counts = { all = #books }
    for _, f in ipairs(Core.FILTERS) do
        if f ~= "all" then counts[f] = 0 end
    end
    for _, b in ipairs(books) do
        for _, f in ipairs(Core.FILTERS) do
            if f ~= "all" and wants(f, b, threshold) then counts[f] = counts[f] + 1 end
        end
    end
    return counts
end

----------------------------------------------------------------------------
-- Typo-tolerant search ("Typo-tolerant search", on unless turned off)
----------------------------------------------------------------------------
--
-- Each book gets, once, when it is indexed (Core.buildSearchKey):
--   search_norm   title, authors, series and file name (its search_key),
--                 with accents folded (Brontë -> bronte) and punctuation
--                 turned into spaces;
--   search_tokens the words of search_norm.
-- A query word then matches a book when it is a substring of search_norm,
-- or, for words of 4+ letters, when it is within a small edit distance of
-- the start of one of the book's words (so a typo is forgiven while the
-- word is still being typed). Distances are memoised per (query word, book
-- word), so every keystroke only computes words it has not met before.

--- Accented Latin letters (both cases) -> plain ASCII, keyed by UTF-8 sequence.
local FOLD = {}
do
    local groups = {
        a = "àáâãäåāăąǎÀÁÂÃÄÅĀĂĄǍ", c = "çćĉċčÇĆĈĊČ", d = "ďđðĎĐÐ",
        e = "èéêëēĕėęěÈÉÊËĒĔĖĘĚ", g = "ĝğġģĜĞĠĢ", h = "ĥħĤĦ",
        i = "ìíîïĩīĭįıǐÌÍÎÏĨĪĬĮİǏ", j = "ĵĴ", k = "ķĶ", l = "ĺļľŀłĹĻĽĿŁ",
        n = "ñńņňŉÑŃŅŇ", o = "òóôõöøōŏőǒÒÓÔÕÖØŌŎŐǑ", r = "ŕŗřŔŖŘ",
        s = "śŝşšŚŜŞŠ", t = "ţťŧŢŤŦ", u = "ùúûüũūŭůűųǔÙÚÛÜŨŪŬŮŰŲǓ",
        w = "ŵŴ", y = "ýÿŷÝŸŶ", z = "źżžŹŻŽ",
        ss = "ß", ae = "æÆ", oe = "œŒ", th = "þÞ",
    }
    for plain, chars in pairs(groups) do
        for ch in chars:gmatch("[\192-\247][\128-\191]*") do FOLD[ch] = plain end
    end
end
Core.FOLD = FOLD

--- Lower-case, fold accents, drop apostrophes and turn other punctuation
-- into spaces. Letters of other scripts are kept as they are.
function Core.normalizeText(s, lower)
    if type(s) ~= "string" or s == "" then return "" end
    s = (lower or string.lower)(s)
    if s:find("[\128-\255]") then
        s = s:gsub("[\195-\201][\128-\191]", FOLD)
        s = s:gsub("\226\128[\152\153]", "") -- ‘ ’
        s = s:gsub("\226\128[\147\148\156\157\166]", " ") -- – — “ ” …
        s = s:gsub("\194[\160-\191]", " ") -- no-break space, « » ¿ ¡ · etc.
        s = s:lower() -- folded capitals
    end
    if s:find("[%c%p]") then
        s = s:gsub("'", ""):gsub("[%c%p]", " ")
    end
    return s
end

--- Edits forgiven in a query word of `n` letters.
function Core.typoBudget(n)
    if n >= 8 then return 2 elseif n >= 4 then return 1 end
    return 0
end

local byte = string.byte
local min = math.min
-- reusable rows for the distance table
local row2, row1, row0 = {}, {}, {}

--- Smallest Damerau-Levenshtein (optimal string alignment) distance between
-- `q` and any prefix of `t`, or nil when it is above `cap`. Columns walk `t`
-- one letter at a time; it gives up as soon as a whole column is over `cap`.
function Core.prefixDistance(q, t, cap)
    local n, m = #q, #t
    if m < n - cap then return nil end
    local prev2, prev, cur = row2, row1, row0
    for i = 0, n do prev[i] = i end
    local best = prev[n]
    local tj1 -- t's previous letter
    for j = 1, m do
        local tj = byte(t, j)
        cur[0] = j
        local colmin = j
        local qi1
        for i = 1, n do
            local qi = byte(q, i)
            local cost = (qi == tj) and 0 or 1
            local v = prev[i - 1] + cost
            local del = prev[i] + 1
            if del < v then v = del end
            local ins = cur[i - 1] + 1
            if ins < v then v = ins end
            if i > 1 and j > 1 and qi == tj1 and qi1 == tj then
                local tr = prev2[i - 2] + 1
                if tr < v then v = tr end
            end
            cur[i] = v
            if v < colmin then colmin = v end
            qi1 = qi
        end
        if cur[n] < best then best = cur[n] end
        if best == 0 or colmin > cap then break end
        prev2, prev, cur = prev, cur, prev2
        tj1 = tj
    end
    if best <= cap then return best end
    return nil
end

-- memo[query word][book word] = distance or false; reset when it grows big.
local memo, memo_words = {}, 0

local function wordCost(word, budget, tokens)
    local cache = memo[word]
    if not cache then
        if memo_words >= 64 then memo, memo_words = {}, 0 end
        cache = {}
        memo[word] = cache
        memo_words = memo_words + 1
    end
    local best
    for k = 1, #tokens do
        local t = tokens[k]
        local d = cache[t]
        if d == nil then
            d = Core.prefixDistance(word, t, budget) or false
            cache[t] = d
        end
        if d and (not best or d < best) then
            best = d
            if d == 0 then break end
        end
    end
    return best
end

--- How well `book` matches the normalised query words:
-- 0 = every word is a substring (after folding), n > 0 = total edits, nil = no match.
function Core.fuzzyScore(book, words, lower)
    local norm = book.search_norm
    if not norm then Core.buildSearchKey(book, lower); norm = book.search_norm end
    local find = string.find
    local total = 0
    for j = 1, #words do
        local w = words[j]
        if not find(norm, w, 1, true) then
            local budget = Core.typoBudget(#w)
            if budget == 0 then return nil end
            local d = wordCost(w, budget, book.search_tokens)
            if not d then return nil end
            total = total + d
        end
    end
    return total
end

--- Search with typos forgiven. Order: books where every word is found as
-- typed (the plain search), then books that match once accents and
-- punctuation are ignored, then close matches by number of edits. Within
-- each group the order of `books` is kept.
function Core.searchFuzzy(books, query, lower)
    local raw = Core.queryWords(query, lower)
    if #raw == 0 then return books end
    local words = {}
    for w in Core.normalizeText(query, lower):gmatch("%S+") do words[#words + 1] = w end
    local exact, buckets, maxd = {}, {}, 0
    local find = string.find
    for i = 1, #books do
        local b = books[i]
        local key = b.search_key or Core.buildSearchKey(b, lower)
        local ok = true
        for j = 1, #raw do
            if not find(key, raw[j], 1, true) then ok = false; break end
        end
        if ok then
            exact[#exact + 1] = b
        elseif #words > 0 then
            local d = Core.fuzzyScore(b, words, lower)
            if d then
                local bucket = buckets[d]
                if not bucket then bucket = {}; buckets[d] = bucket end
                bucket[#bucket + 1] = b
                if d > maxd then maxd = d end
            end
        end
    end
    for d = 0, maxd do
        local bucket = buckets[d]
        if bucket then
            for k = 1, #bucket do exact[#exact + 1] = bucket[k] end
        end
    end
    return exact
end

--- "Typo-tolerant search": on unless turned off.
function Core.fuzzySearch(settings)
    return not (settings and settings.fuzzy_search == false)
end

----------------------------------------------------------------------------
-- Search index
----------------------------------------------------------------------------

--- Precompute the lower-cased text searched for each book: title, authors,
-- series and file name. `lower` defaults to string.lower; KOReader passes a
-- Unicode-aware one.
function Core.buildSearchKey(book, lower)
    lower = lower or string.lower
    local authors = table.concat(book.authors or {}, " ")
    local parts = {
        book.title or "",
        authors,
        book.series or "",
        book.name or "",
    }
    if type(book.copies) == "table" then
        for _, c in ipairs(book.copies) do
            parts[#parts + 1] = c.name or ""
            parts[#parts + 1] = c.folder or ""
        end
    end
    book.search_key = lower(table.concat(parts, "\n"))
    -- for "Typo-tolerant search" (see Core.searchFuzzy)
    local norm = Core.normalizeText(book.search_key)
    local tokens, n = {}, 0
    for w in norm:gmatch("%S+") do n = n + 1; tokens[n] = w end
    book.search_norm, book.search_tokens = norm, tokens
    local into = book.search_into -- (a shelf: keep the key on the shelf itself)
    if into then
        into.search_key, into.search_norm, into.search_tokens = book.search_key, norm, tokens
    end
    return book.search_key
end

function Core.indexBooks(books, lower)
    for _, b in ipairs(books) do Core.buildSearchKey(b, lower) end
    return books
end

--- Split a query into lower-cased words.
function Core.queryWords(query, lower)
    lower = lower or string.lower
    local words = {}
    if type(query) ~= "string" then return words end
    for w in lower(query):gmatch("%S+") do table.insert(words, w) end
    return words
end

--- Fast search over precomputed keys. Every word must appear somewhere.
-- When `previous` (the results for a shorter prefix of this query) is
-- given, only those are scanned: typing narrows, it never widens.
-- With `fuzzy`, typos are forgiven (Core.searchFuzzy); `previous` is then
-- ignored, since a longer word may forgive more and results are ranked.
function Core.searchIndexed(books, query, lower, previous, fuzzy)
    if fuzzy then return Core.searchFuzzy(books, query, lower) end
    local words = Core.queryWords(query, lower)
    if #words == 0 then return books end
    local source = previous or books
    local out = {}
    local find = string.find
    for i = 1, #source do
        local b = source[i]
        local key = b.search_key or Core.buildSearchKey(b, lower)
        local ok = true
        for j = 1, #words do
            if not find(key, words[j], 1, true) then ok = false; break end
        end
        if ok then out[#out + 1] = b end
    end
    return out
end

--- What the search bar searches here: the books of an open shelf, all
-- books on the Books tab, else the shelves of the tab ("authors",
-- "series", "collections").
function Core.searchScope(tab, group)
    if group or tab == "books" or tab == nil then return "books" end
    return tab
end

--- The distinct authors of `books`, in order of first appearance.
function Core.groupAuthors(books)
    local seen, out = {}, {}
    for _, b in ipairs(books or {}) do
        for _, a in ipairs(b.authors or {}) do
            if a ~= "" and not seen[a] then seen[a] = true; out[#out + 1] = a end
        end
    end
    return out
end

--- Search a tab's shelves by name, with the same matcher as books
-- (typos forgiven when `fuzzy`). A series also matches its authors.
function Core.searchGroups(groups, query, lower, fuzzy)
    for _, g in ipairs(groups) do
        if not g.search_key then
            if g.kind == "series" and not g.authors then g.authors = Core.groupAuthors(g.books) end
            -- the key holds only the name (and a series' authors)
            Core.buildSearchKey({ name = g.name, authors = g.kind == "series" and g.authors or nil,
                search_into = g }, lower)
        end
    end
    return Core.searchIndexed(groups, query, lower, nil, fuzzy)
end

--- True when `new_query` only extends `old_query` (so old results can be narrowed).
function Core.isRefinement(old_query, new_query)
    if not old_query or old_query == "" then return false end
    old_query = old_query:gsub("%s+$", "")
    if old_query == "" then return false end
    return new_query:sub(1, #old_query) == old_query
end

----------------------------------------------------------------------------
-- Paging
----------------------------------------------------------------------------

--- How many pages a list of `n` items needs when page 1 holds
-- `first_per_page` and every later page holds `later_per_page`.
-- Omit `later_per_page` (or pass the same value) for even pages.
function Core.pageCount(n, first_per_page, later_per_page)
    n = math.max(0, math.floor(tonumber(n) or 0))
    local first = math.max(1, math.floor(tonumber(first_per_page) or 1))
    local later = math.max(1, math.floor(tonumber(later_per_page) or first))
    if n <= first then return 1 end
    return 1 + math.ceil((n - first) / later)
end

--- 1-based page that holds the item at 1-based index `i`.
function Core.pageOfIndex(i, first_per_page, later_per_page)
    i = math.floor(tonumber(i) or 0)
    local first = math.max(1, math.floor(tonumber(first_per_page) or 1))
    local later = math.max(1, math.floor(tonumber(later_per_page) or first))
    if i <= first then return 1 end
    return 2 + math.floor((i - first - 1) / later)
end

--- Return the slice for `page` (1-based) and the clamped page and page count.
-- Page 1 holds `per_page` items. When `later_per_page` is set, pages 2+
-- hold that many instead (the Books tab uses this so page 1 can leave
-- room for the Continue reading strip while later pages use the full body).
function Core.page(list, per_page, page, later_per_page)
    list = list or {}
    local n = #list
    local first = math.max(1, math.floor(tonumber(per_page) or 1))
    local later = math.max(1, math.floor(tonumber(later_per_page) or first))
    local pages = Core.pageCount(n, first, later)
    page = math.max(1, math.min(pages, math.floor(tonumber(page) or 1)))
    local start, size
    if page == 1 then
        start, size = 1, first
    else
        start, size = first + (page - 2) * later + 1, later
    end
    local out = {}
    for i = start, math.min(n, start + size - 1) do
        out[#out + 1] = list[i]
    end
    return out, page, pages
end

--- How many columns/rows of tiles fit. Covers keep a 2:3 aspect ratio.
-- `min_ratio` (default 0.7) is how much smaller covers may get to fit one
-- more row.
function Core.gridLayout(width, height, cols, label_h, gap, min_ratio)
    cols = math.max(1, cols)
    min_ratio = min_ratio or 0.7
    gap = gap or 0
    local tile_w = math.floor((width - gap * (cols + 1)) / cols)
    local cover_h = math.floor(tile_w * 1.5)
    local tile_h = cover_h + label_h
    local rows = math.max(1, math.floor((height - gap) / (tile_h + gap)))
    -- If one more row fits with covers at least 70% as tall, prefer it:
    -- a fuller page beats big covers and a blank strip at the bottom.
    local more = rows + 1
    local cover_more = math.floor((height - gap) / more) - gap - label_h
    if cover_more >= min_ratio * cover_h then
        rows, cover_h = more, cover_more
        tile_h = cover_h + label_h
    end
    -- If even one row does not fit, shrink covers to the space we have.
    if tile_h + 2 * gap > height then
        tile_h = math.max(label_h + 10, height - 2 * gap)
        cover_h = tile_h - label_h
    end
    return { cols = cols, rows = rows, tile_w = tile_w, tile_h = tile_h, cover_h = cover_h, per_page = cols * rows }
end

--- How many list rows fit, one book (or group) per row.
-- `min_row_h` is the smallest row that fits the text; rows are stretched to
-- fill the height exactly so the footer stays put. The thumbnail keeps the
-- 2:3 cover ratio inside the row's padding. `opts.max_rows` caps the rows
-- (taller rows instead of a crowded page on big screens).
-- @treturn table `{ rows, row_h, thumb_w, thumb_h, per_page }`
function Core.listLayout(height, min_row_h, pad, opts)
    pad = pad or 0
    min_row_h = math.max(1, min_row_h)
    local rows = math.max(1, math.floor(height / min_row_h))
    if opts and opts.max_rows then rows = math.min(rows, opts.max_rows) end
    local row_h = math.max(min_row_h, math.floor(height / rows))
    if rows == 1 then row_h = math.max(1, math.min(row_h, height)) end
    local thumb_h = math.max(1, row_h - 2 * pad)
    local thumb_w = math.max(1, math.floor(thumb_h * 2 / 3 + 0.5))
    return { rows = rows, row_h = row_h, thumb_w = thumb_w, thumb_h = thumb_h, per_page = rows }
end

-- grid: covers with titles; covers: the cover and its progress only;
-- list: a row per item (covers for books, text for authors and series);
-- compact: one line per row, many rows per page.
Core.VIEWS = { "grid", "list", "compact", "compact2", "covers" }

--- A saved view mode, falling back to "grid".
function Core.viewMode(v)
    if v == "list" or v == "list2" or v == "compact" or v == "compact2" or v == "covers" then return v end
    return "grid"
end

--- The ☰ menu's View picker: three cover sizes (columns), List, Compact,
-- and Cover only. Remembered per shelf, same as the other layouts.
Core.VIEW_PICKER = {
    { id = "small", view = "grid", columns = 5 },
    { id = "medium", view = "grid", columns = 4 },
    { id = "large", view = "grid", columns = 3 },
    { id = "list", view = "list" },
    { id = "list2", view = "list2" },
    { id = "compact", view = "compact" },
    { id = "compact2", view = "compact2" },
    { id = "covers", view = "covers" },
}

--- One line per row (Compact, or Compact in two columns).
function Core.isCompact(view_mode)
    return view_mode == "compact" or view_mode == "compact2"
end

--- Covers with no title or author under them. Progress and badges stay.
function Core.isCoverOnly(view_mode)
    return view_mode == "covers"
end

--- Columns of rows: 2 for "compact2", else 1.
function Core.listColumns(view_mode)
    local mode = Core.viewMode(view_mode)
    if mode == "compact2" or mode == "list2" then return 2 end
    return 1
end

--- Split a page into `cols` columns of up to `rows`, filled column by
-- column (down the left column, then the right).
function Core.columnMajor(items, rows, cols)
    local out = {}
    for c = 1, cols do
        local col = {}
        for r = 1, rows do
            local item = items[(c - 1) * rows + r]
            if item == nil then break end
            col[#col + 1] = item
        end
        out[c] = col
    end
    return out
end

--- Which picker entry is showing now (nil: a grid at another column count).
function Core.viewPick(view_mode, columns)
    view_mode = Core.viewMode(view_mode)
    for _, p in ipairs(Core.VIEW_PICKER) do
        if p.view == view_mode and (p.columns == nil or p.columns == columns) then return p.id end
    end
    return nil
end

--- Cover sizes, in picker order: Small (5 columns), Medium (4), Large (3).
Core.COVER_COLUMNS = { 5, 4, 3 }

--- Footer size button: one step at a time, large covers first.
-- 3 columns, then 4, then 5, then back to 3. The previous order wrapped
-- from large straight to small, so a tap went 3 covers, then 10, then 8 (#13).
Core.SIZE_COLUMNS = { 3, 4, 5 }

--- Next cover size after `cols`. Unknown counts land on Medium (4).
-- The footer size control steps through SIZE_COLUMNS and does not change layout.
function Core.nextColumns(cols)
    cols = tonumber(cols)
    for i, c in ipairs(Core.SIZE_COLUMNS) do
        if c == cols then return Core.SIZE_COLUMNS[i % #Core.SIZE_COLUMNS + 1] end
    end
    return 4
end

--- Footer layout button. "classic" is the v0.7.7 cycle: grid, list,
-- compact, compact · 2 columns. "layouts" is cover grid, list, and a
-- two-column list, without a second list that only changes row size (#13).
-- Absent means classic, so a v0.7.7 settings table keeps the old button.
function Core.layoutButton(settings)
    if type(settings) == "table" and settings.layout_button == "layouts" then return "layouts" end
    return "classic"
end

Core.CLASSIC_FORMS = { "grid", "list", "compact", "compact2" }
Core.LAYOUT_FORMS = { "grid", "list", "list2" }
Core.VIEW_FORMS = Core.LAYOUT_FORMS

--- The layouts-only form for a saved mode. Compact counts as the
-- one-column list, two-column Compact as the two-column list.
function Core.cycleForm(mode)
    mode = Core.viewMode(mode)
    if mode == "compact" then return "list" end
    if mode == "compact2" or mode == "list2" then return "list2" end
    if mode == "list" then return "list" end
    return "grid"
end

--- Next layout after `mode`. `button` nil or "classic" is the four-state
-- cycle. "layouts" is the three-layout cycle. Either way the cover size
-- is a separate step.
function Core.nextViewMode(mode, button)
    if button == "layouts" then
        local form = Core.cycleForm(mode)
        local forms = Core.LAYOUT_FORMS
        for i, m in ipairs(forms) do
            if m == form then return forms[i % #forms + 1] end
        end
        return "list"
    end
    mode = Core.viewMode(mode)
    local forms = Core.CLASSIC_FORMS
    for i, m in ipairs(forms) do
        if m == mode then return forms[i % #forms + 1] end
    end
    return "grid"
end

--- A saved view v0.7.7 understood. Unknown names become the cover grid,
-- which is what the view picker falls back to. Compact and Compact · 2
-- columns stay themselves: they are still real layouts.
function Core.migrateView(v)
    if v == nil then return nil end
    if Core.viewMode(v) == v then return v end
    return "grid"
end

--- 3, 4 and 5 columns are the three cover sizes. Anything else moves to
-- the nearest of those, so a saved size is not dropped to the default.
function Core.closestColumns(n)
    n = tonumber(n)
    if not n then return nil end
    if n == 3 or n == 4 or n == 5 then return n end
    local best, dist = 4, math.huge
    for _, c in ipairs(Core.SIZE_COLUMNS) do
        local d = math.abs(n - c)
        if d < dist then best, dist = c, d end
    end
    return best
end

--- Rewrite only values the new build would otherwise forget. A v0.7.7
-- table's compact, list, grid, covers and column counts 3, 4 and 5 stay.
function Core.migrateSettings(settings)
    if type(settings) ~= "table" then return settings end
    if settings.view ~= nil then settings.view = Core.migrateView(settings.view) end
    if settings.columns ~= nil then
        local cols = Core.closestColumns(settings.columns)
        if cols then settings.columns = cols end
    end
    if type(settings.view_memory) == "table" then
        for _, entry in pairs(settings.view_memory) do
            if type(entry) == "table" and entry.view ~= nil then
                entry.view = Core.migrateView(entry.view)
            end
        end
    end
    return settings
end

--- Footer view button icon: three columns for the cover grid, two for a
-- two-column list, one for a single column.
function Core.viewFormIcon(mode)
    mode = Core.viewMode(mode)
    if mode == "compact2" or mode == "list2" then return "column.two" end
    if mode == "grid" then return "column.three" end
    return "column.one"
end

--- List rows of shelves are text only (no cover art) on Authors and Series.
function Core.textRows(view_mode, kind, tab)
    local mode = Core.viewMode(view_mode)
    return (mode == "list" or mode == "list2") and kind == "groups" and (tab == "authors" or tab == "series")
end

----------------------------------------------------------------------------
-- Continue reading
----------------------------------------------------------------------------

--- Books being read (status "reading"), most recently opened first.
-- Finished, on-hold and unread books are left out. Books with no history
-- entry come after opened ones, then by file date.
function Core.continueReading(books, n)
    local picked = {}
    for _, b in ipairs(books) do
        if b.status == "reading" then picked[#picked + 1] = b end
    end
    table.sort(picked, Core.comparator("recent"))
    local out = {}
    for i = 1, math.min(n or 5, #picked) do out[i] = picked[i] end
    return out
end

--- Books you have opened, most recently opened first, whatever their status
-- (reading, finished, on hold, or opened but still unread). Books with no
-- History entry are left out, and so are books whose file is gone, when
-- `exists(path)` is given (it is only asked about the books that would show).
function Core.recentlyOpened(books, n, exists)
    local picked = {}
    for _, b in ipairs(books) do
        if type(b.last_opened) == "number" and b.last_opened > 0 then picked[#picked + 1] = b end
    end
    table.sort(picked, Core.comparator("recent"))
    local out = {}
    n = n or 5
    for _, b in ipairs(picked) do
        if #out >= n then break end
        if not exists or exists(b.path) then out[#out + 1] = b end
    end
    return out
end

--- The grid's books minus those already in the top row (matched by path),
-- so a book is never on screen twice. Order is kept; `items` is not changed.
function Core.withoutShown(items, shown)
    if not shown or #shown == 0 then return items end
    local skip = {}
    for _, b in ipairs(shown) do if b.path then skip[b.path] = true end end
    local out = {}
    for _, it in ipairs(items) do
        if not (it.path and skip[it.path]) then out[#out + 1] = it end
    end
    return out
end

--- The top row of the Books tab: "continue" (Continue reading, the default)
-- or "recent" (Recently opened).
Core.TOP_ROWS = { "continue", "recent" }
function Core.topRow(v)
    if v == "recent" then return "recent" end
    return "continue"
end

--- Store the top row choice in the plugin's `settings` and save them with
-- `save()`. Returns the stored value ("continue" for anything unknown).
function Core.setTopRow(settings, mode, save)
    settings.top_row = Core.topRow(mode)
    if save then save() end
    return settings.top_row
end

--- The books for the top row in `mode`.
function Core.topRowBooks(mode, books, n, exists)
    if Core.topRow(mode) == "recent" then return Core.recentlyOpened(books, n, exists) end
    return Core.continueReading(books, n)
end

--- True unless the reader turned **Filter expands shelf** off.
-- Absent (a v0.7.7 settings table) keeps the old behaviour: a filter
-- hides the widgets.
function Core.filterExpands(settings)
    return not (type(settings) == "table" and settings.filter_expands == false)
end

--- Whether the Continue reading strip belongs on screen now.
-- With **Filter expands shelf** on (the default, and any saved table that
-- does not mention it), a filter other than All hides the strip. Turn the
-- setting off and a filter leaves the shelf's expansion alone (#11).
-- Search, another tab, an open group and the keyboard still hide it.
-- @tparam table state `{ enabled, tab, group, query, filter, keyboard, filter_expands }`
function Core.showContinue(state)
    if not state.enabled then return false end
    if state.tab ~= "books" or state.group then return false end
    if state.query and state.query:match("%S") then return false end
    if state.keyboard then return false end
    if state.filter_expands ~= false and state.filter and state.filter ~= "all" then return false end
    return true
end

--- Size the Continue reading strip.
-- `body_h` is the height of the grid area before the strip takes its share;
-- `label_h` is the text under each cover and `header_h` the strip's heading.
-- Up to `slots` equal slots across the width; covers are 2:3.
-- Returns nil when there is nothing to show or when the books below would
-- be left less than `min_rest` pixels.
-- @treturn table `{ count, slots, slot_w, cover_h, tile_h, height }`
function Core.continueLayout(width, body_h, n_books, label_h, header_h, gap, opts)
    opts = opts or {}
    local slots = opts.slots or 5
    local frac = opts.frac or 0.22
    local min_rest = opts.min_rest or 0
    gap = gap or 0
    if n_books <= 0 then return nil end
    local slot_w = math.floor((width - gap * (slots + 1)) / slots)
    -- cover height: a share of the body, but never wider than the slot allows
    local cover_h = math.min(math.floor(body_h * frac), math.floor(slot_w * 1.5))
    if cover_h < 2 * label_h then return nil end
    local tile_h = cover_h + label_h
    local height = header_h + tile_h + gap
    if body_h - height < min_rest then return nil end
    return {
        count = math.min(n_books, slots),
        slots = slots,
        slot_w = slot_w,
        cover_h = cover_h,
        tile_h = tile_h,
        height = height,
    }
end

--- The book to resume: the most recently opened book still being read.
function Core.resumeBook(books)
    return Core.continueReading(books, 1)[1]
end

--- "just now", "5 min ago", "3 h ago", "yesterday", "4 days ago", or nil
-- (no time, or older than `max_days`, default 30: the caller shows a date).
function Core.relativeTime(ts, now, max_days)
    ts, now = tonumber(ts), tonumber(now)
    if not ts or not now or ts <= 0 then return nil end
    local d = math.max(0, now - ts)
    if d < 60 then return "just now" end
    if d < 3600 then return string.format("%d min ago", math.floor(d / 60)) end
    if d < 86400 then return string.format("%d h ago", math.floor(d / 3600)) end
    local days = math.floor(d / 86400)
    if days == 1 then return "yesterday" end
    if days <= (max_days or 30) then return string.format("%d days ago", days) end
    return nil
end

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

--- A short date for a row: "Just now", "5m ago", "2h ago", "Yesterday",
-- "12 Oct", or "12 Oct 2024" in another year. nil without a time.
function Core.shortDate(ts, now)
    ts, now = tonumber(ts), tonumber(now)
    if not ts or ts <= 0 then return nil end
    now = now or os.time()
    local d = now - ts
    if d >= 0 and d < 60 then return "Just now" end
    if d >= 0 and d < 3600 then return string.format("%dm ago", math.floor(d / 60)) end
    if d >= 0 and d < 86400 then return string.format("%dh ago", math.floor(d / 3600)) end
    local t, n = os.date("*t", ts), os.date("*t", now)
    local y = os.date("*t", now - 86400)
    if t.year == y.year and t.yday == y.yday then return "Yesterday" end
    local s = t.day .. " " .. MONTHS[t.month]
    if t.year ~= n.year then s = s .. " " .. t.year end
    return s
end

--- The date a row shows for its sort: when it was last opened (Last read)
-- or added (Date added), or the publication year (Author, then year).
-- nil for other sorts, never-opened books, and books with no year.
function Core.sortDate(book, sort, now)
    if not book then return nil end
    if sort == "recent" then return Core.shortDate(book.last_opened, now) end
    if sort == "added" then return Core.shortDate(book.modification, now) end
    if sort == "author_year" then
        local y = Core.publicationYear(book.year)
        if y then return tostring(y) end
    end
    return nil
end

--- Whole percent read, e.g. 0.426 -> 43. nil without a percent.
function Core.percentText(p)
    p = tonumber(p)
    if not p then return nil end
    return string.format("%d %%", math.floor(math.max(0, math.min(1, p)) * 100 + 0.5))
end

----------------------------------------------------------------------------
-- Series
----------------------------------------------------------------------------

--- "3", "2.5" or nil.
function Core.seriesNumber(idx)
    idx = tonumber(idx)
    if not idx then return nil end
    if idx == math.floor(idx) then return string.format("%d", idx) end
    return (string.format("%.2f", idx):gsub("0+$", ""):gsub("%.$", ""))
end

--- A series' books in reading order: by series_index; books without one
-- go last, by title (then path, so the order is stable).
function Core.seriesOrder(books, collate)
    local copy = {}
    for i, b in ipairs(books) do copy[i] = b end
    table.sort(copy, function(a, b)
        local ai, bi = tonumber(a.series_index), tonumber(b.series_index)
        if ai and bi and ai ~= bi then return ai < bi end
        if ai and not bi then return true end
        if bi and not ai then return false end
        local at, bt = a.title or a.name or "", b.title or b.name or ""
        if at ~= bt then return cmpText(at, bt, collate) end
        return (a.path or "") < (b.path or "")
    end)
    return copy
end

--- Every book of `series`, in reading order.
function Core.seriesBooks(books, series, collate)
    local out = {}
    if not series then return out end
    for _, b in ipairs(books) do
        if b.series == series then out[#out + 1] = b end
    end
    return Core.seriesOrder(out, collate)
end

--- `{ read = finished books, total = books }` for a series.
function Core.seriesProgress(books)
    local read = 0
    for _, b in ipairs(books) do
        if b.status == "complete" then read = read + 1 end
    end
    return { read = read, total = #books }
end

--- Which book to open after (`dir` = 1) or before (`dir` = -1) `current`
-- in its series. `ordered` is Core.seriesOrder output and holds `current`
-- (matched by path).
-- Next: the first later book that is not finished; if every later book is
-- finished, simply the next one. Previous: the one just before.
-- Copies of the current book (same series number, e.g. an EPUB and a PDF)
-- are skipped. Returns nil at either end, or when `current` is not there.
-- `opts.skip_finished = false` makes Next the plain next book.
function Core.seriesNeighbour(ordered, current, dir, opts)
    if not current then return nil end
    local pos
    for i, b in ipairs(ordered) do
        if b.path == current.path then pos = i; break end
    end
    if not pos then return nil end
    local cur_idx = tonumber(current.series_index)
    local function same_number(b)
        return cur_idx ~= nil and tonumber(b.series_index) == cur_idx
    end
    local first
    local i = pos + dir
    while ordered[i] do
        local b = ordered[i]
        if not same_number(b) then
            if dir < 0 then return b end
            first = first or b
            if b.status ~= "complete" or (opts and opts.skip_finished == false) then return b end
        end
        i = i + dir
    end
    return first
end

----------------------------------------------------------------------------
-- Calibre metadata (metadata.calibre written by calibre or the Calibre plugin)
----------------------------------------------------------------------------

local function plain(v)
    -- rapidjson null and other userdata/cdata become nil
    if type(v) == "string" or type(v) == "number" or type(v) == "boolean" then return v end
    return nil
end

--- Turn calibre's list into `{ [absolute path] = props }`.
-- `entries` is the decoded JSON array; `base_dir` is the folder holding the
-- metadata.calibre file (calibre's lpath values are relative to it).
function Core.calibreIndex(entries, base_dir)
    local map = {}
    base_dir = (base_dir or ""):gsub("/+$", "")
    if type(entries) ~= "table" then return map end
    for _, e in ipairs(entries) do
        local lpath = type(e) == "table" and plain(e.lpath)
        if type(lpath) == "string" and lpath ~= "" then
            local authors = {}
            if type(e.authors) == "table" then
                for _, a in ipairs(e.authors) do
                    if type(a) == "string" and a ~= "" then table.insert(authors, a) end
                end
            end
            local path = lpath:sub(1, 1) == "/" and lpath or (base_dir .. "/" .. lpath)
            local uuid = plain(e.uuid)
            map[path] = {
                title = plain(e.title),
                authors = #authors > 0 and table.concat(authors, "\n") or nil,
                series = plain(e.series),
                series_index = tonumber(plain(e.series_index)),
                keywords = type(e.tags) == "table" and table.concat(e.tags, "\n") or nil,
                uuid = type(uuid) == "string" and uuid or nil,
                isbn = isbnFromEntry(e),
                year = Core.publicationYear(plain(e.pubdate)),
            }
        end
    end
    return map
end

--- Candidate folders that may hold a metadata.calibre for `root`:
-- the root and each parent (calibre writes it at the device root,
-- e.g. /mnt/us, with lpaths like "documents/...").
function Core.calibreCandidateDirs(root, extra)
    local dirs, seen = {}, {}
    local function add(d)
        if d and d ~= "" and not seen[d] then seen[d] = true; table.insert(dirs, d) end
    end
    local d = root:gsub("/+$", "")
    while d and d ~= "" do
        add(d)
        d = d:match("^(.*)/[^/]*$")
    end
    for _, e in ipairs(extra or {}) do add((e:gsub("/+$", ""))) end
    return dirs
end

----------------------------------------------------------------------------
-- Incremental index cache
----------------------------------------------------------------------------

Core.CACHE_VERSION = 4

--- Reading state kept in the index cache (refreshed when the sidecar changes).
-- `opened`, `doc_status` and `time_left` ride along so a tile never has to
-- open a sidecar or the statistics database again.
Core.STATE_FIELDS = { "sc_mtime", "status", "percent", "pages", "m_start", "m_chap",
    "opened", "doc_status", "time_left", "open_path", "finished_at", "rating" }

function Core.copyState(to, from)
    for _, k in ipairs(Core.STATE_FIELDS) do to[k] = from[k] end
    return to
end

--- Decide which scanned files can reuse cached metadata.
-- A cached entry is reused when path, size, mtime and the calibre stamp match.
-- @treturn table list of books (cached metadata copied in where valid)
-- @treturn table list of books that need fresh metadata
function Core.reconcile(scanned, cache_entries, calibre_stamp)
    local reused, stale = {}, {}
    cache_entries = cache_entries or {}
    for _, f in ipairs(scanned) do
        local c = cache_entries[f.path]
        if c and c.size == f.size and c.modification == f.modification
                and c.cal == calibre_stamp and c.src ~= "file" then
            f.title, f.authors, f.series, f.series_index = c.title, c.authors, c.series, c.series_index
            f.keywords, f.src, f.cal = c.keywords, c.src, c.cal
            f.uuid, f.isbn = c.uuid, c.isbn
            -- false means "looked, no year". nil means a cache from before years.
            f.year = c.year
            -- (only books held in memory carry these; the disk cache does not)
            f.search_key, f.search_norm, f.search_tokens = c.search_key, c.search_norm, c.search_tokens
            Core.copyState(f, c)
            table.insert(reused, f)
        else
            -- keep reading state; only metadata is stale.
            -- A year already read for this exact file is kept, so a book
            -- whose only metadata is its name is not opened again.
            if c then
                Core.copyState(f, c)
                if c.size == f.size and c.modification == f.modification and c.year ~= nil then
                    f.year = c.year
                end
            end
            table.insert(stale, f)
        end
    end
    return reused, stale
end

local CACHED_FIELDS = {
    "size", "modification", "title", "authors", "series", "series_index",
    "keywords", "src", "cal", "uuid", "isbn", "year",
    "sc_mtime", "status", "percent", "pages", "m_start", "m_chap",
    "opened", "doc_status", "time_left", "open_path", "finished_at", "rating",
}

function Core.toCacheEntries(books)
    local entries = {}
    for _, b in ipairs(books) do
        local e = {}
        for _, k in ipairs(CACHED_FIELDS) do e[k] = b[k] end
        entries[b.path] = e
    end
    return entries
end

--- Serialize a plain table (strings, numbers, booleans, nested tables) to Lua source.
function Core.serialize(value)
    local buf = {}
    local function emit(v)
        local t = type(v)
        if t == "string" then
            buf[#buf + 1] = string.format("%q", v)
        elseif t == "number" then
            if v ~= v or v == math.huge or v == -math.huge then
                buf[#buf + 1] = "0"
            elseif v == math.floor(v) and math.abs(v) < 2^53 then
                buf[#buf + 1] = string.format("%d", v)
            else
                buf[#buf + 1] = string.format("%.17g", v)
            end
        elseif t == "boolean" then
            buf[#buf + 1] = tostring(v)
        elseif t == "table" then
            buf[#buf + 1] = "{"
            local n = #v
            for i = 1, n do emit(v[i]); buf[#buf + 1] = "," end
            local keys = {}
            for k in pairs(v) do
                if not (type(k) == "number" and k >= 1 and k <= n and k == math.floor(k)) then
                    table.insert(keys, k)
                end
            end
            table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
            for _, k in ipairs(keys) do
                buf[#buf + 1] = "["
                emit(k)
                buf[#buf + 1] = "]="
                emit(v[k])
                buf[#buf + 1] = ","
            end
            buf[#buf + 1] = "}"
        else
            buf[#buf + 1] = "nil"
        end
    end
    emit(value)
    return "return " .. table.concat(buf)
end

--- Load serialized data in an empty environment. Returns nil on any error.
function Core.deserialize(source)
    if type(source) ~= "string" then return nil end
    local fn = loadstring(source)
    if not fn then return nil end
    setfenv(fn, {})
    local ok, data = pcall(fn)
    if ok and type(data) == "table" then return data end
    return nil
end

--- Put `id` into a menu-order list just before `before` (at the end when
-- `before` is missing), or take it out when not `enabled`. Idempotent.
--- Move `id` to the front of a menu order list (added once, however often called).
function Core.placeFirst(list, id)
    for i = #list, 1, -1 do
        if list[i] == id then table.remove(list, i) end
    end
    table.insert(list, 1, id)
    return list
end

function Core.placeMenuButton(buttons, id, before, enabled)
    for i = #buttons, 1, -1 do
        if buttons[i] == id then table.remove(buttons, i) end
    end
    if not enabled then return buttons end
    local at = #buttons + 1
    for i, v in ipairs(buttons) do
        if v == before then at = i; break end
    end
    table.insert(buttons, at, id)
    return buttons
end

--- Remove every occurrence of `id` from a KOReader menu order list.
function Core.removeMenuItem(list, id)
    if type(list) ~= "table" then return list end
    for i = #list, 1, -1 do
        if list[i] == id then table.remove(list, i) end
    end
    return list
end

--- True when the user enabled "Library view only" (disables reader UI mods,
-- Colorsoft skinning, Controls panel, Reading Log shortcuts, Book Finished
-- modal, Sleep Screen Studio, and moves menu entries out of stock ☰ into
-- Tools -> More tools while keeping the Library icon in the top bar).
function Core.libraryOnlyMode(settings)
    return type(settings) == "table" and settings.library_only_mode == true
end

--- True when Library menu entries should live under Tools -> More tools
-- instead of KOReader's stock ☰ (main) menu, keeping Exit on page 1.
function Core.menuInTools(settings)
    return type(settings) == "table" and (settings.menu_in_tools == true or settings.library_only_mode == true)
end

----------------------------------------------------------------------------
-- Sleep screen: cover of the last book (KOReader's own "cover" screensaver)
----------------------------------------------------------------------------
-- `gs` is a small view of G_reader_settings: { read = f(key), save = f(key, value), del = f(key) }.
-- KOReader's "cover" sleep screen shows the cover of `lastfile` (the last book
-- opened), in the reader and in the file browser, unless
-- screensaver_hide_cover_in_filemanager is set. With no cover it falls back
-- to its own random-image / default picture.

local SLEEP_KEYS = { "screensaver_type", "screensaver_hide_cover_in_filemanager" }

--- True when KOReader will show the last book's cover everywhere.
function Core.sleepCoverOn(gs)
    return gs.read("screensaver_type") == "cover"
        and gs.read("screensaver_hide_cover_in_filemanager") ~= true
end

--- Switch KOReader's sleep screen to the last book's cover. Returns the
-- previous values (to keep for sleepCoverOff), or nil when it was already on.
function Core.sleepCoverEnable(gs)
    if Core.sleepCoverOn(gs) then return nil end
    local prev = {} -- prev[key] = { value = v }; {} when the key was unset
    for _, k in ipairs(SLEEP_KEYS) do
        prev[k] = { value = gs.read(k) }
    end
    gs.save("screensaver_type", "cover")
    if gs.read("screensaver_hide_cover_in_filemanager") == true then
        gs.save("screensaver_hide_cover_in_filemanager", false)
    end
    return prev
end

--- Put back what sleepCoverEnable replaced. Without saved values (cover was
-- chosen in KOReader's own menu), fall back to KOReader's default: "disable"
-- (leave the screen as it is).
function Core.sleepCoverDisable(gs, prev)
    if not prev then
        gs.save("screensaver_type", "disable")
        return
    end
    for _, k in ipairs(SLEEP_KEYS) do
        local v = prev[k] and prev[k].value
        if v == nil then gs.del(k) else gs.save(k, v) end
    end
end

----------------------------------------------------------------------------
-- Look
----------------------------------------------------------------------------

--- How to put a `src_w` x `src_h` cover into a `box_w` x `box_h` slot so every
-- tile in a row has the same shape. Covers close to the slot's shape (within
-- `tolerance`, default 0.15) are scaled to fill it and the overflow is
-- cropped evenly from both sides; anything further off (square covers, wide
-- comics pages) is scaled to fit inside instead, so nothing important is cut.
-- @treturn table `{ mode = "fill"|"fit", w, h, crop_x, crop_y }`: the scaled
-- size, and where the slot starts inside it when filling.
function Core.coverPlacement(src_w, src_h, box_w, box_h, tolerance)
    tolerance = tolerance or 0.15
    src_w, src_h = math.max(1, src_w), math.max(1, src_h)
    box_w, box_h = math.max(1, box_w), math.max(1, box_h)
    local src_ratio, box_ratio = src_w / src_h, box_w / box_h
    if math.abs(src_ratio - box_ratio) / box_ratio <= tolerance then
        local scale = math.max(box_w / src_w, box_h / src_h)
        local w = math.max(box_w, math.floor(src_w * scale + 0.5))
        local h = math.max(box_h, math.floor(src_h * scale + 0.5))
        return { mode = "fill", w = w, h = h,
            crop_x = math.floor((w - box_w) / 2), crop_y = math.floor((h - box_h) / 2) }
    end
    local scale = math.min(box_w / src_w, box_h / src_h)
    return { mode = "fit", w = math.max(1, math.floor(src_w * scale + 0.5)),
        h = math.max(1, math.floor(src_h * scale + 0.5)), crop_x = 0, crop_y = 0 }
end

--- Width of the filled part of a progress bar `w` wide for `fraction`
-- (clamped to 0..1). A started book always shows at least `min_w` pixels so
-- 1 % does not look like unread.
function Core.barFill(w, fraction, min_w)
    fraction = tonumber(fraction) or 0
    if fraction <= 0 then return 0 end
    if fraction >= 1 then return w end
    return math.min(w, math.max(min_w or 0, math.floor(w * fraction + 0.5)))
end

--- "Rounded keyboard in search": on unless turned off.
function Core.roundedKeyboard(settings)
    return not (settings and settings.rounded_keyboard == false)
end

--- Clock beside the search bar: on unless turned off.
function Core.showClock(settings)
    return not (settings and settings.show_clock == false)
end

--- Battery percentage beside the search bar: on unless turned off.
function Core.showBattery(settings)
    return not (settings and settings.show_battery == false)
end

--- "Use KOReader's keyboard": off unless turned on, so the Library keyboard stays.
function Core.useKoreaderKeyboard(settings)
    return settings ~= nil and settings.use_koreader_keyboard == true
end

--- "12:34  ·  87%", or just the part that is turned on. Nil when both are missing.
function Core.statusLabel(clock_text, battery_text)
    local clock = (type(clock_text) == "string" and clock_text ~= "") and clock_text or nil
    local battery = (type(battery_text) == "string" and battery_text ~= "") and battery_text or nil
    if clock and battery then return clock .. "  ·  " .. battery end
    return clock or battery
end

--- "87%" for a capacity in 0..100. Anything else (no battery, a bad reading) is nil.
function Core.batteryLabel(capacity)
    if type(capacity) ~= "number" or capacity ~= capacity then return nil end
    local n = math.floor(capacity + 0.5)
    if n < 0 or n > 100 then return nil end
    return string.format("%d%%", n)
end

--- Seconds until the next minute, so the clock can refresh once then and not before.
-- At least 1, at most 60.
function Core.nextMinuteDelay(now)
    now = math.floor(tonumber(now) or 0)
    local delay = 60 - (now % 60)
    if delay < 1 then return 60 end
    return delay
end

--- Footer chrome on the left: the menu only. The current-book cover in
-- the middle opens the same book the old Resume button did (#4).
function Core.footerChrome(_has_book)
    return {
        { id = "menu", icon = "appbar.menu", enabled = true },
    }
end


----------------------------------------------------------------------------
-- Per-view memory: layout, sort and filter for each shelf
----------------------------------------------------------------------------
-- A "view" is a place in the Library: the Books tab, the Collections /
-- Authors / Series lists, or one collection, author or series. The Books tab
-- holds the defaults (settings.view, settings.sort, as before); every other
-- place keeps its own layout, sort and filter once you change them there,
-- in settings.view_memory[key] = { view =, sort =, filter = }.

Core.MEMORY_FIELDS = { "view", "sort", "filter" }
Core.DEFAULT_PREFS = { view = "grid", sort = "recent", filter = "all" }
Core.VIEW_MEMORY_MAX = 300 -- oldest entries are dropped past this

--- "Remember layout for each shelf": on unless turned off.
function Core.rememberViews(settings)
    return not (settings and settings.remember_views == false)
end

--- The memory key for a place: "books", "tab:authors", "series:Oz", ...
function Core.viewKey(tab, group)
    if group then return (group.kind or tab or "group") .. ":" .. tostring(group.name) end
    if not tab or tab == "books" then return "books" end
    return "tab:" .. tab
end

local function validPref(field, v)
    if v == nil then return nil end
    if field == "view" then return Core.viewMode(v) == v and v or nil end
    if field == "sort" then
        for _, m in ipairs(Core.SORTS) do if m == v then return v end end
        return nil
    end
    if field == "filter" then
        for _, f in ipairs(Core.FILTERS) do if f == v then return v end end
        return nil
    end
end

--- The defaults every place starts from (what the Books tab shows).
function Core.defaultPrefs(settings)
    local mem = settings.view_memory and settings.view_memory.books or {}
    return {
        view = validPref("view", settings.view) or Core.DEFAULT_PREFS.view,
        sort = validPref("sort", settings.sort) or Core.DEFAULT_PREFS.sort,
        filter = validPref("filter", mem.filter) or Core.DEFAULT_PREFS.filter,
    }
end

-- Places that start with another layout than the Books tab's (until changed
-- there): Authors is a text list, A-Z.
Core.PLACE_DEFAULTS = { ["tab:authors"] = { view = "list" } }

--- Layout, sort and filter for `key`, and whether anything is remembered
-- for it (other than the defaults). With the memory turned off this is nil:
-- the Library keeps whatever is showing, as before.
function Core.viewPrefs(settings, key)
    if not Core.rememberViews(settings) then return nil, false end
    local prefs = Core.defaultPrefs(settings)
    if key == "books" then
        local d = Core.DEFAULT_PREFS
        return prefs, prefs.view ~= d.view or prefs.sort ~= d.sort or prefs.filter ~= d.filter
    end
    for f, v in pairs(Core.PLACE_DEFAULTS[key] or {}) do prefs[f] = v end
    local entry = settings.view_memory and settings.view_memory[key]
    local remembered = false
    if type(entry) == "table" then
        for _, f in ipairs(Core.MEMORY_FIELDS) do
            local v = validPref(f, entry[f])
            if v then prefs[f] = v; remembered = true end
        end
    end
    return prefs, remembered
end

--- Remember `field` = `value` for `key`. The Books tab writes the defaults.
-- Returns true when something changed (the caller saves the settings).
function Core.rememberViewPref(settings, key, field, value, now)
    value = validPref(field, value)
    if not value then return false end
    if key == "books" and field ~= "filter" then
        if settings[field] == value then return false end
        settings[field] = value
        return true
    end
    if not Core.rememberViews(settings) then return false end
    settings.view_memory = settings.view_memory or {}
    local entry = settings.view_memory[key]
    if type(entry) ~= "table" then entry = {}; settings.view_memory[key] = entry end
    if entry[field] == value then return false end
    entry[field] = value
    entry.t = now or os.time()
    Core.pruneViewMemory(settings.view_memory, Core.VIEW_MEMORY_MAX)
    return true
end

--- Drop the oldest entries past `max` (the Books tab's entry is kept).
function Core.pruneViewMemory(memory, max)
    local keys = {}
    for k, e in pairs(memory) do
        if k ~= "books" then keys[#keys + 1] = { k = k, t = type(e) == "table" and e.t or 0 } end
    end
    if #keys <= max then return 0 end
    table.sort(keys, function(a, b)
        if a.t ~= b.t then return a.t > b.t end
        return a.k < b.k
    end)
    local dropped = 0
    for i = max + 1, #keys do memory[keys[i].k] = nil; dropped = dropped + 1 end
    return dropped
end

--- Forget what `key` remembers. For the Books tab this puts the defaults
-- back to grid, Recent, All.
function Core.resetViewPrefs(settings, key)
    if key == "books" then
        settings.view, settings.sort = Core.DEFAULT_PREFS.view, Core.DEFAULT_PREFS.sort
        if settings.view_memory then settings.view_memory.books = nil end
        return
    end
    if settings.view_memory then settings.view_memory[key] = nil end
end

--- Forget every place (the Books tab's defaults are kept).
function Core.resetAllViewPrefs(settings)
    local books = settings.view_memory and settings.view_memory.books
    settings.view_memory = books and { books = books } or {}
end

--- Number of places with their own settings.
function Core.countViewMemory(settings)
    local n = 0
    for k in pairs(settings.view_memory or {}) do if k ~= "books" then n = n + 1 end end
    return n
end


----------------------------------------------------------------------------
-- Controls panel (librarycontrols.lua): the pure parts — where it opens,
-- which toggles it shows, slider maths and the layout.
----------------------------------------------------------------------------

--- The region a downward swipe must start in: the right half of the top
-- eighth of the screen. KOReader's DTAP_ZONE_TOP_RIGHT is only the right
-- eighth (on a 1264×1680 Colorsoft: 158×210 px), which sits under the
-- raised bezel and overlaps the Series tab (and the top of the A–Z strip
-- when filter chips are hidden). The right half (632×210 px there) is
-- large enough to start without clipping the bezel corner.
Core.CONTROLS_ZONE_LEFT = 1 / 2    -- fraction of width
Core.CONTROLS_ZONE_HEIGHT = 1 / 8  -- fraction of height

function Core.inControlsCorner(x, y, w, h)
    x, y, w, h = tonumber(x), tonumber(y), tonumber(w), tonumber(h)
    if not (x and y and w and h) or w <= 0 or h <= 0 then return false end
    return x >= w * Core.CONTROLS_ZONE_LEFT and y <= h * Core.CONTROLS_ZONE_HEIGHT
end

--- Which edge of the screen `x` sits on, if it is inside one of the outer
-- eighths (the strips LiveLight's brightness/warmth slides use): "left",
-- "right", or nil. `w` is the screen width. On a 1264 px Colorsoft each
-- strip is 158 px wide.
--- A rectangle GestureRange can ask `:contains` on. Never nil. A missing
-- or plain box becomes an empty one that matches nothing, so a scrub
-- cannot crash with "attempt to call method 'contains' (a nil value)".
function Core.gestureRect(rect)
    local x = type(rect) == "table" and tonumber(rect.x) or 0
    local y = type(rect) == "table" and tonumber(rect.y) or 0
    local w = type(rect) == "table" and tonumber(rect.w) or 0
    local h = type(rect) == "table" and tonumber(rect.h) or 0
    x, y = x or 0, y or 0
    w, h = w or 0, h or 0
    if w < 0 then w = 0 end
    if h < 0 then h = 0 end
    if type(rect) == "table" and type(rect.contains) == "function"
        and rect.x == x and rect.y == y and rect.w == w and rect.h == h then
        return rect
    end
    local g = { x = x, y = y, w = w, h = h }
    function g:contains(p)
        if self.w <= 0 or self.h <= 0 then return false end
        if type(p) ~= "table" or not p.x or not p.y then return false end
        local pw, ph = tonumber(p.w) or 0, tonumber(p.h) or 0
        return self.x <= p.x and self.y <= p.y
            and self.x + self.w >= p.x + pw
            and self.y + self.h >= p.y + ph
    end
    return g
end

function Core.edgeStrip(x, w)
    x, w = tonumber(x), tonumber(w)
    if not (x and w) or w <= 0 then return nil end
    if x < w / 8 then return "left" end
    if x >= w * 7 / 8 then return "right" end
    return nil
end

--- Built-in left-edge brightness slide. Off unless the reader turned it
-- on. Nil and false are off, including a settings table saved before
-- this key existed. Migration does not turn it on.
function Core.edgeBrightness(settings)
    return type(settings) == "table" and settings.edge_brightness == true
end

--- Brightness for a finger that started at `start_y` on the left edge and
-- is now at `y`. Up (smaller y) raises the level. The whole range takes
-- 70% of the screen height, the same travel LiveLight uses. One step of
-- the Controls slider is one integer of this result.
function Core.edgeLightLevel(start_y, y, screen_h, start_level, min_level, max_level)
    start_y = tonumber(start_y) or 0
    y = tonumber(y) or start_y
    screen_h = tonumber(screen_h) or 0
    start_level = math.floor(tonumber(start_level) or 0)
    min_level = math.floor(tonumber(min_level) or 0)
    max_level = math.floor(tonumber(max_level) or start_level)
    if max_level < min_level then max_level = min_level end
    if screen_h < 1 then return start_level end
    local travel = screen_h * 0.7
    local span = max_level - min_level
    if travel < 1 or span < 1 then return start_level end
    local level = math.floor(start_level + (start_y - y) * span / travel + 0.5)
    if level < min_level then level = min_level end
    if level > max_level then level = max_level end
    return level
end

--- Bottom-left corner: KOReader's DTAP_ZONE_BOTTOM_LEFT, the outer eighth
-- of the width and of the height. Hold, double-tap and the left-edge
-- slide live here. The footer's menu button sits inside it; a tap on
-- that button still opens the menu.
function Core.inBottomLeftCorner(x, y, w, h)
    x, y, w, h = tonumber(x), tonumber(y), tonumber(w), tonumber(h)
    if not (x and y and w and h) or w <= 0 or h <= 0 then return false end
    return x < w / 8 and y >= h * 7 / 8
end

--- Pixel rectangle { x, y, w, h } of that zone on a screen of `w` × `h`.
function Core.controlsZonePx(w, h)
    w, h = tonumber(w) or 0, tonumber(h) or 0
    if w <= 0 or h <= 0 then return { x = 0, y = 0, w = 0, h = 0 } end
    local x = w * Core.CONTROLS_ZONE_LEFT
    local zh = h * Core.CONTROLS_ZONE_HEIGHT
    return { x = x, y = 0, w = w - x, h = zh }
end

--- A pull that is downward, including a slightly diagonal one.
-- KOReader classifies a swipe as southeast/southwest when it is between
-- about 30° and 60° from the horizontal; only "south" was accepted before.
function Core.isControlsSwipe(direction)
    return direction == "south" or direction == "southeast" or direction == "southwest"
end

--- True when a "tap" that started in the Controls zone was really a
-- downward flick. KOReader reports short moves as taps, which would
-- otherwise hit the Series tab, search, or an A–Z letter under the finger.
function Core.controlsTapIsSwipe(down, up, w, h, tol)
    local start = down or up
    if not (start and Core.inControlsCorner(start.x, start.y, w, h)) then
        return false
    end
    return Core.isControlsSwipe(Core.shortSwipe(down or up, up or down, tol))
end

-- Row 1 is the screen (Light, Night, Refresh), row 2 the device (Wi-Fi, Rotate, Cover sleep).
Core.CONTROL_TOGGLES = { "light", "night", "refresh", "wifi", "rotate", "cover_sleep", "exit" }

--- The toggles this device can use, in panel order. `caps[id]` is true when
-- the device supports it (light: has a front light; refresh: e-ink screen).
function Core.controlsToggles(caps)
    local out = {}
    for _, id in ipairs(Core.CONTROL_TOGGLES) do
        if caps and caps[id] then out[#out + 1] = id end
    end
    return out
end

--- The value under `x` on a slider track, rounded to a whole step.
function Core.sliderValue(x, track_x, track_w, min, max)
    if track_w <= 0 or max <= min then return min end
    local f = (x - track_x) / track_w
    if f < 0 then f = 0 elseif f > 1 then f = 1 end
    return math.floor(min + f * (max - min) + 0.5)
end

--- How far along the track `v` is, 0..1.
function Core.sliderFraction(v, min, max)
    if max <= min then return 0 end
    local f = (v - min) / (max - min)
    if f < 0 then return 0 elseif f > 1 then return 1 end
    return f
end

--- Where everything goes, for a screen of w x h with `n_sliders` sliders and
-- `n_toggles` round toggles (3 per row). Sizes follow the 1264 px wide
-- Colorsoft and scale with the short side. All rects are { x, y, w, h };
-- circles are { cx, cy, r }.
function Core.controlsLayout(w, h, n_sliders, n_toggles)
    local u = math.min(w, h) / 1264
    local function px(v) return math.floor(v * u + 0.5) end
    local L = {}
    local margin, pad, r = px(20), px(52), px(40)
    local pw = math.min(w - 2 * margin, px(920))
    local x = w - margin - pw
    local left, right = x + pad, x + pw - pad
    L.u, L.radius, L.left, L.right = u, r, left, right
    L.header_y = px(36)
    local y = L.header_y + px(96)
    L.sliders = {}
    for i = 1, n_sliders do
        local s = { label_y = y }
        local cy = y + px(132)
        local br = px(38)
        s.minus = { cx = left + br, cy = cy, r = br }
        s.plus = { cx = right - br, cy = cy, r = br }
        local tx = left + 2 * br + px(34)
        s.track = { x = tx, y = cy - px(11), w = (right - left) - 4 * br - px(68), h = px(22) }
        s.knob_r = px(34)
        -- the whole row takes taps and drags, not just the thin track
        s.hit = { x = left, y = y, w = right - left, h = cy + px(50) - y }
        L.sliders[i] = s
        y = cy + px(74)
    end
    if n_sliders > 0 then
        L.divider_y = y
        y = y + px(44)
    end
    L.toggles = {}
    local cw = (right - left) / 3
    local cr = px(74)
    local row_h = px(290)
    local rows = math.ceil(n_toggles / 3)
    for i = 1, n_toggles do
        local row, col = math.floor((i - 1) / 3), (i - 1) % 3
        local in_row = math.min(3, n_toggles - row * 3)
        -- centre a short last row
        local offset = (3 - in_row) * cw / 2
        L.toggles[i] = {
            cx = math.floor(left + offset + cw * col + cw / 2),
            cy = y + cr + row * row_h,
            r = cr,
            label_y = y + cr + row * row_h + cr + px(18),
            sub_y = y + cr + row * row_h + cr + px(66),
        }
    end
    y = y + rows * row_h
    L.handle = { x = x + math.floor(pw / 2) - px(60), y = y + px(4), w = px(120), h = px(12) }
    y = y + px(40)
    -- the panel hangs from the top edge: its top corners are off screen
    L.panel = { x = x, y = -r, w = pw, h = y + r }
    L.bottom = y
    return L
end

--- Which part of the layout a point hits: "slider", i / "minus", i /
-- "plus", i / "toggle", i / "panel" / nil (outside: close).
function Core.controlsHit(L, x, y)
    local function inCircle(c) return (x - c.cx) ^ 2 + (y - c.cy) ^ 2 <= (c.r * 1.25) ^ 2 end
    local function inRect(r) return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end
    for i, s in ipairs(L.sliders) do
        if inCircle(s.minus) then return "minus", i end
        if inCircle(s.plus) then return "plus", i end
        if inRect(s.hit) then return "slider", i end
    end
    for i, t in ipairs(L.toggles) do
        if inCircle(t) or (math.abs(x - t.cx) <= t.r * 1.3 and y >= t.cy and y <= t.sub_y + t.r * 0.5) then
            return "toggle", i
        end
    end
    local p = L.panel
    if x >= p.x and x < p.x + p.w and y < p.y + p.h then return "panel" end
    return nil
end

----------------------------------------------------------------------------
-- Book details card (read-only; description is loaded when the card opens)
----------------------------------------------------------------------------

--- Move `id` to sit immediately after `after` (appended when `after` is
-- missing). Idempotent.
function Core.placeAfter(list, id, after)
    for i = #list, 1, -1 do
        if list[i] == id then table.remove(list, i) end
    end
    local at = #list + 1
    for i, v in ipairs(list) do
        if v == after then at = i + 1; break end
    end
    table.insert(list, at, id)
    return list
end

--- Long-press on a library tile. A book opens the details card; a shelf
-- (collection, author, series, genre) does not. A normal tap is separate.
function Core.longPressAction(tile)
    if type(tile) ~= "table" then return nil end
    if tile.group and not tile.book then return nil end
    local book = tile.book
    if type(book) ~= "table" or type(book.path) ~= "string" or book.path == "" then
        return nil
    end
    return "details"
end

--- "open" when the book is unread, "continue" once it has been started
-- (reading, on hold, or finished).
function Core.detailsOpenAction(book)
    if type(book) == "table" and book.status and book.status ~= "new" then
        return "continue"
    end
    return "open"
end

--- "mark_unread" when the book is finished, otherwise "mark_finished".
function Core.detailsStatusAction(book)
    if type(book) == "table" and book.status == "complete" then
        return "mark_unread"
    end
    return "mark_finished"
end

--- The primary button only dismisses the card when this book is already
-- open in the reader. Otherwise it opens the book.
function Core.detailsPrimaryDismisses(already_open)
    return already_open and true or false
end

--- How the card is shown. `"ui"` with no region is a full-screen update.
-- A bare show enqueues nothing, so a refresh already queued for a smaller
-- strip (the reader menu) is the only one that reaches the screen: the
-- card is painted, and only its top is visible.
function Core.detailsShowMode()
    return "ui"
end

--- Keys that close the card: Back, plus Menu (or Left on a few-key device).
function Core.detailsCloseKeys(back_keys, few_keys)
    local keys = {}
    if type(back_keys) == "table" then
        for _, k in ipairs(back_keys) do
            if type(k) == "string" and k ~= "" then keys[#keys + 1] = k end
        end
    end
    if #keys == 0 then keys[1] = "Back" end
    local extra = few_keys and "Left" or "Menu"
    local have = false
    for _, k in ipairs(keys) do if k == extra then have = true break end end
    if not have then keys[#keys + 1] = extra end
    return keys
end

--- A tap outside the card's frame dismisses it. Inside the frame it does not
-- (buttons and links handle themselves).
function Core.detailsTapOutside(x, y, frame)
    if type(x) ~= "number" or type(y) ~= "number" or type(frame) ~= "table" then
        return false
    end
    local fx, fy = tonumber(frame.x) or 0, tonumber(frame.y) or 0
    local fw, fh = tonumber(frame.w) or 0, tonumber(frame.h) or 0
    return x < fx or y < fy or x >= fx + fw or y >= fy + fh
end

--- The rectangle a search-results refresh may push to the screen while the
-- keyboard is up: the list under the header, stopping at the keyboard.
-- Extending through the keyboard makes one near-fullscreen update, which is
-- what flashes a full-screen card through the keys on every keystroke.
function Core.searchRefreshRegion(screen_w, screen_h, body_y, keyboard_h)
    local w = math.floor(tonumber(screen_w) or 0)
    local sh = math.floor(tonumber(screen_h) or 0)
    local y = math.floor(tonumber(body_y) or 0)
    local kb = math.floor(tonumber(keyboard_h) or 0)
    if w < 1 then w = 1 end
    if sh < 1 then sh = 1 end
    if y < 0 then y = 0 end
    if y > sh - 1 then y = sh - 1 end
    if kb < 0 then kb = 0 end
    if kb > sh - y - 1 then kb = sh - y - 1 end
    local h = sh - y - kb
    if h < 1 then h = 1 end
    return { x = 0, y = y, w = w, h = h }
end

--- Author names to show, each one tappable on its own.
function Core.authorNames(book)
    if type(book) ~= "table" then return {} end
    local authors = book.authors
    if type(authors) == "string" then return Core.splitAuthors(authors) end
    if type(authors) ~= "table" then return {} end
    local out = {}
    for _, name in ipairs(authors) do
        if type(name) == "string" and name ~= "" then out[#out + 1] = name end
    end
    return out
end

--- Which of `names` get a tappable link on the details card: a name only
-- links when its shelf in `groups` holds 2+ books, so a tap never opens a
-- list of just this book. Names are found the way a tap finds them
-- (`Core.shelfMatch`). With no groups known yet (index not built), every
-- name stays tappable.
function Core.shelfLinks(names, groups, lower_fn)
    local out = {}
    if type(names) ~= "table" then return out end
    for i, name in ipairs(names) do
        if type(groups) ~= "table" then
            out[i] = true
        else
            local g = Core.shelfMatch(name, groups, lower_fn)
            out[i] = g ~= nil and type(g.books) == "table" and #g.books >= 2
        end
    end
    return out
end

--- Author or series shelves the way the Authors / Series tabs build them.
-- Nil when no books are known yet.
function Core.tabShelves(books, grouping, collate)
    if type(books) ~= "table" or #books == 0 then return nil end
    local groups = {}
    for _, g in ipairs(Core.group(books, grouping, collate)) do
        if g.key ~= Core.UNKNOWN then groups[#groups + 1] = { name = g.key, books = g.books } end
    end
    return groups
end

--- Author links on the details card: counted like the Authors tab.
function Core.authorLinks(names, books, collate, lower_fn)
    return Core.shelfLinks(names, Core.tabShelves(books, "author", collate), lower_fn)
end

--- Is the series line a link? Counted like the Series tab.
function Core.seriesLink(series, books, collate, lower_fn)
    if type(series) ~= "string" or series == "" then return false end
    return Core.shelfLinks({ series }, Core.tabShelves(books, "series", collate), lower_fn)[1]
end

--- Genre chips: counted like the Genres view (same spelling merge).
function Core.genreLinks(names, books, collate, lower_fn)
    if type(books) ~= "table" or #books == 0 then return Core.shelfLinks(names, nil) end
    return Core.shelfLinks(names, Core.genreGroups(books, collate, lower_fn), lower_fn)
end

--- "Sherlock Holmes #5", or just the series name. Nil when there is none.
function Core.seriesLine(book)
    if type(book) ~= "table" or type(book.series) ~= "string" or book.series == "" then
        return nil
    end
    local n = Core.seriesNumber(book.series_index)
    if n then return book.series .. " #" .. n end
    return book.series
end

--- Whole percent for the card: 0.37 -> 37. A finished book with no percent
-- reads as 100. Unread reads as 0.
function Core.progressPercent(book)
    if type(book) ~= "table" then return 0 end
    local p = tonumber(book.percent)
    if book.status == "complete" and (not p or p <= 0) then return 100 end
    if not p or p < 0 then return 0 end
    if p > 1 then p = 1 end
    return math.floor(p * 100 + 0.5)
end

--- A duration already computed elsewhere, as "3h 39m" / "2h" / "12m".
-- Nil when there is nothing to show (missing, zero, or under half a minute).
function Core.timeLeftText(seconds)
    seconds = tonumber(seconds)
    if not seconds or seconds < 30 then return nil end
    local minutes = math.floor(seconds / 60)
    if minutes < 1 then minutes = 1 end
    local hours = math.floor(minutes / 60)
    local rem = minutes % 60
    if hours > 0 and rem > 0 then return string.format("%dh %dm", hours, rem) end
    if hours > 0 then return string.format("%dh", hours) end
    return string.format("%dm", minutes)
end

--- Seconds of time left only when some earlier step already stored them
-- on the book or in its sidecar (`time_left`, or `stats.time_left`).
-- This does not estimate a duration from page statistics.
function Core.knownTimeLeft(book, sidecar)
    local function positive(v)
        v = tonumber(v)
        if v and v > 0 then return v end
    end
    if type(book) == "table" then
        local t = positive(book.time_left)
        if t then return t end
    end
    if type(sidecar) == "table" then
        local t = positive(sidecar.time_left)
        if t then return t end
        local stats = sidecar.stats
        if type(stats) == "table" then
            t = positive(stats.time_left)
            if t then return t end
        end
    end
    return nil
end

--- Percent, and the time-left text when `book.time_left` is already set.
function Core.progressParts(book)
    local left = nil
    if type(book) == "table" then left = Core.timeLeftText(book.time_left) end
    return Core.progressPercent(book), left
end

--- Seconds per page from numbers KOReader already stored for this book.
-- `avg_time`, or `total_read_time / total_read_pages`. Nil when neither
-- is a real measurement. There is no default speed.
function Core.readingSpeed(stats)
    if type(stats) ~= "table" then return nil end
    local avg = tonumber(stats.avg_time)
    if avg and avg > 0 then return avg end
    local total = tonumber(stats.total_read_time)
    local pages = tonumber(stats.total_read_pages)
    if total and pages and total > 0 and pages > 0 then return total / pages end
    return nil
end

--- Seconds left in an in-progress book, from that book's own stats.
-- Nil unless status is "reading", a page count and a percent are known,
-- and `stats` holds a measured speed. Never fills in a guessed pace.
function Core.estimateTimeLeft(book, stats)
    if type(book) ~= "table" or book.status ~= "reading" then return nil end
    local pages = tonumber(book.pages)
    if (not pages or pages < 1) and type(stats) == "table" then
        pages = tonumber(stats.pages)
    end
    local pct = tonumber(book.percent)
    if not pages or pages < 1 or not pct or pct <= 0 or pct >= 1 then return nil end
    local per = Core.readingSpeed(stats)
    if not per then return nil end
    local left_pages = pages * (1 - pct)
    if left_pages < 0.5 then return nil end
    return left_pages * per
end

--- "2h" for an in-progress tile, or nil. Finished and unread books stay blank.
function Core.tileTimeLeft(book)
    if type(book) ~= "table" or book.status ~= "reading" then return nil end
    return Core.timeLeftText(book.time_left)
end

--- Badge on a cover: "read" (finished in KOReader's doc settings), "new"
-- (never opened), "hold", or nil. Opening a book and leaving it on the
-- cover is not "new".
function Core.tileBadge(book)
    if type(book) ~= "table" then return nil end
    if book.doc_status == "complete" or book.status == "complete" then return "read" end
    if book.status == "abandoned" then return "hold" end
    -- A history time means it was opened, even if `opened` was left false.
    if book.opened == true or (book.last_opened and book.last_opened > 0) then return nil end
    if book.opened == false then return "new" end
    if (book.status == nil or book.status == "new") and not book.percent and not book.pages then
        return "new"
    end
    return nil
end

----------------------------------------------------------------------------
-- Want to Read: one KOReader collection, added and removed by path.
----------------------------------------------------------------------------

Core.WANT_TO_READ = "Want to Read"

function Core.wantToReadLabel(in_collection)
    if in_collection then return "Remove from Want to Read" end
    return "Add to Want to Read"
end

--- True when `path` is in `coll[name]`. Accepts the map KOReader keeps
-- (`coll[name][path] = { file = path }`) and a list of `{ file = }` items.
function Core.bookInCollection(coll, path, name)
    if type(coll) ~= "table" or type(path) ~= "string" or path == "" then return false end
    local group = coll[name]
    if type(group) ~= "table" then return false end
    if group[path] ~= nil then return true end
    for _, item in pairs(group) do
        if item == path or (type(item) == "table" and item.file == path) then return true end
    end
    return false
end

--- Set or clear `path` in `coll[name]`. Returns the membership afterwards.
function Core.setCollectionMembership(coll, path, name, want)
    if type(coll) ~= "table" or type(path) ~= "string" or path == ""
            or type(name) ~= "string" or name == "" then
        return false
    end
    local group = coll[name]
    if want then
        if type(group) ~= "table" then
            group = {}
            coll[name] = group
        end
        if group[path] == nil then group[path] = { file = path } end
        return true
    end
    if type(group) == "table" then group[path] = nil end
    return false
end

--- Flip membership. Returns true when the book is in the collection after.
function Core.toggleCollection(coll, path, name)
    name = name or Core.WANT_TO_READ
    local want = not Core.bookInCollection(coll, path, name)
    return Core.setCollectionMembership(coll, path, name, want)
end

--- "37%" or "37% · 3h 39m left". `pct` is a whole number, `left` a duration.
function Core.progressLine(pct, left)
    local text = string.format("%d%%", tonumber(pct) or 0)
    if type(left) == "string" and left ~= "" then
        return text .. " \u{00B7} " .. left .. " left"
    end
    return text
end

--- Read-only lines for the details card. Title, author and series are
-- included so a caller can show them; the card already draws those, and
-- `Core.detailLines` leaves them out. Progress includes a stored time left
-- only while the book is in progress. Missing pages or size are omitted.
-- Last read is "Never" when the book has no opened time. Nothing is guessed.
function Core.bookFacts(book, now)
    local facts = {}
    if type(book) ~= "table" then return facts end
    local function add(id, label, value)
        if type(value) ~= "string" or value == "" then return end
        facts[#facts + 1] = { id = id, label = label, value = value }
    end
    add("title", "Title", book.title or book.name)
    local authors = Core.authorNames(book)
    if #authors > 0 then add("author", "Author", table.concat(authors, ", ")) end
    add("series", "Series", Core.seriesLine(book))
    local pages = tonumber(book.pages)
    if pages and pages >= 1 then add("pages", "Pages", tostring(math.floor(pages + 0.5))) end
    local left = book.status == "reading" and Core.timeLeftText(book.time_left) or nil
    add("progress", "Progress", Core.progressLine(Core.progressPercent(book), left))
    add("last_read", "Last read", Core.shortDate(book.last_opened, now) or "Never")
    if tonumber(book.size) then add("size", "Size", Core.formatSize(tonumber(book.size))) end
    if type(book.path) == "string" and book.path ~= "" then add("path", "File", book.path) end
    return facts
end

local DETAIL_ON_HEADER = { title = true, author = true, series = true, progress = true }

--- The fact lines the card prints under the title (pages, last read, size, path).
function Core.detailLines(book, now)
    local lines = {}
    for _, fact in ipairs(Core.bookFacts(book, now)) do
        if not DETAIL_ON_HEADER[fact.id] then
            lines[#lines + 1] = fact.label .. "  " .. fact.value
        end
    end
    return lines
end

--- Toggle a 1..5 star rating: tapping the current star clears to 0.
function Core.toggleRating(current, tapped)
    local cur = math.floor(tonumber(current) or 0)
    if cur < 0 then cur = 0 elseif cur > 5 then cur = 5 end
    local tap = tonumber(tapped)
    if not tap then return cur end
    tap = math.floor(tap)
    if tap < 1 or tap > 5 then return cur end
    if tap == cur then return 0 end
    return tap
end

--- Compact metadata pills for the editorial Book Details hero:
-- format (EPUB/PDF...), page count, file size, and last read (omitting raw
-- filesystem paths from the hero area).
function Core.detailsMetaPills(book, now)
    local pills = {}
    if type(book) ~= "table" then return pills end
    local ext = type(book.ext) == "string" and book.ext or (type(book.path) == "string" and book.path:match("%.([^./]+)$"))
    if type(ext) == "string" and ext ~= "" then
        pills[#pills + 1] = ext:upper()
    end
    local pages = tonumber(book.pages)
    if pages and pages >= 1 then
        local n = math.floor(pages + 0.5)
        pills[#pills + 1] = n == 1 and "1 page" or (tostring(n) .. " pages")
    end
    if tonumber(book.size) and tonumber(book.size) > 0 then
        pills[#pills + 1] = Core.formatSize(tonumber(book.size))
    end
    local last = Core.shortDate(book.last_opened, now)
    if last then
        pills[#pills + 1] = "Last read " .. last
    elseif book.status == "new" or not book.opened then
        pills[#pills + 1] = "Unread"
    end
    return pills
end

local HTML_ENTITIES = {
    amp = "&", lt = "<", gt = ">", quot = "\"", apos = "'", nbsp = " ",
    mdash = "\u{2014}", ndash = "\u{2013}", hellip = "\u{2026}",
    rsquo = "\u{2019}", lsquo = "\u{2018}", rdquo = "\u{201D}", ldquo = "\u{201C}",
}

local function utf8char(cp)
    if not cp or cp < 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then
        return ""
    end
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
    end
    if cp < 0x10000 then
        return string.char(
            0xE0 + math.floor(cp / 4096),
            0x80 + (math.floor(cp / 64) % 64),
            0x80 + (cp % 64))
    end
    return string.char(
        0xF0 + math.floor(cp / 262144),
        0x80 + (math.floor(cp / 4096) % 64),
        0x80 + (math.floor(cp / 64) % 64),
        0x80 + (cp % 64))
end

--- Cut a `<tag ...> ... </tag>` block out, case-insensitively, newlines included.
local function stripBlock(s, tag)
    local lower = s:lower()
    local open, close = "<" .. tag, "</" .. tag
    local out, i = {}, 1
    while true do
        local a, b = lower:find(open, i, true)
        if not a then
            out[#out + 1] = s:sub(i)
            break
        end
        -- only a real tag, not "<tagline"
        local after = lower:sub(b + 1, b + 1)
        if after ~= "" and after ~= ">" and after ~= " " and after ~= "/" and after ~= "\n" and after ~= "\t" then
            out[#out + 1] = s:sub(i, b)
            i = b + 1
        else
            out[#out + 1] = s:sub(i, a - 1)
            local c = lower:find(close, b + 1, true)
            if not c then break end
            local gt = s:find(">", c + #close - 1, true)
            i = gt and (gt + 1) or (c + #close)
        end
    end
    return table.concat(out)
end

--- Plain text for a blurb. HTML tags are removed, common entities decoded,
-- and paragraphs kept as blank lines. Nil when nothing is left.
function Core.plainDescription(raw)
    if type(raw) ~= "string" then return nil end
    local s = raw:gsub("\r\n", "\n"):gsub("\r", "\n")
    local function dropComments(src)
        local out, i = {}, 1
        while true do
            local a = src:find("<!%-%-", i)
            if not a then
                out[#out + 1] = src:sub(i)
                break
            end
            out[#out + 1] = src:sub(i, a - 1)
            local b = src:find("%-%->", a + 4)
            if not b then break end
            i = b + 3
        end
        return table.concat(out)
    end
    s = dropComments(s)
    s = stripBlock(s, "script")
    s = stripBlock(s, "style")
    s = s:gsub("<[Bb][Rr][^>]*>", "\n")
    s = s:gsub("</[Pp]%s*>", "\n\n")
    s = s:gsub("</[Dd][Ii][Vv]%s*>", "\n")
    s = s:gsub("</[Hh][1-6]%s*>", "\n\n")
    s = s:gsub("</[Ll][Ii]%s*>", "\n")
    s = s:gsub("</[Tt][Rr]%s*>", "\n")
    s = s:gsub("<[^>]+>", "")
    s = s:gsub("&#[Xx](%x+);", function(hex)
        return utf8char(tonumber(hex, 16))
    end)
    s = s:gsub("&#(%d+);", function(n)
        return utf8char(tonumber(n))
    end)
    s = s:gsub("&(%a+);", function(name)
        return HTML_ENTITIES[name] or HTML_ENTITIES[name:lower()] or ("&" .. name .. ";")
    end)
    local lines, blank = {}, 0
    local out = {}
    for line in (s .. "\n"):gmatch("(.-)\n") do
        line = trim(line:gsub("%s+", " "))
        lines[#lines + 1] = line
    end
    for _, line in ipairs(lines) do
        if line == "" then
            blank = blank + 1
            if blank == 1 and #out > 0 then out[#out + 1] = "" end
        else
            blank = 0
            out[#out + 1] = line
        end
    end
    while out[#out] == "" do out[#out] = nil end
    if #out == 0 then return nil end
    return table.concat(out, "\n")
end

--- First non-empty plain description in `list` (already in source order).
function Core.firstDescription(list)
    if type(list) ~= "table" then return nil end
    for i = 1, #list do
        local plain = Core.plainDescription(list[i])
        if plain then return plain end
    end
    return nil
end

--- Calibre / doc-settings text first; the book file's own text only fills
-- a gap. Neither is stored on the library index.
function Core.descriptionFrom(candidates, file_text)
    return Core.firstDescription(candidates) or Core.firstDescription({ file_text })
end

--- `{ [absolute path] = comments }`. Comments stay out of `calibreIndex`
-- so the grid's cache never carries blurbs.
function Core.calibreComments(entries, base_dir)
    local map = {}
    base_dir = (base_dir or ""):gsub("/+$", "")
    if type(entries) ~= "table" then return map end
    for _, e in ipairs(entries) do
        local lpath = type(e) == "table" and plain(e.lpath)
        if type(lpath) == "string" and lpath ~= "" then
            local path = lpath:sub(1, 1) == "/" and lpath or (base_dir .. "/" .. lpath)
            local text = plain(e.comments)
            if type(text) ~= "string" or text == "" then text = plain(e.description) end
            if type(text) == "string" and text ~= "" then map[path] = text end
        end
    end
    return map
end

--- Collection display names that contain `path`.
function Core.collectionNames(path, groups)
    local names = {}
    if type(path) ~= "string" then return names end
    for _, g in ipairs(groups or {}) do
        if type(g) == "table" and type(g.name) == "string" and not g.unsorted then
            for _, b in ipairs(g.books or {}) do
                local p = type(b) == "string" and b or (type(b) == "table" and b.path)
                if p == path then
                    names[#names + 1] = g.name
                    break
                end
            end
        end
    end
    return names
end

--- The shelf whose name matches `name` (case-insensitive). Unsorted is never
-- a match. `lower` defaults to string.lower.
function Core.shelfMatch(name, groups, lower_fn)
    lower_fn = lower_fn or string.lower
    if type(name) ~= "string" or name == "" then return nil end
    local key = lower_fn(name)
    for _, g in ipairs(groups or {}) do
        if type(g) == "table" and not g.unsorted and type(g.name) == "string" and lower_fn(g.name) == key then
            return g
        end
    end
    return nil
end

--- Where the Library was when a book was opened from it, cleaned up for
-- saving: tab, open shelf (and the page/search to go back to above it),
-- page, filter, sort, layout, and the search text only when the book was
-- picked from search results. `pid` marks this KOReader run.
function Core.returnSpot(st, pid)
    if type(st) ~= "table" or type(st.tab) ~= "string" then return nil end
    local spot = { tab = st.tab, pid = pid, book = st.book }
    if type(st.group) == "table" and type(st.group.name) == "string" then
        spot.group = { kind = st.group.kind, name = st.group.name }
        spot.parent_page = tonumber(st.parent_page) or 1
        if type(st.parent_query) == "string" and st.parent_query ~= "" then spot.parent_query = st.parent_query end
    end
    spot.page = math.max(1, math.floor(tonumber(st.page) or 1))
    if type(st.query) == "string" and st.query ~= "" then spot.query = st.query end
    if type(st.filter) == "string" then spot.filter = st.filter end
    if type(st.sort) == "string" then spot.sort = st.sort end
    if type(st.view_mode) == "string" then spot.view_mode = st.view_mode end
    if type(st.widget_pages) == "table" then
        local pages = {}
        for k, v in pairs(st.widget_pages) do
            local n = tonumber(v)
            if type(k) == "string" and n and n >= 1 then pages[k] = math.floor(n) end
        end
        if next(pages) then spot.widget_pages = pages end
    end
    return spot
end

--- A saved spot is only for coming back from a book in this same run of
-- KOReader, never for a fresh start.
function Core.returnSpotUsable(spot, pid)
    return type(spot) == "table" and type(spot.tab) == "string"
        and spot.pid ~= nil and spot.pid == pid
end

--- KOReader reports a finger that moved less than its pan threshold (35 dp)
-- as a tap where the finger lifted, so a short flick across the grid used to
-- open the cover it ended on. Given where the finger went down (`down`, from
-- the "touch" gesture) and where it lifted (`up`, the tap's pos), return the
-- swipe direction when it moved `tol` or more, else nil (a real tap).
function Core.shortSwipe(down, up, tol)
    if type(down) ~= "table" or type(up) ~= "table" then return nil end
    if not (down.x and down.y and up.x and up.y) then return nil end
    local dx, dy = up.x - down.x, up.y - down.y
    if math.max(math.abs(dx), math.abs(dy)) < (tol or 0) then return nil end
    if math.abs(dx) >= math.abs(dy) then return dx < 0 and "west" or "east" end
    return dy < 0 and "north" or "south"
end

--- A tap this soon (ms) after a page turn is the end of the swipe, not a pick.
Core.TAP_AFTER_TURN_MS = 300
function Core.tapTooSoon(now_ms, turned_ms, guard_ms)
    if not now_ms or not turned_ms then return false end
    local d = now_ms - turned_ms
    return d >= 0 and d < (guard_ms or Core.TAP_AFTER_TURN_MS)
end

--- Pack item widths into rows. A single item wider than `max_w` stays on
-- its own row. Returns a list of index lists.
function Core.packRows(widths, max_w, gap)
    local rows, row, used = {}, {}, 0
    gap = gap or 0
    max_w = max_w or 0
    for i, w in ipairs(widths or {}) do
        local need = w + (#row > 0 and gap or 0)
        if #row > 0 and used + need > max_w then
            rows[#rows + 1] = row
            row, used = { i }, w
        else
            row[#row + 1] = i
            used = used + need
        end
    end
    if #row > 0 then rows[#rows + 1] = row end
    return rows
end

--- Two columns when a cover and a full description both fit. Narrow
-- screens, and landscape screens too short for that cover, use one column.
-- Sizes are the content box inside the card's margin, padding and border.
function Core.detailsLayout(w, h)
    w = math.floor(tonumber(w) or 0)
    h = math.floor(tonumber(h) or 0)
    if w < 1 then w = 1 end
    if h < 1 then h = 1 end
    local margin = math.max(8, math.floor(math.min(w, h) * 0.015))
    local pad = math.max(8, margin)
    local gap = math.max(8, math.floor(margin * 0.8))
    local border = 2
    local inner_w = w - 2 * margin - 2 * pad - 2 * border
    local inner_h = h - 2 * margin - 2 * pad - 2 * border
    if inner_w < 1 then inner_w = 1 end
    if inner_h < 1 then inner_h = 1 end
    local button_h = math.min(64, math.max(44, math.floor(h * 0.055)))
    local body_h = inner_h - button_h - gap
    if body_h < 1 then body_h = 1 end

    local min_cover_w, min_text_w, min_cover_h = 160, 300, 200
    local cover_w = math.floor(inner_w * 0.34)
    local text_w = inner_w - cover_w - gap
    local cover_h = math.floor(cover_w * 3 / 2)
    local max_cover_h = math.floor(body_h * 0.72)
    if max_cover_h < 1 then max_cover_h = 1 end
    if cover_h > max_cover_h then
        cover_h = max_cover_h
        cover_w = math.floor(cover_h * 2 / 3)
        text_w = inner_w - cover_w - gap
    end
    local columns = 1
    if inner_w >= 880 and cover_w >= min_cover_w and text_w >= min_text_w
            and cover_h >= min_cover_h and body_h >= cover_h + button_h then
        columns = 2
    end
    if columns == 1 then
        cover_h = math.max(1, math.floor(body_h * 0.34))
        cover_w = math.floor(cover_h * 2 / 3)
        local max_w = math.max(1, math.floor(inner_w * 0.46))
        if cover_w > max_w then
            cover_w = max_w
            cover_h = math.floor(cover_w * 3 / 2)
        end
        if cover_w < 1 then cover_w = 1 end
        if cover_w > inner_w then cover_w = inner_w end
        text_w = inner_w
    end
    return {
        columns = columns,
        margin = margin,
        pad = pad,
        gap = gap,
        border = border,
        button_h = button_h,
        cover_w = cover_w,
        cover_h = cover_h,
        text_w = text_w,
        body_h = body_h,
        inner_w = inner_w,
        inner_h = inner_h,
    }
end

--- Which way a swipe turns the Library list, or nil when it does not.
-- Left (west) is the next page; right (east) is the previous. Up and down
-- are not page turns. The details card's description keeps its own rule
-- (`descriptionPageTurn`).
function Core.libraryPageTurn(direction)
    if direction == "west" then return 1 end
    if direction == "east" then return -1 end
    return nil
end

--- Which way a tap or swipe turns the description, or nil when it does not.
-- North / the right half go forward; south / the left half go back.
-- `area` is `{ x, y, w, h }` in screen coordinates.
function Core.descriptionPageTurn(gesture, area)
    if type(gesture) ~= "table" or type(area) ~= "table" then return nil end
    local ax, ay = area.x or 0, area.y or 0
    local aw, ah = area.w or 0, area.h or 0
    local x, y = gesture.x, gesture.y
    if x == nil or y == nil then return nil end
    if x < ax or y < ay or x >= ax + aw or y >= ay + ah then return nil end
    if gesture.kind == "swipe" then
        if gesture.direction == "north" then return 1 end
        if gesture.direction == "south" then return -1 end
        return nil
    end
    if gesture.kind == "tap" then
        if x >= ax + aw / 2 then return 1 end
        return -1
    end
    return nil
end

--- Clamp a page turn. One page stays put. `dir` is 1 or -1.
function Core.turnPage(page, pages, dir)
    page = tonumber(page) or 1
    pages = tonumber(pages) or 1
    if pages < 1 then pages = 1 end
    if page < 1 then page = 1 end
    if page > pages then page = pages end
    dir = tonumber(dir) or 0
    if pages <= 1 or dir == 0 then return page end
    local n = page + dir
    if n < 1 then return 1 end
    if n > pages then return pages end
    return n
end


----------------------------------------------------------------------------
-- A–Z scrubber and the footer's page controls
----------------------------------------------------------------------------

-- 10 mm, and at least 120 px once the screen is around 300 dpi (a Kindle
-- Colorsoft). Lower densities keep the same physical size.
function Core.pageHitPx(dpi)
    dpi = tonumber(dpi)
    if not dpi or dpi ~= dpi or dpi < 1 then dpi = 167 end
    local px = math.floor(10 * dpi / 25.4 + 0.5)
    if dpi >= 290 then px = math.max(px, 120) end
    if px < 1 then px = 1 end
    return px
end

--- Visible A–Z column the grid gives up. About 4.2 mm, at least 44 px at
-- 300 dpi: a hairline and a bold letter, with the letter close to the
-- divider. The hit target is wider than this and is not reserved.
function Core.scrubberColumnWidth(dpi)
    dpi = tonumber(dpi)
    if not dpi or dpi ~= dpi or dpi < 1 then dpi = 167 end
    local px = math.floor(4.2 * dpi / 25.4 + 0.5)
    if dpi >= 290 then px = math.max(px, 44) end
    if px < 28 then px = 28 end
    return px
end

--- How far the letter hit reaches left of the divider, into the gutter
-- only. About 2 mm. A cover under that overlap still gets the tap.
function Core.scrubberGutterHit(dpi)
    dpi = tonumber(dpi)
    if not dpi or dpi ~= dpi or dpi < 1 then dpi = 167 end
    local px = math.floor(2.0 * dpi / 25.4 + 0.5)
    if dpi >= 290 then px = math.max(px, 20) end
    if px < 8 then px = 8 end
    return px
end

--- Reserved width of the A–Z strip: the visible column, not the hit area.
function Core.scrubberWidth(dpi)
    return Core.scrubberColumnWidth(dpi)
end

--- Smallest slot that still holds a bold letter. A full-height shelf fits
-- every letter above this; a shelf shortened by Continue reading does not.
-- This is a paint threshold for the strip. It does not change how tall
-- the shelf is: the shelf height comes from the screen minus the header,
-- tabs, filters and footer (#14).
function Core.scrubberMinSlot(dpi)
    dpi = tonumber(dpi)
    if not dpi or dpi ~= dpi or dpi < 1 then dpi = 167 end
    return math.max(22, math.floor(3.2 * dpi / 25.4 + 0.5))
end

--- Grid width once `strip_w` has been reserved on the right. Always leaves
-- at least half the screen (or 1 px) for the covers.
--- Scroll a filter row that is wider than the screen (#5). `dx` is how far
-- the finger moved right since the last step. The last chip is cropped
-- when there is more past the right edge; `more_left` is the same cue
-- once the row has moved.
function Core.filterScroll(offset, content_w, view_w, dx)
    offset = math.floor(tonumber(offset) or 0)
    content_w = math.max(0, math.floor(tonumber(content_w) or 0))
    view_w = math.max(0, math.floor(tonumber(view_w) or 0))
    dx = math.floor(tonumber(dx) or 0)
    local max_off = math.max(0, content_w - view_w)
    offset = offset - dx
    if offset < 0 then offset = 0 end
    if offset > max_off then offset = max_off end
    return {
        offset = offset,
        overflow = max_off > 0,
        more_right = offset < max_off,
        more_left = offset > 0,
    }
end

--- What to paint down the single right-hand strip (#5). Every letter when
-- `height` can give each one `min_slot`. Otherwise an iOS-style index:
-- letters spread across the alphabet, with a dot between them. The finger
-- still maps onto every letter; only the paint is compacted.
function Core.scrubberMarks(letters, height, min_slot)
    letters = letters or Core.SCRUBBER_LETTERS
    local n = #letters
    height = math.floor(tonumber(height) or 0)
    min_slot = math.max(1, math.floor(tonumber(min_slot) or 1))
    if n < 1 or height < 1 then return {} end
    local capacity = math.max(1, math.floor(height / min_slot))
    if capacity >= n then
        local marks = {}
        for i, letter in ipairs(letters) do
            marks[i] = { text = letter, letter = letter }
        end
        return marks
    end
    -- k letters with a dot between each pair need 2k - 1 slots.
    local shown = math.max(1, math.floor((capacity + 1) / 2))
    if shown > n then shown = n end
    if shown == 1 then
        return { { text = letters[1], letter = letters[1] } }
    end
    local picks, used = {}, {}
    for i = 1, shown do
        local idx = math.floor((i - 1) * (n - 1) / (shown - 1) + 0.5) + 1
        if idx < 1 then idx = 1 end
        if idx > n then idx = n end
        if not used[idx] then
            used[idx] = true
            picks[#picks + 1] = idx
        end
    end
    if #picks < 2 then picks = { 1, n } end
    local marks = {}
    for i, idx in ipairs(picks) do
        if i > 1 then marks[#marks + 1] = { text = "·", dot = true } end
        marks[#marks + 1] = { text = letters[idx], letter = letters[idx] }
    end
    while #marks > capacity and #marks >= 3 do
        local drop
        for i = 2, #marks - 1 do
            if marks[i].dot then drop = i break end
        end
        if not drop then break end
        table.remove(marks, drop)
    end
    return marks
end

--- When one column cannot give every letter `min_slot`, split the alphabet
-- across the two edges of the shelf (#14). The left half is "#" through
-- the middle, the right half is the rest. Nil when one column fits, so a
-- tall shelf keeps the single right-hand strip.
function Core.scrubberSplit(letters, height, min_slot)
    letters = letters or Core.SCRUBBER_LETTERS
    local n = #letters
    height = math.floor(tonumber(height) or 0)
    min_slot = math.max(1, math.floor(tonumber(min_slot) or 1))
    if n < 2 or height < 1 then return nil end
    if height >= n * min_slot then return nil end
    local mid = math.ceil(n / 2)
    local left, right = {}, {}
    for i = 1, mid do left[#left + 1] = letters[i] end
    for i = mid + 1, n do right[#right + 1] = letters[i] end
    return left, right
end

--- "one" (always the right-hand column), "auto" (split when the column
-- is short), or "split" (always both edges). Absent is "one", the
-- v0.7.7 strip.
function Core.azLayout(settings)
    local mode = type(settings) == "table" and settings.az_layout
    if mode == "auto" or mode == "split" or mode == "one" then return mode end
    return "one"
end

Core.AZ_STYLES = { "bold", "regular", "small" }

local AZ_LETTER_SPECS = {
    bold    = { bold = true,  scale = 1.0,  floor = 16, cap = 26 },
    regular = { bold = false, scale = 0.92, floor = 14, cap = 22 },
    small   = { bold = false, scale = 0.68, floor = 11, cap = 16 },
}

--- Letter style for the A–Z strip: "bold" (default, the original look),
-- "regular" (non-bold), or "small" (smaller and non-bold).
function Core.azStyle(settings)
    local style = type(settings) == "table" and settings.az_style
    if AZ_LETTER_SPECS[style] then return style end
    return "bold"
end

--- Font weight and size bounds for an A–Z strip letter style.
function Core.azLetterSpec(style)
    return AZ_LETTER_SPECS[style] or AZ_LETTER_SPECS.bold
end

--- True only when the reader asked a letter tap to leave an expanded
-- shelf expanded. Off by default: a letter tap collapses it, as a page
-- turn does. The swipe that expands the shelf still works afterwards.
function Core.letterKeepsShelf(settings)
    return type(settings) == "table" and settings.letter_keeps_shelf == true
end

--- The two halves to paint, or nil for a single right-hand column.
function Core.azHalves(mode, letters, height, min_slot)
    if mode == "split" then
        letters = letters or Core.SCRUBBER_LETTERS
        local n = #letters
        if n < 2 then return nil end
        local mid = math.ceil(n / 2)
        local left, right = {}, {}
        for i = 1, mid do left[#left + 1] = letters[i] end
        for i = mid + 1, n do right[#right + 1] = letters[i] end
        return left, right
    end
    if mode == "auto" then return Core.scrubberSplit(letters, height, min_slot) end
    return nil
end

--- A vertical swipe that starts in a LiveLight edge (the outer eighth).
-- Taps and drags stay on the A–Z strip; this flick is the one that
-- overlaps the warmth or brightness slide.
function Core.edgeVerticalSwipe(ges, screen_w)
    if type(ges) ~= "table" then return nil end
    local dir = ges.direction
    if dir ~= "north" and dir ~= "south" then return nil end
    local x = ges.pos and tonumber(ges.pos.x)
    return Core.edgeStrip(x, screen_w)
end

function Core.gridContentWidth(width, strip_w)
    width = math.floor(tonumber(width) or 0)
    strip_w = math.floor(tonumber(strip_w) or 0)
    if width < 1 then width = 1 end
    if strip_w < 1 then return width end
    local min_grid = math.max(1, math.min(width, math.floor(width * 0.5)))
    if width - strip_w < min_grid then strip_w = width - min_grid end
    return width - strip_w
end

--- The A–Z strip: on unless turned off.
function Core.showScrubber(settings)
    return not (settings and settings.show_scrubber == false)
end

--- Where the Books / Collections / Authors / Series row sits.
-- "top" (the default, under the search bar) or "bottom" (under the footer,
-- for one-handed reach). Anything else is the top.
function Core.tabRow(v)
    if v == "bottom" then return "bottom" end
    return "top"
end

-- "#" then A–Z. Digits and symbols sort before letters, so "#" is the top slot.
Core.SCRUBBER_LETTERS = {
    "#", "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M",
    "N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z",
}

-- Accented Latin letters folded onto A–Z, so "Émile" lives under E. Both
-- cases are listed: Lua's string.lower does not touch UTF-8.
local SCRUBBER_FOLD = {
    ["à"]="a", ["á"]="a", ["â"]="a", ["ä"]="a", ["ã"]="a", ["å"]="a", ["ā"]="a", ["ă"]="a", ["ą"]="a", ["æ"]="a",
    ["À"]="a", ["Á"]="a", ["Â"]="a", ["Ä"]="a", ["Ã"]="a", ["Å"]="a", ["Ā"]="a", ["Ă"]="a", ["Ą"]="a", ["Æ"]="a",
    ["ç"]="c", ["ć"]="c", ["č"]="c", ["ĉ"]="c", ["Ç"]="c", ["Ć"]="c", ["Č"]="c", ["Ĉ"]="c",
    ["è"]="e", ["é"]="e", ["ê"]="e", ["ë"]="e", ["ē"]="e", ["ė"]="e", ["ę"]="e", ["ě"]="e",
    ["È"]="e", ["É"]="e", ["Ê"]="e", ["Ë"]="e", ["Ē"]="e", ["Ė"]="e", ["Ę"]="e", ["Ě"]="e",
    ["ì"]="i", ["í"]="i", ["î"]="i", ["ï"]="i", ["ī"]="i", ["į"]="i",
    ["Ì"]="i", ["Í"]="i", ["Î"]="i", ["Ï"]="i", ["Ī"]="i", ["Į"]="i",
    ["ñ"]="n", ["ń"]="n", ["ň"]="n", ["Ñ"]="n", ["Ń"]="n", ["Ň"]="n",
    ["ò"]="o", ["ó"]="o", ["ô"]="o", ["ö"]="o", ["õ"]="o", ["ø"]="o", ["ō"]="o", ["ő"]="o", ["œ"]="o",
    ["Ò"]="o", ["Ó"]="o", ["Ô"]="o", ["Ö"]="o", ["Õ"]="o", ["Ø"]="o", ["Ō"]="o", ["Ő"]="o", ["Œ"]="o",
    ["ù"]="u", ["ú"]="u", ["û"]="u", ["ü"]="u", ["ū"]="u", ["ů"]="u", ["ű"]="u",
    ["Ù"]="u", ["Ú"]="u", ["Û"]="u", ["Ü"]="u", ["Ū"]="u", ["Ů"]="u", ["Ű"]="u",
    ["ý"]="y", ["ÿ"]="y", ["Ý"]="y", ["Ÿ"]="y",
    ["ś"]="s", ["š"]="s", ["ş"]="s", ["ß"]="s", ["Ś"]="s", ["Š"]="s", ["Ş"]="s",
    ["ź"]="z", ["ž"]="z", ["ż"]="z", ["Ź"]="z", ["Ž"]="z", ["Ż"]="z",
    ["ł"]="l", ["Ł"]="l", ["đ"]="d", ["Đ"]="d", ["ğ"]="g", ["Ğ"]="g", ["ř"]="r", ["Ř"]="r",
}

local function utf8Char(s)
    local b = s:byte(1)
    if not b then return "" end
    local len = 1
    if b >= 0xF0 then len = 4
    elseif b >= 0xE0 then len = 3
    elseif b >= 0xC0 then len = 2
    end
    if len > #s then len = #s end
    return s:sub(1, len)
end

--- "#" or "A"–"Z" for the first character of a sort key. A leading space is
-- skipped. Digits, symbols and letters outside A–Z (after accent folding)
-- are "#".
function Core.scrubberBucket(key)
    if key == Core.UNKNOWN or type(key) ~= "string" then return "#" end
    local s = key:gsub("^%s+", "")
    if s == "" then return "#" end
    local c = utf8Char(s)
    local folded
    if #c == 1 then
        local l = c:lower()
        if l:match("^[a-z]$") then folded = l end
    else
        folded = SCRUBBER_FOLD[c]
    end
    if type(folded) == "string" and folded:match("^[a-z]$") then return folded:upper() end
    return "#"
end

--- The string the strip sorts by: title, the first author, the series name,
-- or a shelf's own name.
function Core.scrubberItemKey(item, mode)
    if type(item) ~= "table" then return "" end
    if mode == "name" then
        return type(item.name) == "string" and item.name or ""
    end
    if mode == "author" then
        local authors = item.authors
        if type(authors) == "table" then
            local a = authors[1]
            if type(a) == "string" and a ~= "" then return a end
        elseif type(authors) == "string" and authors ~= "" then
            return authors
        end
        return Core.UNKNOWN
    end
    if mode == "series" then
        if type(item.series) == "string" and item.series ~= "" then return item.series end
        return Core.UNKNOWN
    end
    if type(item.title) == "string" and item.title ~= "" then return item.title end
    if type(item.name) == "string" then return item.name end
    return ""
end

--- Which strip to show, or nil when this list should not have one.
-- Book lists use the strip only while they are already sorted by title,
-- author, author then year, or series. Author, then year uses the author
-- letter, the same as Author. Date added, Last read and Size stay hidden,
-- and this never changes `state.sort`. Inside one series the books stay in
-- reading order, so the strip stays off there too.
-- Authors, Collections and Genres are name lists. The Series list is too,
-- but only once it runs past a single page (`pages` >= 2). Omit `pages`
-- when the count is not known yet.
-- Compact · 2 columns stays page-based (no strip). A search that fits on
-- one page is too small for the strip. `state.enabled == false` forces it off.
function Core.scrubberMode(state)
    state = type(state) == "table" and state or {}
    if state.enabled == false then return nil end
    if state.view == "compact2" then return nil end
    if state.in_series then return nil end
    local one_page = type(state.pages) == "number" and state.pages < 2
    if state.searching and one_page then return nil end
    if state.kind == "groups" then
        local tab = state.tab
        if tab == "series" then
            if one_page then return nil end
            return "name"
        end
        if tab == "authors" or tab == "collections" or tab == "genres" or tab == "folders" then
            return "name"
        end
        return nil
    end
    if state.kind ~= nil and state.kind ~= "books" then return nil end
    local sort = state.sort
    if sort == "author_year" then sort = "author" end
    if sort == "title" or sort == "author" or sort == "series" then
        return sort
    end
    return nil
end

--- `size` items starting at `start` (1-based), or fewer at the end of the
-- list. Unlike Core.page, the start is explicit: a letter jump shows its
-- first matching book at the top instead of wherever the page boundary
-- falls (issue #7).
function Core.pageFrom(list, start, size)
    list = list or {}
    local n = #list
    start = math.floor(tonumber(start) or 1)
    if start < 1 then start = 1 end
    if start > n then start = n > 0 and n or 1 end
    size = math.max(0, math.floor(tonumber(size) or 0))
    local out = {}
    for i = start, math.min(n, start + size - 1) do
        out[#out + 1] = list[i]
    end
    return out
end

--- First page (1-based) whose item falls under each letter.
-- `items` is already in the order on screen. `per_page` is how many of
-- them page 1 holds; `later_per_page` (optional) is how many pages 2+
-- hold, matching Core.page. Letters with no item are absent from `page`
-- and false in `active`. `first` is the index of the first item under
-- each letter, so a jump can start the page at that book (issue #7).
function Core.scrubberIndex(items, per_page, key_fn, later_per_page)
    per_page = math.floor(tonumber(per_page) or 1)
    if per_page < 1 then per_page = 1 end
    if type(key_fn) ~= "function" then
        key_fn = function(item) return Core.scrubberItemKey(item, "title") end
    end
    local page_of, first_of = {}, {}
    if type(items) == "table" then
        for i, item in ipairs(items) do
            local letter = Core.scrubberBucket(key_fn(item))
            if page_of[letter] == nil then
                page_of[letter] = Core.pageOfIndex(i, per_page, later_per_page)
                first_of[letter] = i
            end
        end
    end
    local active = {}
    for _, letter in ipairs(Core.SCRUBBER_LETTERS) do
        active[letter] = page_of[letter] ~= nil
    end
    return { letters = Core.SCRUBBER_LETTERS, page = page_of, active = active, first = first_of }
end

--- Page to open for `letter`, or nil when that letter has nothing under it.
function Core.scrubberTargetPage(index, letter)
    if type(index) ~= "table" or type(letter) ~= "string" then return nil end
    if not (index.active and index.active[letter]) then return nil end
    local page = index.page and index.page[letter]
    if type(page) ~= "number" or page < 1 then return nil end
    return page
end

--- Index (1-based) of the first item under `letter`, or nil when that
-- letter has nothing under it.
function Core.scrubberFirstIndex(index, letter)
    if type(index) ~= "table" or type(letter) ~= "string" then return nil end
    if not (index.active and index.active[letter]) then return nil end
    local first = index.first and index.first[letter]
    if type(first) ~= "number" or first < 1 then return nil end
    return first
end

--- Which letter a finger at screen `y` is on. Slots share the strip height
-- equally. Nil when the point is outside the strip.
function Core.scrubberLetterAt(y, strip_y, strip_h, letters)
    if letters == nil then letters = Core.SCRUBBER_LETTERS end
    if type(letters) ~= "table" then return nil end
    local n = #letters
    y = tonumber(y)
    strip_y = tonumber(strip_y) or 0
    strip_h = tonumber(strip_h) or 0
    if not y or n < 1 or strip_h < 1 then return nil end
    local rel = y - strip_y
    if rel < 0 or rel >= strip_h then return nil end
    local i = math.floor(rel * n / strip_h) + 1
    if i < 1 then i = 1 end
    if i > n then i = n end
    return letters[i], i
end

--- The big letter shown while a finger is down, centered on the screen.
-- About 22 mm, at least 220 px at 300 dpi, and never most of the screen.
function Core.scrubberBubbleRect(screen_w, screen_h, dpi)
    screen_w = math.floor(tonumber(screen_w) or 0)
    screen_h = math.floor(tonumber(screen_h) or 0)
    if screen_w < 1 then screen_w = 1 end
    if screen_h < 1 then screen_h = 1 end
    dpi = tonumber(dpi)
    if not dpi or dpi ~= dpi or dpi < 1 then dpi = 300 end
    local side = math.floor(22 * dpi / 25.4 + 0.5)
    if dpi >= 290 then side = math.max(side, 220) end
    local cap = math.floor(math.min(screen_w, screen_h) * 0.42)
    if cap < 1 then cap = 1 end
    if side > cap then side = cap end
    if side < 1 then side = 1 end
    return {
        x = math.floor((screen_w - side) / 2),
        y = math.floor((screen_h - side) / 2),
        w = side,
        h = side,
    }
end

local function scrubRect(r)
    if type(r) ~= "table" then return nil end
    local w = math.floor(tonumber(r.w) or 0)
    local h = math.floor(tonumber(r.h) or 0)
    if w < 1 or h < 1 then return nil end
    return {
        x = math.floor(tonumber(r.x) or 0),
        y = math.floor(tonumber(r.y) or 0),
        w = w,
        h = h,
    }
end

local function sameRect(a, b)
    return a and b and a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h
end

--- Rectangles a drag step may push to the panel: the strip, the bubble, and
-- the previous bubble when it sat somewhere else (so the old one is erased).
-- Nothing else — not the grid, not the footer.
function Core.scrubberRefreshRegions(strip, bubble, previous)
    local out = {}
    local s = scrubRect(strip)
    if s then out[#out + 1] = s end
    local prev = scrubRect(previous)
    local bub = scrubRect(bubble)
    if prev and not sameRect(prev, bub) then out[#out + 1] = prev end
    if bub then out[#out + 1] = bub end
    return out
end

--- While the finger is down: a fast refresh of just those rectangles.
function Core.scrubberDragRefresh(strip, bubble, previous)
    return { mode = "fast", regions = Core.scrubberRefreshRegions(strip, bubble, previous) }
end

--- When the finger lifts. A page change repaints the results once ("ui",
-- the same refresh a page turn already uses). No page change clears the
-- bubble and the strip only. A full-screen flash is not requested here.
function Core.scrubberReleaseRefresh(page_changed, body, strip, bubble)
    if page_changed then
        local b = scrubRect(body)
        return { mode = "ui", regions = b and { b } or {} }
    end
    return { mode = "ui", regions = Core.scrubberRefreshRegions(strip, nil, bubble) }
end

return Core

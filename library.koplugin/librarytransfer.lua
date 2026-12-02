--[[--
"Send to Reader": a tiny LAN-only web page for dropping books onto this
device from a phone or computer on the same Wi-Fi network (issue #44).

The phone opens http://<device-ip>:<port>/<token>, picks files, and the
books land in the Library folder. The token is a per-session random path
segment: no token (or the wrong one) gets a 403, so a neighbour who finds
the port still cannot upload. The server only runs while the dialog is
open, and stops by itself after 10 minutes without a transfer.

Everything above the "KOReader glue" line is plain Lua — request routing,
the filename sanitizer, the extension check, collision naming and the
streaming multipart parser — and is covered by
spec/librarytransfer_spec.lua. The glue below it is the non-blocking
LuaSocket server, polled from UIManager, and the QR dialog.
--]]

local Transfer = {}

Transfer.FALLBACK_NAME = "book.epub" -- sanitizeFilename never returns ""
Transfer.MAX_NAME = 120              -- longest file name we will write
Transfer.IDLE_STOP_S = 600           -- auto-stop after 10 idle minutes
Transfer.CHUNK = 8192                -- parser/socket read size (low RAM)

----------------------------------------------------------------------------
-- Session token
----------------------------------------------------------------------------

-- Unambiguous alphabet (no 0/O/1/l/I): a token read off a screen or typed
-- from the URL should not invite mistakes.
local TOKEN_ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789"
Transfer.TOKEN_LENGTH = 12

--- A random token. `next_byte` (optional) returns one byte (0-255) per
-- call; the specs pass a deterministic source, the glue passes one backed
-- by math.random seeded from os.time/os.clock in startServer.
function Transfer.newToken(next_byte)
    next_byte = next_byte or function() return math.random(0, 255) end
    local out = {}
    for i = 1, Transfer.TOKEN_LENGTH do
        local b = tonumber(next_byte()) or 0
        out[i] = TOKEN_ALPHABET:sub(b % #TOKEN_ALPHABET + 1, b % #TOKEN_ALPHABET + 1)
    end
    return table.concat(out)
end

----------------------------------------------------------------------------
-- File names
----------------------------------------------------------------------------

--- Lower-cased extension of a file name (without the dot), or "".
function Transfer.extension(name)
    if type(name) ~= "string" then return "" end
    local ext = name:match("%.([^./]+)$")
    return ext and ext:lower() or ""
end

--- Make an uploaded file name safe to write inside one folder:
-- no directory part (../, /, \ all stripped), no NUL/control characters,
-- no leading/trailing dots or spaces, at most MAX_NAME characters with
-- the extension kept. Never returns "": a name with nothing usable in it
-- becomes FALLBACK_NAME.
function Transfer.sanitizeFilename(name, max_len)
    max_len = max_len or Transfer.MAX_NAME
    if type(name) ~= "string" then name = "" end
    name = name:gsub("\\", "/")
    name = name:match("([^/]*)$") or ""
    name = name:gsub("%c", "")
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    while name:sub(1, 1) == "." do name = name:sub(2) end
    while name:sub(-1) == "." do name = name:sub(1, -2) end
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then return Transfer.FALLBACK_NAME end
    if #name > max_len then
        local ext = name:match("(%.[^./]+)$")
        if ext and #ext < max_len then
            name = name:sub(1, max_len - #ext) .. ext
        else
            name = name:sub(1, max_len)
        end
        name = name:gsub("%s+$", "")
        while name:sub(-1) == "." do name = name:sub(1, -2) end
        if name == "" then return Transfer.FALLBACK_NAME end
    end
    return name
end

-- The book formats the Library lists, mirroring Core.BOOK_EXTENSIONS in
-- librarycore.lua (the glue passes the real table when it can require it;
-- this copy keeps the pure core usable and testable on its own).
Transfer.DEFAULT_EXTENSIONS = {
    epub = true, pdf = true, mobi = true, azw3 = true, azw = true, prc = true, kfx = true,
    fb2 = true, cbz = true, cbr = true, cb7 = true, djvu = true, djv = true,
    xps = true, chm = true, docx = true, rtf = true, odt = true,
}

--- True when `name` has a book extension. `allowed` is a set like
-- Core.BOOK_EXTENSIONS; nil uses DEFAULT_EXTENSIONS. A `.fb2.zip` counts,
-- like Core.isBookName; a bare `.zip` does not.
function Transfer.isAllowedName(name, allowed)
    if type(name) ~= "string" then return false end
    allowed = allowed or Transfer.DEFAULT_EXTENSIONS
    if name:lower():match("%.fb2%.zip$") then return true end
    return allowed[Transfer.extension(name)] == true
end

--- Validate an uploaded name: returns the sanitized name and 200, or
-- nil and 400 when the (sanitized) name has no book extension.
function Transfer.validateUpload(raw_name, allowed)
    local name = Transfer.sanitizeFilename(raw_name)
    if not Transfer.isAllowedName(name, allowed) then return nil, 400 end
    return name, 200
end

--- `name`, or "Title (2).epub", "Title (3).epub", ... — the first one
-- `exists(candidate)` says is free.
function Transfer.uniqueName(name, exists)
    if not exists(name) then return name end
    local stem, ext = name:match("^(.*)(%.[^./]+)$")
    if not stem then stem, ext = name, "" end
    local n = 2
    while true do
        local candidate = string.format("%s (%d)%s", stem, n, ext)
        if not exists(candidate) then return candidate end
        n = n + 1
    end
end

----------------------------------------------------------------------------
-- Request routing
----------------------------------------------------------------------------

Transfer.STATUS_TEXT = {
    [200] = "OK", [400] = "Bad Request", [403] = "Forbidden",
    [404] = "Not Found", [405] = "Method Not Allowed",
    [500] = "Internal Server Error",
}

--- Route one request: Transfer.route(method, path, token) ->
-- { status = n, action = "page"|"upload"|nil }.
-- Only /<token> (the upload page) and /<token>/upload (the POST target)
-- exist. A missing or wrong token is a 403 whatever was asked for, so the
-- port alone reveals nothing; a right token with a wrong path is a 404,
-- and a wrong method on a real path is a 405.
function Transfer.route(method, path, token)
    if type(path) ~= "string" or type(token) ~= "string" or token == "" then
        return { status = 403 }
    end
    local q = path:find("?", 1, true)
    if q then path = path:sub(1, q - 1) end
    local prefix = "/" .. token
    if path ~= prefix and path:sub(1, #prefix + 1) ~= prefix .. "/" then
        return { status = 403 }
    end
    if path == prefix or path == prefix .. "/" then
        if method == "GET" then return { status = 200, action = "page" } end
        return { status = 405 }
    end
    if path == prefix .. "/upload" then
        if method == "POST" then return { status = 200, action = "upload" } end
        return { status = 405 }
    end
    return { status = 404 }
end

--- A whole HTTP/1.1 response (we close the connection after each one).
function Transfer.httpResponse(status, body, content_type)
    body = body or ""
    return string.format(
        "HTTP/1.1 %d %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
        status, Transfer.STATUS_TEXT[status] or "?", content_type or "text/plain; charset=utf-8",
        #body, body)
end

--- The multipart boundary out of a Content-Type header, or nil.
function Transfer.boundaryOf(content_type)
    if type(content_type) ~= "string" then return nil end
    local b = content_type:match("boundary=\"([^\"]+)\"") or content_type:match("boundary=([^;%s]+)")
    if b and #b > 0 and #b <= 200 then return b end
    return nil
end

----------------------------------------------------------------------------
-- Streaming multipart/form-data parser
----------------------------------------------------------------------------
-- Chunk-fed state machine: feed() it whatever the socket gave you, in
-- whatever sizes; boundaries split across chunks are handled by always
-- holding back a terminator's worth of bytes before emitting body data.
-- File bytes go straight to the sink the caller's on_part returned, in
-- slices, so a 100 MB book never sits in memory.
--
-- callbacks = {
--   on_part(info) -> sink|nil   info = { name=, filename=, headers=, is_file= }
--                               return a function(chunk) to receive the
--                               part's bytes, or nil to discard them.
--   on_field(name, value)       for parts without a filename (collected)
--   on_part_end(info)           after each part, file or field
-- }

local Multipart = {}
Multipart.__index = Multipart

function Transfer.newMultipart(boundary, callbacks)
    return setmetatable({
        boundary = boundary,
        callbacks = callbacks or {},
        buf = "",
        state = "preamble", -- preamble | headers | body | after | done
        info = nil,
        sink = nil,
        field_chunks = nil,
        done = false,
        error = nil,
    }, Multipart)
end

local function parseHeaders(block)
    local headers = {}
    for line in (block .. "\r\n"):gmatch("(.-)\r\n") do
        local k, v = line:match("^([^:]+):%s*(.-)%s*$")
        if k then headers[k:lower()] = v end
    end
    return headers
end

local function partInfo(headers)
    local info = { headers = headers }
    local disp = headers["content-disposition"] or ""
    info.name = disp:match("name=\"([^\"]*)\"") or disp:match("name=([^;%s]+)")
    info.filename = disp:match("filename=\"([^\"]*)\"")
        or disp:match("filename=([^;%s]+)")
    info.is_file = info.filename ~= nil
    return info
end

function Multipart:emit(data)
    if data == "" then return end
    if self.sink then
        -- hand over in slices so a sink never sees one huge string
        local i = 1
        while i <= #data do
            self.sink(data:sub(i, i + Transfer.CHUNK - 1))
            i = i + Transfer.CHUNK
        end
    elseif self.field_chunks then
        self.field_chunks[#self.field_chunks + 1] = data
    end
end

function Multipart:endPart()
    local info = self.info
    if self.field_chunks and self.callbacks.on_field and info then
        self.callbacks.on_field(info.name, table.concat(self.field_chunks))
    end
    if self.callbacks.on_part_end and info then
        self.callbacks.on_part_end(info)
    end
    self.info, self.sink, self.field_chunks = nil, nil, nil
end

-- Consume as much of self.buf as the current state allows. Returns false
-- when more bytes are needed before anything can move.
function Multipart:step()
    local buf = self.buf
    if self.state == "preamble" then
        local delim = "--" .. self.boundary
        local i = buf:find(delim, 1, true)
        if not i then
            -- keep a tail that could be the start of the delimiter
            if #buf > #delim then self.buf = buf:sub(#buf - #delim + 2) end
            return false
        end
        self.buf = buf:sub(i + #delim)
        self.state = "after"
        return true
    elseif self.state == "after" then
        if #buf < 2 then return false end
        local two = buf:sub(1, 2)
        if two == "--" then
            self.buf = buf:sub(3)
            self.state, self.done = "done", true
        elseif two == "\r\n" then
            self.buf = buf:sub(3)
            self.state = "headers"
        else
            self.error = "unexpected bytes after boundary"
            self.state, self.done = "done", true
        end
        return true
    elseif self.state == "headers" then
        local i = buf:find("\r\n\r\n", 1, true)
        if not i then
            if #buf > 65536 then self.error = "part headers too large"; self.state, self.done = "done", true; return true end
            return false
        end
        local headers = parseHeaders(buf:sub(1, i - 1))
        self.buf = buf:sub(i + 4)
        self.info = partInfo(headers)
        self.sink = self.callbacks.on_part and self.callbacks.on_part(self.info) or nil
        if not self.info.is_file then self.field_chunks = {} end
        self.state = "body"
        return true
    elseif self.state == "body" then
        local term = "\r\n--" .. self.boundary
        local i = buf:find(term, 1, true)
        if not i then
            -- emit everything except a tail that could be a split terminator
            local safe = #buf - (#term - 1)
            if safe <= 0 then return false end
            self:emit(buf:sub(1, safe))
            self.buf = buf:sub(safe + 1)
            return true
        end
        self:emit(buf:sub(1, i - 1))
        self.buf = buf:sub(i + #term)
        self:endPart()
        self.state = "after"
        return true
    end
    return false
end

--- Feed one chunk. Returns false (and sets parser.error) on malformed input.
function Multipart:feed(chunk)
    if self.done then return self.error == nil end
    if chunk and chunk ~= "" then self.buf = self.buf .. chunk end
    while not self.done and self:step() do end
    return self.error == nil
end

--- True when the closing boundary has been seen and no error occurred.
function Multipart:finish()
    if not self.done then
        -- a body that ends exactly at the final boundary may need one
        -- last pass over what is already buffered
        while not self.done and self:step() do end
    end
    return self.done and self.error == nil
end

----------------------------------------------------------------------------
-- The upload page
----------------------------------------------------------------------------

--- The self-contained mobile upload page (no external assets): drag and
-- drop or a file picker, multiple files, one progress bar per file via
-- XMLHttpRequest upload progress. Pure: the token only appears in the
-- form's POST target, which the router has already authorized.
function Transfer.uploadPage(token)
    local action = "/" .. token .. "/upload"
    return table.concat({
        '<!DOCTYPE html>\n<html lang="en">\n<head>\n<meta charset="utf-8">\n',
        '<meta name="viewport" content="width=device-width, initial-scale=1">\n',
        "<title>Send to Reader</title>\n<style>\n",
        "body{font-family:-apple-system,system-ui,sans-serif;margin:0;padding:20px;background:#f6f1e7;color:#222}",
        "h1{font-size:22px;margin:0 0 6px}p{color:#555;margin:0 0 16px}",
        "#drop{border:2px dashed #a08c5a;border-radius:14px;padding:34px 16px;text-align:center;background:#fffdf6}",
        "#drop.over{background:#f3e9cf}input[type=file]{display:none}",
        ".btn{display:inline-block;background:#1f5f6b;color:#fff;border-radius:10px;padding:12px 22px;font-size:17px}",
        "ul{list-style:none;padding:0}li{background:#fff;border:1px solid #ddd;border-radius:10px;padding:10px 12px;margin:10px 0}",
        ".bar{height:8px;background:#eee;border-radius:4px;overflow:hidden;margin-top:6px}",
        ".fill{height:100%;width:0;background:#2b6e4f}.done{color:#2b6e4f}.err{color:#a84452}",
        "</style>\n</head>\n<body>\n",
        "<h1>Send to Reader</h1>\n<p>Books you send land in the Library on this reader.</p>\n",
        '<div id="drop"><label class="btn" for="files">Choose books</label>',
        '<input id="files" type="file" multiple accept=".epub,.pdf,.mobi,.azw,.azw3,.kfx,.fb2,.cbz,.cbr,.cb7,.djvu,.xps,.chm,.docx,.rtf,.odt">',
        "<p>or drop files here</p></div>\n<ul id=\"list\"></ul>\n<script>\n",
        "var action=", string.format("%q", action), ";\n",
        "var drop=document.getElementById('drop'),input=document.getElementById('files'),list=document.getElementById('list');\n",
        "function send(file){var li=document.createElement('li');li.textContent=file.name;",
        "var bar=document.createElement('div');bar.className='bar';var fill=document.createElement('div');fill.className='fill';",
        "bar.appendChild(fill);li.appendChild(bar);list.appendChild(li);",
        "var fd=new FormData();fd.append('file',file,file.name);var xhr=new XMLHttpRequest();xhr.open('POST',action);",
        "xhr.upload.onprogress=function(e){if(e.lengthComputable){fill.style.width=Math.round(e.loaded*100/e.total)+'%';}};",
        "xhr.onload=function(){if(xhr.status>=200&&xhr.status<300){fill.style.width='100%';li.className='done';li.textContent=file.name+' \\u2713';}",
        "else{li.className='err';li.textContent=file.name+' \\u2014 failed ('+xhr.status+')';}};",
        "xhr.onerror=function(){li.className='err';li.textContent=file.name+' \\u2014 failed';};xhr.send(fd);}\n",
        "input.addEventListener('change',function(){for(var i=0;i<input.files.length;i++)send(input.files[i]);input.value='';});\n",
        "['dragenter','dragover'].forEach(function(ev){drop.addEventListener(ev,function(e){e.preventDefault();drop.className='over';});});\n",
        "['dragleave','drop'].forEach(function(ev){drop.addEventListener(ev,function(e){e.preventDefault();drop.className='';});});\n",
        "drop.addEventListener('drop',function(e){e.preventDefault();drop.className='';var f=e.dataTransfer.files;for(var i=0;i<f.length;i++)send(f[i]);});\n",
        "</script>\n</body>\n</html>\n",
    })
end

----------------------------------------------------------------------------
-- KOReader glue (not loaded by the specs)
----------------------------------------------------------------------------

local Server = {}
Server.__index = Server
Transfer.Server = Server

--- This device's LAN IP, via the UDP-connect trick (no packet is sent):
-- connect a UDP socket to a public address and read back the local end.
-- nil when there is no route (Wi-Fi off / no network).
function Transfer.localIP()
    local ok, socket = pcall(require, "socket")
    if not ok then return nil end
    local udp = socket.udp()
    if not udp then return nil end
    local ret = udp:setpeername("203.0.113.1", "53")
    if ret == nil then udp:close(); return nil end
    local ip = udp:getsockname()
    udp:close()
    if ip and ip ~= "0.0.0.0" then return ip end
    return nil
end

local function allowedSet()
    local ok, Core = pcall(require, "librarycore")
    if ok and type(Core) == "table" and type(Core.BOOK_EXTENSIONS) == "table" then
        return Core.BOOK_EXTENSIONS
    end
    return Transfer.DEFAULT_EXTENSIONS
end

--- After a book lands: refresh the Library index, quietly. The plugin's
-- real entry point is onRescanLibrary (it also pops a message, so it is
-- not used per file); prefer a rescanLibrary method if one ever appears,
-- else rebuild the index and refresh the view, all guarded.
local function rescanLibrary(plugin)
    if type(plugin) ~= "table" then return end
    if type(plugin.rescanLibrary) == "function" then
        pcall(plugin.rescanLibrary, plugin)
        return
    end
    if type(plugin.ensureIndex) == "function" then
        pcall(plugin.ensureIndex, plugin, true)
        local view = plugin.shared and plugin.shared.view
        if view and type(view.refreshData) == "function" then
            pcall(view.refreshData, view)
        end
    end
end

local function urandomByteSource()
    local f = io.open("/dev/urandom", "rb")
    if not f then return nil end
    local bytes = f:read(Transfer.TOKEN_LENGTH)
    f:close()
    if type(bytes) ~= "string" or #bytes < Transfer.TOKEN_LENGTH then return nil end
    local idx = 0
    return function()
        idx = idx + 1
        return bytes:byte(idx) or 0
    end
end

--- Start the server. opts = { plugin=, dest_dir=, on_received=fn(count, name),
-- on_stopped=fn() }. Returns a Server, or nil + error message.
function Transfer.startServer(opts)
    opts = opts or {}
    local ok, socket = pcall(require, "socket")
    if not ok then return nil, "socket unavailable" end
    local tcp = socket.tcp()
    if not tcp then return nil, "socket unavailable" end
    tcp:setoption("reuseaddr", true)
    local bound, err = tcp:bind("*", 0) -- ephemeral port: nothing to collide with
    if not bound then return nil, tostring(err) end
    local listened, lerr = tcp:listen(5)
    if not listened then tcp:close(); return nil, tostring(lerr) end
    tcp:settimeout(0)
    local _, port = tcp:getsockname()
    local rand_src = urandomByteSource()
    if not rand_src then
        math.randomseed(os.time() + math.floor(os.clock() * 1000) % 100000)
    end
    local self = setmetatable({
        sock = tcp,
        port = tonumber(port),
        token = Transfer.newToken(rand_src),
        plugin = opts.plugin,
        dest_dir = opts.dest_dir,
        on_received = opts.on_received,
        on_stopped = opts.on_stopped,
        clients = {},
        received = 0,
        saved = {},
        rejected = {},
        running = true,
        started_at = os.time(),
        last_activity = os.time(),
        _standby_held = false,
    }, Server)
    local UIManager = require("ui/uimanager")
    if UIManager.preventStandby then
        UIManager:preventStandby()
        self._standby_held = true
    end
    self:schedule()
    return self
end

function Server:url()
    local ip = Transfer.localIP() or "<this-reader>"
    return string.format("http://%s:%d/%s", ip, self.port or 0, self.token)
end

function Server:schedule()
    if not self.running then return end
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(0.05, function()
        if self.running then
            pcall(function() self:poll() end)
            self:schedule()
        end
    end)
end

local function abortClient(client)
    if client and client.abort_part then
        pcall(client.abort_part)
        client.abort_part = nil
    end
end

function Server:stop(reason)
    if not self.running then return end
    self.running = false
    for _, client in ipairs(self.clients) do
        abortClient(client)
        pcall(function() client.sock:close() end)
    end
    self.clients = {}
    if self.sock then pcall(function() self.sock:close() end); self.sock = nil end
    if self._standby_held then
        local UIManager = require("ui/uimanager")
        if UIManager.allowStandby then UIManager:allowStandby() end
        self._standby_held = false
    end
    if self.on_stopped then pcall(self.on_stopped, reason) end
end

function Server:poll()
    if os.time() - self.last_activity >= Transfer.IDLE_STOP_S then
        self:stop("idle")
        return
    end
    -- new connections
    while true do
        local client_sock = self.sock and self.sock:accept()
        if not client_sock then break end
        client_sock:settimeout(0)
        self.clients[#self.clients + 1] = {
            sock = client_sock, buf = "", state = "head",
            remaining = 0, parser = nil, saved_here = {}, rejected_here = {},
        }
    end
    -- service open connections; drop the finished ones
    local alive = {}
    for _, client in ipairs(self.clients) do
        if self:serviceClient(client) then alive[#alive + 1] = client end
    end
    self.clients = alive
end

local function sendAndClose(client, response)
    abortClient(client)
    pcall(function()
        client.sock:settimeout(2)
        client.sock:send(response)
    end)
    pcall(function() client.sock:close() end)
    return false -- no longer alive
end

-- Returns true while the client is still being served.
function Server:serviceClient(client)
    local data, err, partial = client.sock:receive(Transfer.CHUNK)
    if data == nil and err == "closed" then
        abortClient(client)
        pcall(function() client.sock:close() end)
        return false
    end
    local chunk = data or partial or ""
    if chunk == "" then return true end -- timeout: nothing yet, keep waiting
    self.last_activity = os.time()
    client.buf = client.buf .. chunk

    if client.state == "body" then
        local body = client.buf
        client.buf = ""
        return self:feedClient(client, body)
    end

    if client.state == "head" then
        local i = client.buf:find("\r\n\r\n", 1, true)
        if not i then
            if #client.buf > 65536 then
                return sendAndClose(client, Transfer.httpResponse(400, "headers too large"))
            end
            return true
        end
        local head = client.buf:sub(1, i - 1)
        client.buf = client.buf:sub(i + 4)
        local method, path = head:match("^([A-Z]+)%s+(%S+)%s+HTTP/")
        local nl = head:find("\r\n", 1, true)
        local headers = parseHeaders(nl and head:sub(nl + 2) or "")
        local route = Transfer.route(method or "", path or "", self.token)
        if route.status ~= 200 then
            return sendAndClose(client, Transfer.httpResponse(route.status,
                Transfer.STATUS_TEXT[route.status] or ""))
        end
        if route.action == "page" then
            return sendAndClose(client, Transfer.httpResponse(200,
                Transfer.uploadPage(self.token), "text/html; charset=utf-8"))
        end
        -- upload: stream the body through the multipart parser
        local boundary = Transfer.boundaryOf(headers["content-type"])
        if not boundary then
            return sendAndClose(client, Transfer.httpResponse(400, "no multipart boundary"))
        end
        local content_len = tonumber(headers["content-length"])
        if not content_len or content_len <= 0 then
            return sendAndClose(client, Transfer.httpResponse(400, "missing content-length"))
        end
        if headers["expect"] and headers["expect"]:lower() == "100-continue" then
            pcall(function() client.sock:send("HTTP/1.1 100 Continue\r\n\r\n") end)
        end
        client.remaining = content_len
        client.parser = Transfer.newMultipart(boundary, self:partCallbacks(client))
        client.state = "body"
        local first = client.buf
        client.buf = ""
        return self:feedClient(client, first)
    end
    return self:feedClient(client, "")
end

function Server:feedClient(client, chunk)
    if chunk ~= "" then
        client.remaining = math.max(0, client.remaining - #chunk)
        client.parser:feed(chunk)
    end
    if client.remaining > 0 then return true end
    local ok = client.parser:finish()
    local status, text
    if not ok then
        status, text = 400, "upload incomplete"
    elseif #client.saved_here > 0 then
        status, text = 200, "Saved: " .. table.concat(client.saved_here, ", ")
    elseif #client.rejected_here > 0 then
        status, text = 400, "Not a book file: " .. table.concat(client.rejected_here, ", ")
    else
        status, text = 400, "no file received"
    end
    return sendAndClose(client, Transfer.httpResponse(status, text))
end

-- Multipart callbacks that write into dest_dir with sanitized, validated,
-- collision-free names, atomically via a .part temp file so a dropped Wi-Fi
-- upload never leaves a truncated book behind.
function Server:partCallbacks(client)
    local server = self
    local handle, part_path, final_path = nil, nil, nil
    local function cleanupPart()
        if handle then pcall(handle.close, handle); handle = nil end
        if part_path then pcall(os.remove, part_path); part_path = nil end
        final_path = nil
    end
    client.abort_part = cleanupPart
    return {
        on_part = function(info)
            cleanupPart()
            if not info.is_file or not info.filename or info.filename == "" then
                return nil
            end
            local name, status = Transfer.validateUpload(info.filename, allowedSet())
            if status ~= 200 or not name then
                client.rejected_here[#client.rejected_here + 1] =
                    Transfer.sanitizeFilename(info.filename)
                return nil
            end
            local lfs = require("libs/libkoreader-lfs")
            local dest = server.dest_dir
            name = Transfer.uniqueName(name, function(candidate)
                return lfs.attributes(dest .. "/" .. candidate, "mode") == "file"
            end)
            final_path = dest .. "/" .. name
            part_path = final_path .. ".part"
            local f = io.open(part_path, "wb")
            if not f then
                part_path, final_path = nil, nil
                client.rejected_here[#client.rejected_here + 1] = name
                return nil
            end
            handle = f
            info.saved_as = name
            return function(bytes)
                if handle then handle:write(bytes) end
            end
        end,
        on_part_end = function(info)
            if handle then handle:close(); handle = nil end
            if part_path and final_path then
                local renamed = os.rename(part_path, final_path)
                if not renamed then
                    pcall(os.remove, part_path)
                    info.saved_as = nil
                end
                part_path, final_path = nil, nil
            end
            if info.saved_as then
                client.saved_here[#client.saved_here + 1] = info.saved_as
                server.saved[#server.saved + 1] = info.saved_as
                server.received = server.received + 1
                server.last_activity = os.time()
                rescanLibrary(server.plugin)
                if server.on_received then
                    pcall(server.on_received, server.received, info.saved_as)
                end
            end
        end,
    }
end

----------------------------------------------------------------------------
-- The dialog: QR code, URL, live counter, Stop.
----------------------------------------------------------------------------

--- Show the receive dialog over `view` (the Library view, may be nil).
-- plugin must provide showOverLibrary/closeOverLibrary (main.lua does).
-- Returns the dialog widget, or nil + error when the server cannot start.
function Transfer.showDialog(plugin, view)
    local Blitbuffer = require("ffi/blitbuffer")
    local Button = require("ui/widget/button")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local Device = require("device")
    local Font = require("ui/font")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local Geom = require("ui/geometry")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local Size = require("ui/size")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local TextWidget = require("ui/widget/textwidget")
    local UIManager = require("ui/uimanager")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local _ = require("gettext")
    local Screen = Device.screen

    local server, err = Transfer.startServer{
        plugin = plugin,
        dest_dir = plugin:getRoot(),
    }
    if not server then return nil, err end

    local TransferDialog = InputContainer:extend{
        name = "LibraryTransferDialog",
        plugin = nil,
        view = nil,
        server = nil,
        is_always_active = true,
    }

    function TransferDialog:init()
        local dialog = self
        local url = self.server:url()
        self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
        self.status_widget = TextWidget:new{
            text = _("Received: 0"),
            face = Font:getFace("cfont", 22),
        }
        self.server.on_received = function(count, _name)
            dialog.status_widget:setText(string.format(_("Received: %d"), count))
            UIManager:setDirty("all", "ui")
        end
        self.server.on_stopped = function(reason)
            -- auto-stop (idle timeout): take the dialog down with the server
            if reason == "idle" and dialog.plugin.closeOverLibrary then
                pcall(dialog.plugin.closeOverLibrary, dialog.plugin, dialog, dialog.view)
            end
        end

        local children = {
            TextWidget:new{
                text = _("Receive books over Wi-Fi"),
                face = Font:getFace("tfont", 26),
            },
            VerticalSpan:new{ width = Size.padding.large },
        }
        local ok_qr, QRWidget = pcall(require, "ui/widget/qrwidget")
        if ok_qr and QRWidget then
            local side = math.floor(math.min(Screen:getWidth(), Screen:getHeight()) * 0.55)
            local ok_w, qr = pcall(function()
                return QRWidget:new{ text = url, width = side, height = side }
            end)
            if ok_w and qr and qr.image then
                children[#children + 1] = CenterContainer:new{
                    dimen = Geom:new{ w = math.floor(Screen:getWidth() * 0.8), h = qr:getSize().h },
                    qr,
                }
                children[#children + 1] = VerticalSpan:new{ width = Size.padding.large }
            end
        end
        children[#children + 1] = TextWidget:new{
            text = url,
            face = Font:getFace("cfont", 20),
        }
        children[#children + 1] = VerticalSpan:new{ width = Size.padding.default }
        children[#children + 1] = TextBoxWidget:new{
            text = _("Open this address on a phone or computer on the same Wi-Fi, then send book files. Keep this open while sending; it stops by itself after 10 quiet minutes."),
            face = Font:getFace("cfont", 18),
            width = math.floor(Screen:getWidth() * 0.78),
        }
        children[#children + 1] = VerticalSpan:new{ width = Size.padding.default }
        children[#children + 1] = self.status_widget
        children[#children + 1] = VerticalSpan:new{ width = Size.padding.large }
        children[#children + 1] = Button:new{
            text = _("Stop"),
            width = math.floor(Screen:getWidth() * 0.36),
            radius = Size.radius.window,
            padding = Size.padding.default,
            callback = function()
                dialog.server:stop()
                dialog.plugin:closeOverLibrary(dialog, dialog.view)
            end,
        }
        self[1] = CenterContainer:new{
            dimen = self.dimen,
            FrameContainer:new{
                background = Blitbuffer.COLOR_WHITE,
                radius = Screen:scaleBySize(14),
                padding = Size.padding.large,
                VerticalGroup:new(children),
            },
        }
    end

    function TransferDialog:onCloseWidget()
        if self.server then self.server:stop() end
    end

    local dialog = TransferDialog:new{ plugin = plugin, view = view, server = server }
    plugin:showOverLibrary(dialog, view)
    return dialog
end

return Transfer

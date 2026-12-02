local Transfer = require("librarytransfer")

describe("transfer: token", function()
    it("is deterministic under an injected byte source and uses the safe alphabet", function()
        local bytes = {}
        for i = 0, 255 do bytes[#bytes + 1] = i end
        local i = 0
        local tok = Transfer.newToken(function() i = i + 1; return bytes[i] end)
        eq(#tok, Transfer.TOKEN_LENGTH)
        eq(tok:find("[01lIO]"), nil) -- no ambiguous characters
        local j = 0
        local tok2 = Transfer.newToken(function() j = j + 1; return 255 end)
        eq(tok2, string.rep(tok2:sub(1, 1), Transfer.TOKEN_LENGTH))
    end)
end)

describe("transfer: routing", function()
    local tok = "abc234def567"
    it("serves the page and the upload target under the token", function()
        eq(Transfer.route("GET", "/" .. tok, tok).status, 200)
        eq(Transfer.route("GET", "/" .. tok, tok).action, "page")
        eq(Transfer.route("GET", "/" .. tok .. "/", tok).action, "page")
        eq(Transfer.route("POST", "/" .. tok .. "/upload", tok).status, 200)
        eq(Transfer.route("POST", "/" .. tok .. "/upload", tok).action, "upload")
        eq(Transfer.route("GET", "/" .. tok .. "?x=1", tok).status, 200)
    end)
    it("rejects a missing or wrong token with 403, whatever the path", function()
        eq(Transfer.route("GET", "/", tok).status, 403)
        eq(Transfer.route("GET", "", tok).status, 403)
        eq(Transfer.route("GET", "/wrongtoken12", tok).status, 403)
        eq(Transfer.route("POST", "/wrongtoken12/upload", tok).status, 403)
        eq(Transfer.route("GET", "/" .. tok .. "x", tok).status, 403)
        eq(Transfer.route("GET", "/" .. tok, "").status, 403)
        eq(Transfer.route("GET", nil, tok).status, 403)
    end)
    it("answers 404 for a wrong path and 405 for a wrong method under the token", function()
        eq(Transfer.route("GET", "/" .. tok .. "/nope", tok).status, 404)
        eq(Transfer.route("GET", "/" .. tok .. "/upload", tok).status, 405)
        eq(Transfer.route("POST", "/" .. tok, tok).status, 405)
    end)
    it("builds a response with a matching Content-Length", function()
        local res = Transfer.httpResponse(403, "no")
        eq(res:match("^HTTP/1.1 403 Forbidden\r\n") ~= nil, true)
        eq(res:match("Content%-Length: 2\r\n") ~= nil, true)
        eq(res:sub(-2), "no")
    end)
end)

describe("transfer: filename sanitizer", function()
    it("strips path traversal, slashes and backslashes", function()
        eq(Transfer.sanitizeFilename("../../etc/passwd.epub"), "passwd.epub")
        eq(Transfer.sanitizeFilename("..\\..\\Windows\\evil.epub"), "evil.epub")
        eq(Transfer.sanitizeFilename("/absolute/path/Book One.epub"), "Book One.epub")
        eq(Transfer.sanitizeFilename("a/b/c.epub"), "c.epub")
        eq(Transfer.sanitizeFilename("....//....//x.pdf"), "x.pdf")
    end)
    it("strips NUL and control characters", function()
        eq(Transfer.sanitizeFilename("bo\0ok.epub"), "book.epub")
        eq(Transfer.sanitizeFilename("a\1\2\27\127b.mobi"), "ab.mobi")
        eq(Transfer.sanitizeFilename("ta\tb\ne.epub"), "tabe.epub")
    end)
    it("never returns an empty name", function()
        eq(Transfer.sanitizeFilename(""), Transfer.FALLBACK_NAME)
        eq(Transfer.sanitizeFilename(nil), Transfer.FALLBACK_NAME)
        eq(Transfer.sanitizeFilename("..."), Transfer.FALLBACK_NAME)
        eq(Transfer.sanitizeFilename("///"), Transfer.FALLBACK_NAME)
        eq(Transfer.sanitizeFilename("\0\1\2"), Transfer.FALLBACK_NAME)
    end)
    it("keeps ordinary names and trims overlong ones, keeping the extension", function()
        eq(Transfer.sanitizeFilename("  My Book .epub  "), "My Book .epub")
        eq(Transfer.sanitizeFilename(".hidden.epub"), "hidden.epub")
        local long = string.rep("a", 300) .. ".epub"
        local out = Transfer.sanitizeFilename(long)
        eq(#out, Transfer.MAX_NAME)
        eq(out:sub(-5), ".epub")
        local out2 = Transfer.sanitizeFilename(string.rep("b", 50) .. ".pdf", 20)
        eq(#out2, 20)
        eq(out2:sub(-4), ".pdf")
    end)
end)

describe("transfer: extension check", function()
    it("accepts the Library's book formats, case-insensitively", function()
        for _, n in ipairs({ "a.epub", "a.EPUB", "a.pdf", "a.mobi", "a.azw3", "a.kfx",
            "a.fb2", "a.cbz", "a.djvu", "a.docx", "a.fb2.zip" }) do
            eq(Transfer.isAllowedName(n), true, n)
        end
    end)
    it("rejects everything else", function()
        for _, n in ipairs({ "a.zip", "a.exe", "a.lua", "a.sh", "a.txt", "a", "a.epub.exe" }) do
            eq(Transfer.isAllowedName(n), false, n)
        end
    end)
    it("validateUpload sanitizes first, then answers 200 or 400", function()
        local name, st = Transfer.validateUpload("../../My Book.epub")
        eq(name, "My Book.epub"); eq(st, 200)
        local bad, bst = Transfer.validateUpload("../../evil.sh")
        eq(bad, nil); eq(bst, 400)
        local bad2, bst2 = Transfer.validateUpload("notes.txt")
        eq(bad2, nil); eq(bst2, 400)
    end)
    it("honours a caller-supplied extension set (Core.BOOK_EXTENSIONS)", function()
        local allowed = { epub = true }
        eq(Transfer.isAllowedName("a.epub", allowed), true)
        eq(Transfer.isAllowedName("a.pdf", allowed), false)
    end)
end)

describe("transfer: collision naming", function()
    it("keeps the name when free, else suffixes (2), (3), ...", function()
        local taken = { ["Title.epub"] = true, ["Title (2).epub"] = true }
        local exists = function(n) return taken[n] == true end
        eq(Transfer.uniqueName("Other.epub", exists), "Other.epub")
        eq(Transfer.uniqueName("Title.epub", exists), "Title (3).epub")
        eq(Transfer.uniqueName("NoExt", function(n) return n == "NoExt" end), "NoExt (2)")
    end)
end)

-- Feed a whole multipart body to a parser in chunks of `step` bytes,
-- collecting files as { filename -> bytes } and fields as { name -> value }.
local function parseInChunks(body, boundary, step)
    local files, fields, order = {}, {}, {}
    local current = nil
    local parser = Transfer.newMultipart(boundary, {
        on_part = function(info)
            if not info.is_file then return nil end
            current = info.filename
            files[current] = {}
            order[#order + 1] = current
            return function(chunk) files[current][#files[current] + 1] = chunk end
        end,
        on_field = function(name, value) fields[name] = value end,
        on_part_end = function() current = nil end,
    })
    local i = 1
    while i <= #body do
        eq(parser:feed(body:sub(i, i + step - 1)), true)
        i = i + step
    end
    eq(parser:finish(), true)
    local out = {}
    for name, chunks in pairs(files) do out[name] = table.concat(chunks) end
    return out, fields, order
end

local function multipartBody(boundary, parts)
    local out = {}
    for _, part in ipairs(parts) do
        out[#out + 1] = "--" .. boundary .. "\r\n"
        if part.filename then
            out[#out + 1] = string.format(
                'Content-Disposition: form-data; name="%s"; filename="%s"\r\n',
                part.name or "file", part.filename)
            out[#out + 1] = "Content-Type: application/octet-stream\r\n"
        else
            out[#out + 1] = string.format(
                'Content-Disposition: form-data; name="%s"\r\n', part.name)
        end
        out[#out + 1] = "\r\n"
        out[#out + 1] = part.data
        out[#out + 1] = "\r\n"
    end
    out[#out + 1] = "--" .. boundary .. "--\r\n"
    return table.concat(out)
end

describe("transfer: multipart parser", function()
    local boundary = "----LibraryBoundary7MA4YWxk"
    -- file bytes include NULs, CRLFs and a near-boundary lookalike
    local file1 = "PK\3\4 fake epub \0\1\2\r\n\r\n--not the boundary\r\n" .. string.rep("x", 500)
    local file2 = string.char(0, 159, 255, 10, 13) .. "second book" .. string.rep("\r\n", 40)
    local body = multipartBody(boundary, {
        { name = "note", data = "hello reader" },
        { filename = "First Book.epub", data = file1 },
        { filename = "Second.pdf", data = file2 },
    })

    it("parses a whole body fed at once, byte-exact, with fields", function()
        local files, fields, order = parseInChunks(body, boundary, #body)
        eq(files["First Book.epub"], file1)
        eq(files["Second.pdf"], file2)
        eq(fields.note, "hello reader")
        same(order, { "First Book.epub", "Second.pdf" })
    end)

    it("parses the same body fed one byte at a time", function()
        local files, fields = parseInChunks(body, boundary, 1)
        eq(files["First Book.epub"], file1)
        eq(files["Second.pdf"], file2)
        eq(fields.note, "hello reader")
    end)

    it("parses the same body split at awkward offsets, incl. mid-boundary", function()
        for _, step in ipairs({ 2, 3, 7, 13, 64, 257 }) do
            local files = parseInChunks(body, boundary, step)
            eq(files["First Book.epub"], file1, "step " .. step)
            eq(files["Second.pdf"], file2, "step " .. step)
        end
        -- split exactly inside every boundary occurrence, one cut at a time
        local term = "\r\n--" .. boundary
        local pos = 0
        while true do
            local i = body:find(term, pos + 1, true)
            if not i then break end
            pos = i
            for cut = i, i + #term do
                local files, fields, order = {}, {}, {}
                local current = nil
                local parser = Transfer.newMultipart(boundary, {
                    on_part = function(info)
                        if not info.is_file then return nil end
                        current = info.filename
                        files[current] = {}
                        order[#order + 1] = current
                        return function(c) files[current][#files[current] + 1] = c end
                    end,
                    on_field = function(n, v) fields[n] = v end,
                    on_part_end = function() current = nil end,
                })
                eq(parser:feed(body:sub(1, cut)), true)
                eq(parser:feed(body:sub(cut + 1)), true)
                eq(parser:finish(), true)
                local joined = {}
                for n, cs in pairs(files) do joined[n] = table.concat(cs) end
                eq(joined["First Book.epub"], file1, "cut " .. cut)
                eq(joined["Second.pdf"], file2, "cut " .. cut)
                eq(fields.note, "hello reader", "cut " .. cut)
            end
        end
    end)

    it("reports an unfinished body as incomplete", function()
        local parser = Transfer.newMultipart(boundary, {})
        parser:feed(body:sub(1, 40))
        eq(parser:finish(), false)
    end)

    it("extracts the boundary from a Content-Type header", function()
        eq(Transfer.boundaryOf("multipart/form-data; boundary=" .. boundary), boundary)
        eq(Transfer.boundaryOf('multipart/form-data; boundary="abc"'), "abc")
        eq(Transfer.boundaryOf("text/html"), nil)
        eq(Transfer.boundaryOf(nil), nil)
    end)
end)

describe("transfer: upload page", function()
    it("is self-contained, posts to the token URL, and supports multi-file progress", function()
        local page = Transfer.uploadPage("tok123")
        eq(page:find("/tok123/upload", 1, true) ~= nil, true)
        eq(page:find("multiple", 1, true) ~= nil, true)
        eq(page:find("XMLHttpRequest", 1, true) ~= nil, true)
        eq(page:find("onprogress", 1, true) ~= nil, true)
        eq(page:find("drop", 1, true) ~= nil, true)
        -- no external assets
        eq(page:find('src="http', 1, true), nil)
        eq(page:find('href="http', 1, true), nil)
        eq(page:find("<link", 1, true), nil)
    end)
end)

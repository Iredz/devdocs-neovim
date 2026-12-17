-- devdocs-neovim tests. Run from the repository root:
--   nvim --headless -l tests/devdocs_test.lua
-- They use a temporary data directory (never the real one) and a real snacks.nvim: set SNACKS_PATH to its
-- directory, or it defaults to the lazy.nvim location (~/.local/share/nvim/lazy/snacks.nvim).
local root = vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))
vim.opt.rtp:prepend(root)
local D = require("devdocs")
local data = vim.fn.tempname() .. "/devdocs"
D.setup({ dir = data })
assert(D.dir == data .. "/", "setup({ dir }) must set the data directory: " .. D.dir)

local function write(path, s)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(s)
  f:close()
end
local function exists(p)
  return vim.uv.fs_stat(p) ~= nil
end
local function slugs(l)
  return vim.tbl_map(function(d)
    return d.slug
  end, l)
end

local errors = {}
vim.notify = function(msg, lvl)
  if lvl == vim.log.levels.ERROR then
    errors[#errors + 1] = msg
  end
end
local function wait(cond)
  assert(vim.wait(20000, cond, 50), "timed out")
end

-- real snacks (the picker is what is under test)
local sp = vim.env.SNACKS_PATH or (vim.env.HOME .. "/.local/share/nvim/lazy/snacks.nvim")
assert(vim.uv.fs_stat(sp), "snacks.nvim not found at " .. sp .. " (set SNACKS_PATH)")
vim.opt.rtp:append(sp)
require("snacks")
-- NOTE: print() with a snacks picker open crashes nvim (SIGSEGV) under -l: close it before printing
local captured
local real_pick = D.pick
D.pick = function(o)
  captured = o
  return real_pick(o)
end
local function pk(src)
  return Snacks.picker.get({ source = src or "devdocs", tab = false })[1]
end
local function text(frags)
  local t = {}
  for _, f in ipairs(frags) do
    t[#t + 1] = f[1] or ""
  end
  return table.concat(t)
end

local LIST = {
  { slug = "python~3.12", name = "Python" },
  { slug = "javascript", name = "JavaScript" },
  { slug = "typescript", name = "TypeScript" },
  { slug = "node", name = "Node" },
  { slug = "css", name = "CSS" },
  { slug = "angular~21", name = "Angular" },
}

-- (a) detection by markers and by filetypes
local proj = vim.fn.tempname()
write(proj .. "/package.json", '{"dependencies":{"@angular/core":"1"}}')
write(proj .. "/tsconfig.json", "{}")
assert(
  vim.deep_equal(slugs(D.detect(LIST, { proj }, {})), { "javascript", "node", "typescript", "angular~21" }),
  "@angular/core must map to angular"
)
assert(
  vim.deep_equal(
    slugs(D.detect(LIST, { proj }, { "python", "python", "zzz" })),
    { "javascript", "node", "typescript", "angular~21", "python~3.12" }
  ),
  "filetypes are added without duplicates"
)
write(proj .. "/package.json", "{no es json") -- a broken package.json must not fail
assert(vim.deep_equal(slugs(D.detect(LIST, { proj }, {})), { "javascript", "node", "typescript" }))

-- (l) two consecutive D.docs() calls while docs.json is still downloading open a SINGLE window (fake, slow curl)
local bin = vim.fn.tempname()
write(bin .. "/src.json", vim.json.encode(LIST))
write(
  bin .. "/curl",
  '#!/bin/sh\nsleep 0.4\nwhile [ $# -gt 0 ]; do if [ "$1" = "-o" ]; then out="$2"; fi; shift; done\ncp "$FAKE_SRC" "$out"\n'
)
vim.uv.fs_chmod(bin .. "/curl", 493)
local path0 = vim.env.PATH
vim.env.FAKE_SRC = bin .. "/src.json"
vim.env.PATH = bin .. ":" .. path0
assert(not exists(D.dir .. "docs.json"), "(l) requires docs.json not to exist yet")
D.docs()
D.docs()
vim.wait(10000, function()
  return pk()
end, 20)
local n_open = #Snacks.picker.get({ source = "devdocs", tab = false })
pk():close()
assert(n_open == 1, "two consecutive opens must leave a single picker, found " .. n_open)
vim.env.PATH = path0

-- (b) the picker lists detected docs first and keeps the rest in their original order
write(D.dir .. "docs.json", vim.json.encode(LIST))
vim.fn.chdir(proj)
D.docs()
wait(pk)
local names = { "JavaScript", "Node", "TypeScript", "Python", "CSS", "Angular" }
local items = captured.items
local fmt = {}
for i, it in ipairs(items) do
  fmt[i] = text(captured.format(it))
end
pk():close()
assert(#items == #names, "rows: " .. #items)
for i, n in ipairs(names) do
  assert(fmt[i]:find(n, 1, true), "row " .. i .. " should be " .. n .. ": " .. fmt[i])
end
assert(fmt[1]:find("★", 1, true) and fmt[3]:find("★", 1, true), "detected docs carry ★")
assert(not fmt[4]:find("★", 1, true) and not fmt[5]:find("★", 1, true), "the rest do not")
assert(fmt[1]:find("1.", 1, true), "rows are numbered")

-- (b2) after the detected docs come the downloaded ones (in their order), then the rest
write(D.dir .. "css/.offline", "")
write(D.dir .. "angular~21/.offline", "")
D.docs()
wait(pk)
local order = vim.tbl_map(function(it)
  return it.doc.name
end, captured.items)
pk():close()
os.remove(D.dir .. "css/.offline")
os.remove(D.dir .. "angular~21/.offline")
assert(
  vim.deep_equal(order, { "JavaScript", "Node", "TypeScript", "CSS", "Angular", "Python" }),
  "detected, downloaded, rest: " .. vim.inspect(order)
)

-- (c) a downloaded doc (.offline marker) never touches the network even if the file is old
write(D.dir .. "x/index.json", '{"entries":[{"name":"A","type":"t","path":"a"}]}')
vim.uv.fs_utime(D.dir .. "x/index.json", 1, 1) -- year 1970: expired
write(D.dir .. "x/.offline", "")
local shown
D.pick = function(o)
  shown = o.items
end
D.entries("x")
D.pick = function(o)
  captured = o
  return real_pick(o)
end
assert(shown and shown[1].entry.name == "A", "must read from disk without curl")

-- (d) invalid slugs: nothing is deleted or marked
for _, s in ipairs({ "", ".", "..", "../x", "a/b", ".offline" }) do
  assert(not D.valid(s), "slug accepted: " .. s)
  D.download(s)
  D.remove(s)
end
assert(exists(D.dir .. "docs.json") and not exists(D.dir .. ".offline"), "invalid slug touched the data directory")

-- (e) text dump: skips keys that escape the directory, keeps the rest unchanged
local db = { a = "<h1>Hola</h1><p>mundo</p>", ["b/c"] = "<p>hi</p>", ["../evil"] = "x", ["/abs"] = "x", ["d//e"] = "x" }
write(D.dir .. "y/db.json", vim.json.encode(db))
write(D.dir .. "y/txt/viejo.md", "viejo") -- a previous txt/ must be replaced
local ok1
D.dump("y", function(r)
  ok1 = r
end)
wait(function()
  return ok1 ~= nil
end)
assert(ok1 == true, vim.inspect(errors))
assert(exists(D.dir .. "y/txt/a.md") and exists(D.dir .. "y/txt/b/c.md"))
assert(not exists(D.dir .. "y/txt/viejo.md"), "the new txt/ must replace the old one")
assert(not exists(D.dir .. "y/txt.dl") and not exists(D.dir .. "y/txt.old"))
assert(not exists(D.dir .. "evil.md") and not exists(D.dir .. "y/evil.md") and not exists(D.dir .. "y/txt/d"))
assert(table.concat(vim.fn.readfile(D.dir .. "y/txt/a.md"), "\n"):find("Hola"))

-- (f) if the child fails, the good txt/ is kept
-- valid db, but one page makes render() fail mid-dump (the child exits with code != 0)
write(D.dir .. "y/db.json", '{"a":"<p>x</p>","b":1,"c":"<p>y</p>"}')
local ok2
D.dump("y", function(r)
  ok2 = r
end)
wait(function()
  return ok2 ~= nil
end)
assert(ok2 == false and exists(D.dir .. "y/txt/a.md") and not exists(D.dir .. "y/txt.dl"))

-- (g) grep without local text or without Snacks warns without raising an error
errors = {}
D.grep("no-existe")
assert(#errors == 1, "must warn once")
errors = {}
local real_snacks = _G.Snacks
_G.Snacks = nil
D.grep("y") -- txt/ exists but Snacks is missing
assert(#errors == 1 and errors[1]:find("snacks"), vim.inspect(errors))
errors = {}
D.docs() -- no fallback: warns
assert(vim.wait(2000, function()
  return #errors == 1
end, 20) and errors[1]:find("snacks"), vim.inspect(errors))
_G.Snacks = real_snacks
errors = {}

-- (h) footer with UPPERCASE keys and only those keys mapped (lowercase keys do nothing)
D.docs()
wait(pk)
local pp = pk()
local foot = text(captured.layout.layout.footer)
for _, k in ipairs({ " D ", " Download", " U ", " Update", " R ", " Remove", "⏎", "★ detected", "● downloaded" }) do
  assert(foot:find(k, 1, true), "missing " .. k .. " in the footer: " .. foot)
end
local function maps(buf, mode)
  local m = {}
  for _, x in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
    m[x.lhs] = true
  end
  return m
end
local lm, im, ii = maps(pp.list.win.buf, "n"), maps(pp.input.win.buf, "n"), maps(pp.input.win.buf, "i")
for _, k in ipairs({ "D", "U", "R" }) do
  assert(lm[k] and im[k], "missing mapping " .. k .. " in the list and in the input (normal)")
  assert(not ii[k], k .. " must not be mapped in insert: it is typed when filtering")
end
for _, k in ipairs({ "d", "u", "r" }) do
  assert(not lm[k] and not im[k], "lowercase " .. k .. " must not be mapped")
end
assert(vim.api.nvim_get_current_win() == pp.list.win.win, "opens with the cursor in the list (D/U/R act right away)")

-- (i) keys act on the current row; D does not repeat downloads and U requires it to be downloaded already
local called, real_download, real_remove = {}, D.download, D.remove
D.download = function(sl)
  called[#called + 1] = sl
end
D.remove = function(sl)
  called[#called + 1] = "rm:" .. sl
end
local function press(k)
  vim.api.nvim_feedkeys(vim.keycode(k), "x", false)
end
pp.list:move(1, true)
press("D")
assert(vim.deep_equal(called, { "javascript" }), vim.inspect(called))
press("U") -- javascript is not downloaded: no action
assert(#called == 1, "U on a non-downloaded doc must not download")
write(D.dir .. "node/.offline", "")
pp.list:move(2, true) -- node
press("D") -- already downloaded: no action
assert(#called == 1, "D on an already downloaded doc must not download")
press("U")
assert(vim.deep_equal(called, { "javascript", "node" }), vim.inspect(called))

-- (j) R asks for confirmation, and does not remove a doc that is not downloaded
local confirmed = 2
vim.fn.confirm = function()
  return confirmed
end
press("R")
assert(#called == 2, "answering No must not remove")
confirmed = 1
press("R")
assert(vim.deep_equal(called, { "javascript", "node", "rm:node" }), vim.inspect(called))
pp.list:move(1, true)
press("R") -- javascript is not downloaded
assert(#called == 3, "R on a non-downloaded doc must not remove")

-- state is reflected on refresh: ● and "downloading…" come from busy/C.downloaded in each format
local it_node = pp:items()[2]
assert(text(captured.format(it_node)):find("●", 1, true), "downloaded node carries ●")
os.remove(D.dir .. "node/.offline")
assert(not text(captured.format(it_node)):find("●", 1, true), "without .offline it no longer carries ●")
D.download, D.remove = real_download, real_remove
assert(pcall(D.refresh))

-- <CR> uses `pick` if present; D.docs(pick) on the open picker reuses it and reassigns `pick`
local picked
D.docs(function(sl)
  picked = sl
end)
vim.wait(300, function()
  return false
end, 10)
assert(#Snacks.picker.get({ source = "devdocs", tab = false }) == 1, "must not create another picker")
pp.list:move(3, true)
captured.confirm(pp, pp:current()) -- what <CR> does
assert(picked == "typescript", "confirm calls the most recent pick with the current row: " .. tostring(picked))
assert(not pk(), "confirm closes the picker")

-- an old `pick` does not leak into a later open without `pick`
local real_entries, opened = D.entries, nil
D.entries = function(sl)
  opened = sl
end
local old_called = false
D.docs(function()
  old_called = true
end)
wait(pk)
pk():close()
D.docs()
wait(pk)
captured.confirm(pk(), pk():current())
assert(opened and not old_called, "without pick it opens the entries; the previous pick does not leak")
D.entries = real_entries

-- refresh() really redraws: the node row gains ● with nothing else touched
D.docs()
wait(pk)
local pr = pk()
local function node_row()
  for _, l in ipairs(vim.api.nvim_buf_get_lines(pr.list.win.buf, 0, -1, false)) do
    if l:find("Node", 1, true) then
      return l
    end
  end
end
assert(not node_row():find("●", 1, true))
write(D.dir .. "node/.offline", "")
D.refresh()
local redrawn = vim.wait(1000, function()
  return node_row():find("●", 1, true)
end, 20)
pr:close()
os.remove(D.dir .. "node/.offline")
assert(redrawn, "refresh() must repaint the rows")

-- (k) refresh() never fails: neither with the picker closed nor with none open
assert(pcall(D.refresh))
D.docs()
wait(pk)
pk():close()
assert(pcall(D.refresh))

-- ===== Optimization: open from txt/ (O1), a single db.json in memory (O2), completion from memory (O4) =====
D.pick = function(o) -- pick the first entry, like <CR>
  o.confirm({ close = function() end }, o.items[1])
end
local function docbuf() -- devdocs viewer buffer (the one `show` leaves)
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.b[vim.api.nvim_win_get_buf(w)].devdocs then
      return vim.api.nvim_win_get_buf(w), w
    end
  end
end
local function setup_doc(slug, html, path)
  D.mem[D.dir .. slug .. "/db.json"], D.mem[D.dir .. slug .. "/index.json"] = nil, nil -- new files: no copies in mem
  write(D.dir .. slug .. "/db.json", vim.json.encode({ ["p/q"] = html }))
  write(D.dir .. slug .. "/index.json", vim.json.encode({ entries = { { name = "N", type = "t", path = path } } }))
end
local function dump_sync(slug)
  local done
  D.dump(slug, function(r)
    done = r
  end)
  wait(function()
    return done ~= nil
  end)
  assert(done == true, "dump of " .. slug .. " failed: " .. vim.inspect(errors))
end
local V1 = '<h1 id="a">A</h1><p>one</p><h2 id="sec">Section</h2><pre>x &lt; y</pre><p>end</p>'
local V2 = '<h1 id="a">A</h1><p>one</p><p>extra</p><p>more</p><h2 id="sec">Section</h2><p>end</p>'

-- (m) open from txt/: same lines as render() and the #fragment lands on the right line, without touching db.json
setup_doc("t", V1, "p/q#sec")
dump_sync("t")
local want_lines, want_anchors = D.render(V1)
D.entries("t")
assert(D.mem[D.dir .. "t/db.json"] == nil, "opened via db.json: O1 (open from txt/) is not in effect")
local buf, win = docbuf()
assert(buf, "must open the viewer")
assert(not vim.diagnostic.is_enabled({ bufnr = buf }), "no linter diagnostics in the viewer")
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), want_lines), "text differs from render()")
assert(vim.api.nvim_win_get_cursor(win)[1] == want_anchors.sec, "the fragment did not land on its line")
os.remove(D.dir .. "t/db.json") -- proves it does NOT use db.json
D.entries("t")
buf, win = docbuf()
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), want_lines), "without db.json it must still open")

-- (n) the anchors file exists, is hidden inside txt/ and matches render()
local anchors_file = D.dir .. "t/txt/.anchors.json"
assert(exists(anchors_file), "missing txt/.anchors.json")
local saved = vim.json.decode(table.concat(vim.fn.readfile(anchors_file), "\n"))
assert(type(saved.v) == "number", "the dump carries its format version")
assert(vim.deep_equal(saved.pages["p/q"], want_anchors), "anchors differ from those of render()")

-- malicious index path: a file outside txt/ is never read
write(D.dir .. "t/x.md", "SECRETO")
setup_doc("t", V1, "p/q") -- db.json is back: the bad path falls through to the db.json route and is not found
write(D.dir .. "t/index.json", vim.json.encode({ entries = { { name = "M", type = "t", path = "../x" } } }))
errors = {}
D.entries("t")
buf = docbuf()
assert(not table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):find("SECRETO"), "read outside txt/")
assert(#errors == 1 and errors[1]:find("not found"), vim.inspect(errors))
os.remove(D.dir .. "t/x.md")

-- (o) without .anchors.json (dump predating anchors) it opens via db.json with the same result
setup_doc("t", V1, "p/q#sec")
os.remove(anchors_file)
D.mem[anchors_file] = nil
D.entries("t")
buf, win = docbuf()
assert(
  vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), want_lines),
  "the fallback must give the same text"
)
assert(vim.api.nvim_win_get_cursor(win)[1] == want_anchors.sec)

-- (r) stale anchors: after re-dumping with different content, the #fragment follows the new text
dump_sync("t")
D.entries("t") -- the V1 anchors enter mem
local _, a1 = D.render(V1)
assert(vim.api.nvim_win_get_cursor(select(2, docbuf()))[1] == a1.sec)
setup_doc("t", V2, "p/q#sec")
dump_sync("t")
D.entries("t")
local l2, a2 = D.render(V2)
assert(a2.sec ~= a1.sec, "the test needs the line to change")
buf, win = docbuf()
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), l2))
assert(vim.api.nvim_win_get_cursor(win)[1] == a2.sec, "stale anchors in mem after re-dumping")

-- download: removes old anchors before renaming; if the new dump fails, old text and grep are kept
write(bin .. "/src2.json", '{"entries":[]}') -- serves as both index.json and db.json (an "entries" page that breaks render)
vim.env.FAKE_SRC = bin .. "/src2.json"
vim.env.PATH = bin .. ":" .. path0
errors = {}
D.download("t")
wait(function()
  return #errors > 0
end)
vim.env.PATH = path0
assert(errors[1]:find("dump"), vim.inspect(errors))
assert(not exists(anchors_file), "download must turn off the old anchors")
assert(D.mem[anchors_file] == nil, "download must evict the old anchors from mem")
assert(exists(D.dir .. "t/txt/p/q.md"), "the old text is kept if the dump fails")
D.mem[D.dir .. "t/index.json"] = nil
write(D.dir .. "t/index.json", vim.json.encode({ entries = { { name = "N", type = "t", path = "entries" } } }))

-- (p) only the db.json of the LAST opened doc is kept in memory
setup_doc("la", V1, "p/q")
setup_doc("lb", V1, "p/q")
D.entries("la")
assert(D.mem[D.dir .. "la/db.json"], "A's db in mem after opening it")
D.entries("lb")
assert(not D.mem[D.dir .. "la/db.json"], "A's db must be released when B is opened")
assert(D.mem[D.dir .. "lb/db.json"], "B's db stays in mem")

-- (O4) completion comes from mem even if docs.json is no longer on disk
os.rename(D.dir .. "docs.json", D.dir .. "docs.json.keep")
assert(#D.complete() > 0, "complete() must use docs.json from mem")
os.rename(D.dir .. "docs.json.keep", D.dir .. "docs.json")

-- remove: deletes the doc and its text
D.remove("y")
assert(not exists(D.dir .. "y"))

-- (w) old-format dump: opens fine from db.json and regenerates itself (once per session)
setup_doc("up", V1, "p/q#sec")
write(D.dir .. "up/.offline", "")
dump_sync("up")
local up_txt = D.dir .. "up/txt/p/q.md"
write(up_txt, "VIEJO") -- like a dump made before language fences
write(D.dir .. "up/txt/.anchors.json", '{"p/q":{"sec":99}}') -- old format: no version
D.mem[D.dir .. "up/txt/.anchors.json"] = nil
local up_lines = D.render(V1)
D.entries("up") -- opens the first entry and triggers regeneration
local ub = docbuf()
assert(
  ub and vim.deep_equal(vim.api.nvim_buf_get_lines(ub, 0, -1, false), up_lines),
  "with old text it opens from db.json"
)
wait(function()
  return table.concat(vim.fn.readfile(up_txt), "\n") ~= "VIEJO"
end)
assert(vim.deep_equal(vim.fn.readfile(up_txt, "b"), up_lines), "the text was regenerated in the current format")
local anchors_new = vim.json.decode(table.concat(vim.fn.readfile(D.dir .. "up/txt/.anchors.json"), "\n"))
assert(type(anchors_new.v) == "number" and anchors_new.pages["p/q"].sec, "new anchors carry a version")
-- it is already up to date, and it is only attempted once
write(up_txt, "OTRO")
D.mem[D.dir .. "up/txt/.anchors.json"] = nil
write(D.dir .. "up/txt/.anchors.json", '{"p/q":{}}')
D.entries("up")
vim.wait(300, function()
  return false
end, 10)
assert(table.concat(vim.fn.readfile(up_txt), "\n") == "OTRO", "no retry in the same session")

-- upgrade does not start a second dump if one is already running: new doc (no `tried`), so `dumping` is the only guard
setup_doc("up2", V1, "p/q#sec")
write(D.dir .. "up2/.offline", "")
dump_sync("up2")
write(D.dir .. "up2/txt/.anchors.json", '{"p/q":{}}')
D.mem[D.dir .. "up2/txt/.anchors.json"] = nil
local real_dump, dump_calls = D.dump, 0
D.dump = function(...)
  dump_calls = dump_calls + 1
  return real_dump(...)
end
D.dump("up2") -- dump in progress (count 1)
D.entries("up2")
assert(dump_calls == 1, "upgrade must not start another dump: " .. dump_calls)
wait(function()
  return pcall(function()
    assert(vim.json.decode(table.concat(vim.fn.readfile(D.dir .. "up2/txt/.anchors.json"), "\n")).v)
  end)
end)
D.dump = real_dump
-- .anchors.json with the current version but no `pages` does not raise an error on open
local av = vim.json.decode(table.concat(vim.fn.readfile(D.dir .. "up/txt/.anchors.json"), "\n")).v
write(D.dir .. "up/txt/.anchors.json", vim.json.encode({ v = av }))
D.mem[D.dir .. "up/txt/.anchors.json"] = nil
assert(pcall(D.entries, "up"))

-- (y) big pages: only the section of the entry is shown, F shows the full page
local Rr = require("devdocs.render")
local BIG = '<h1 id="top">Top</h1><p>intro</p>'
  .. '<h2 id="a">A</h2><p>a1</p><h3 id="a1">A1</h3><p>x</p><pre data-language="bash"># shell comment\nls</pre><p>tail</p>'
  .. '<h2 id="b">B</h2><p>b1</p><p>b2</p>'
local blines, banchors = Rr.render(BIG)
local function sec(id, max)
  local f, l = Rr.section(blines, banchors[id], max or 1000)
  return vim.list_slice(blines, f, l)
end
local sa, sa1, sb = sec("a"), sec("a1"), sec("b")
assert(sa[1]:find("## A", 1, true) and table.concat(sa, "\n"):find("A1", 1, true), "a heading includes its subsections")
assert(table.concat(sa, "\n"):find("# shell comment", 1, true), "a `# comment` inside a code fence is not a heading")
assert(not table.concat(sa, "\n"):find("## B", 1, true), "the section ends before the next heading of the same level")
assert(
  sa1[1]:find("### A1", 1, true) and not table.concat(sa1, "\n"):find("## B", 1, true),
  "a subsection ends at the next ##"
)
assert(sb[#sb] ~= nil and table.concat(sb, "\n"):find("b2", 1, true), "the last section runs to the end of the page")
assert(#sec("a", 3) == 3, "the section is capped to max lines")
-- a nested fence: a "```lua" line inside a 4-backtick block must not close it
local nest, nanch = Rr.render(
  '<h2 id="n">N</h2><pre data-language="markdown">```lua\n# not heading\n```</pre><p>after</p><h2 id="m">M</h2>'
)
local nf, nl = Rr.section(nest, nanch.n, 1000)
local ntext = table.concat(vim.list_slice(nest, nf, nl), "\n")
assert(
  ntext:find("# not heading", 1, true) and ntext:find("after", 1, true) and not ntext:find("## M", 1, true),
  "nested fences: " .. ntext
)
assert(
  Rr.section({ "plain", "text", "## H" }, 1, 10) ~= nil
    and select(2, Rr.section({ "plain", "text", "## H" }, 1, 10)) == 2,
  "without a heading it stops before the next heading"
)

setup_doc("big", BIG, "p/q#a1")
dump_sync("big")
D.setup({ dir = data, section_lines = 5 }) -- the test page has more lines than this
D.entries("big") -- opens the first entry (the stub picks items[1])
local bb = docbuf()
local shown = vim.api.nvim_buf_get_lines(bb, 0, -1, false)
assert(vim.deep_equal(shown, sec("a1", 5)), "only the section is shown: " .. vim.inspect(shown))
local fmap = vim.fn.maparg("F", "n", false, true)
assert(fmap.buffer == 1 and fmap.callback, "F is mapped in the viewer when a section is shown")
assert(vim.wo.winbar:find("Section of a", 1, true) and vim.wo.winbar:find("F: full page", 1, true), "winbar hint")
fmap.callback()
local full = vim.api.nvim_buf_get_lines(docbuf(), 0, -1, false)
assert(vim.deep_equal(full, blines), "F shows the full page")
assert(vim.fn.maparg("F", "n", false, true).callback == nil, "no F map on a full page")
-- S: search another section of the same doc from inside the viewer (also on a full page), with the hint line
local fb = docbuf()
assert(vim.b[fb].devdocs_slug == "big", "the viewer remembers its doc")
local smap = vim.fn.maparg("S", "n", false, true)
assert(smap.buffer == 1 and smap.callback, "S is mapped in the viewer")
assert(vim.wo.winbar:find("S: search this doc", 1, true), "the hint mentions S: " .. vim.wo.winbar)
assert(not vim.wo.winbar:find("F: full page", 1, true), "no F in the hint of a full page")
local searched
local real_entries_fn = D.entries
D.entries = function(sl)
  searched = sl
end
smap.callback()
D.entries = real_entries_fn
assert(searched == "big", "S searches the entries of the doc being read: " .. tostring(searched))
-- the preview uses the same section
local pl, pline = require("devdocs.reader").local_page("big", { path = "p/q#a1", name = "A1" })
assert(vim.deep_equal(pl, sec("a1", 5)) and pline == 1, "the preview shows the section too")
-- stale anchor beyond the end of the page, and an entry without a fragment
local afile = D.dir .. "big/txt/.anchors.json"
local adata = vim.json.decode(table.concat(vim.fn.readfile(afile), "\n"))
adata.pages["p/q"].a1 = 9999
write(afile, vim.json.encode(adata))
D.mem[afile] = nil
local ok_stale, stale = pcall(require("devdocs.reader").local_page, "big", { path = "p/q#a1", name = "A1" })
assert(ok_stale and #stale == #blines, "a stale anchor shows the page as it is, without raising")
local nofrag = require("devdocs.reader").local_page("big", { path = "p/q", name = "Q" })
assert(#nofrag == 5, "no fragment on a big page: its first lines, capped: " .. #nofrag)
-- the db.json path (no dumped text) cuts as well, for the viewer and for the preview
dump_sync("big") -- restores the anchors
os.remove(afile)
D.mem[afile] = nil
D.entries("big")
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(docbuf(), 0, -1, false), sec("a1", 5)), "db.json path: viewer cut")
assert(
  vim.deep_equal(require("devdocs.reader").local_page("big", { path = "p/q#a1", name = "A1" }), sec("a1", 5)),
  "db.json path: preview cut"
)
-- setup validates its options
assert(not pcall(D.setup, { section_lines = "800" }), "a non-numeric section_lines must fail in setup")
-- an entry deep in a page that is NOT cut lands at the top of the window (regression: the entry sat at the bottom)
local TALL = {}
for i = 1, 150 do
  TALL[#TALL + 1] = "<p>line " .. i .. "</p>"
end
setup_doc("tall", table.concat(TALL) .. '<h2 id="deep">Deep</h2><p>end</p>', "p/q#deep")
D.setup({ dir = data }) -- default section_lines: the page is not cut
D.entries("tall")
local _, tw = docbuf()
vim.cmd("redraw")
local tview = vim.api.nvim_win_call(tw, vim.fn.winsaveview)
assert(tview.topline == tview.lnum, "the entry heading is the first visible line: " .. vim.inspect(tview))
-- the hint goes away with the viewer: another buffer in that window shows the window's own winbar again
assert(vim.wo[tw].winbar:find("S: search", 1, true), "the viewer set its hint")
vim.api.nvim_win_set_buf(tw, vim.api.nvim_create_buf(false, true))
assert(
  not vim.wo[tw].winbar:find("S: search", 1, true),
  "the hint does not stay on other buffers: " .. vim.wo[tw].winbar
)
-- section_lines = 0 turns it off
D.setup({ dir = data, section_lines = 0 })
D.entries("big")
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(docbuf(), 0, -1, false), blines), "0 disables sections")
D.setup({ dir = data })

-- (s) entities: a single pass, invalid ranges left intact, invisible characters removed
local R = function(h)
  return table.concat(D.render(h), "\n")
end
assert(R("<p>&copy; &ndash; &mdash; &hellip; &reg; &trade; &times;</p>"):find("© – — … ® ™ ×", 1, true))
assert(R("<p>&#65;&#x42;&#X43;</p>"):find("ABC", 1, true), "decimal, hex and uppercase X")
assert(not R("<p>&#8203;x</p>"):find("\226\128\139", 1, true), "&#8203; is also removed")
assert(R("<p>&#38;lt;</p>"):find("&lt;", 1, true), "decoded only ONCE")
assert(R("<p>&amp;lt;</p>"):find("&lt;", 1, true))
for _, bad in ipairs({ "&#0;", "&#xD800;", "&#x110000;", "&zzz;" }) do
  assert(R("<p>" .. bad .. "</p>"):find(bad, 1, true), bad .. " is left as is")
end
local inv = R("<p>a\239\187\191b\226\128\139c</p><pre>d\239\187\191e\226\128\139f</pre>")
assert(
  inv:find("abc", 1, true) and inv:find("def", 1, true),
  "FEFF/200B also removed inside <pre>: " .. vim.inspect(inv)
)

-- (t) fences with a treesitter language
local function fence(h)
  return table.concat(D.render(h), "\n")
end
assert(fence('<pre data-language="python">x = 1</pre>'):find("```python\nx = 1\n```", 1, true))
assert(fence('<pre data-language="shell">ls</pre>'):find("```bash\n", 1, true))
assert(fence('<pre data-language="js">a</pre>'):find("```javascript\n", 1, true))
assert(fence('<pre data-language="none">a</pre>'):find("```\na\n```", 1, true), "none -> no language")
assert(fence("<pre>a</pre>"):find("```\na\n```", 1, true), "no data-language -> no language")
assert(
  fence('<pre data-language="c">a ``` b</pre>'):find("````c\n", 1, true),
  "the fence outlasts the backticks in the content"
)
assert(fence('<pre data-language="x y;z">a</pre>'):find("```xyz\n", 1, true), "the language is sanitized")

-- (u) preview: local only, no network; with local text it paints the page and positions the fragment
setup_doc("pv", V1, "p/q#sec")
dump_sync("pv")
local curl_called = false
local real_system = vim.system
vim.system = function(...)
  curl_called = true
  return real_system(...)
end
D.pick = function(o)
  captured = o
end
D.entries("pv")
local entry_item = captured.items[1]
local prev = { lines = nil, hl = nil, loc = false }
local ctx = {
  item = entry_item,
  preview = {
    reset = function() end,
    set_lines = function(_, l)
      prev.lines = l
    end,
    highlight = function(_, o)
      prev.hl = o.ft
    end,
    loc = function()
      prev.loc = true
    end,
  },
}
captured.preview(ctx)
local want, wanchors = D.render(V1)
assert(vim.deep_equal(prev.lines, want) and prev.hl == "markdown", "the preview paints the page as markdown")
assert(entry_item.pos and entry_item.pos[1] == wanchors.sec and prev.loc, "positions the cursor at the #fragment")
-- no local text and no db.json in memory: warning, no curl and no db.json read from disk
write(D.dir .. "nolocal/index.json", vim.json.encode({ entries = { { name = "N", type = "t", path = "a" } } }))
write(D.dir .. "nolocal/db.json", vim.json.encode({ a = "<p>x</p>" }))
write(D.dir .. "nolocal/.offline", "")
D.entries("nolocal")
prev.lines = nil
captured.preview({ item = captured.items[1], preview = ctx.preview })
assert(prev.lines and #prev.lines == 1 and prev.lines[1]:find("Download", 1, true), vim.inspect(prev.lines))
assert(D.mem[D.dir .. "nolocal/db.json"] == nil, "the preview does not decode db.json from disk")
assert(not curl_called, "the preview does not touch the network")
vim.system = real_system

-- (x) entry point: the :DevDocs command, its dispatch, completion, and the `ttl` option
vim.cmd.runtime("plugin/devdocs.lua")
assert(vim.fn.exists(":DevDocs") == 2, "plugin/devdocs.lua must register :DevDocs")
assert(vim.tbl_contains(vim.fn.getcompletion("DevDocs re", "cmdline"), "remove"), "subcommand completion")
write(D.dir .. "cc/.offline", "")
assert(vim.tbl_contains(D.cmdcomplete("", "DevDocs remove "), "cc"), "remove completes downloaded docs")
local calls = {}
local real = { remove = D.remove, grep = D.grep, docs = D.docs, entries = D.entries, download = D.download }
D.remove, D.grep, D.docs, D.entries, D.download =
  function(s)
    calls[#calls + 1] = "remove:" .. tostring(s)
  end, function(s)
    calls[#calls + 1] = "grep:" .. tostring(s)
  end, function()
    calls[#calls + 1] = "docs"
  end, function(s)
    calls[#calls + 1] = "entries:" .. tostring(s)
  end, function(s)
    calls[#calls + 1] = "download:" .. tostring(s)
  end
for _, a in ipairs({ "remove x", "grep y", "", "python~3.12", "update z", "download" }) do
  D.command({ args = a })
end
vim.cmd("DevDocs remove viacmd") -- through the real user command registered by plugin/devdocs.lua
D.remove, D.grep, D.docs, D.entries, D.download = real.remove, real.grep, real.docs, real.entries, real.download
assert(
  vim.deep_equal(
    calls,
    { "remove:x", "grep:y", "docs", "entries:python~3.12", "download:z", "download:nil", "remove:viacmd" }
  ),
  vim.inspect(calls)
)
-- ttl: a cached (not downloaded) JSON older than `ttl` is fetched again; a fresh one is not
local fetched = {}
local real_system = vim.system
vim.system = function(cmd)
  fetched[#fetched + 1] = cmd[1]
  return {}
end
write(D.dir .. "ttl1/index.json", '{"entries":[]}')
D.setup({ dir = data, ttl = 3600 })
D.entries("ttl1") -- brand-new file, ttl 3600: served from disk
assert(#fetched == 0, "a fresh file must not be fetched")
write(D.dir .. "ttl2/index.json", '{"entries":[]}')
D.setup({ dir = data, ttl = 0 })
D.entries("ttl2") -- ttl 0: always expired
vim.system = real_system
assert(fetched[1] == "curl", "setup({ ttl }) must be used: " .. vim.inspect(fetched))
D.setup({ dir = data })
-- a relative dir is made absolute
D.setup({ dir = "relative/dir" })
assert(vim.startswith(D.dir, "/"), D.dir)
D.setup({ dir = data })

-- (z) the preview asks for the same page on every cursor move: it is read / rendered once, not once per move
do
  local Rd, Rr = require("devdocs.reader"), require("devdocs.render")
  local function entry(frag)
    return { path = "p/q#" .. frag, name = frag }
  end
  local html = '<h1 id="a">A</h1><p>first</p><h2 id="b">B</h2><p>x</p><h2 id="c">C</h2>'
  setup_doc("memo", html, "p/q#a")
  Rd.open("memo", entry("a")) -- loads db.json into mem and renders the page (db.json route)
  local renders, real_render = 0, Rr.render
  Rr.render = function(h)
    renders = renders + 1
    return real_render(h)
  end
  for _, f in ipairs({ "a", "b", "c", "b" }) do
    assert(Rd.local_page("memo", entry(f)), "db route: page for " .. f)
  end
  assert(renders == 0, "db route: the page the viewer rendered is reused: " .. renders)
  -- another page (or another db.json) is rendered again, once
  D.mem[D.dir .. "memo/db.json"] = { ["p/q"] = '<h1 id="a">A</h1><p>second</p>' }
  local fresh = Rd.local_page("memo", entry("a"))
  assert(table.concat(fresh, "\n"):find("second", 1, true) and renders == 1, "a new db.json invalidates: " .. renders)
  Rd.local_page("memo", entry("a"))
  assert(renders == 1, "and is then reused")
  -- two pages of the same db.json: each one shows its own text (the cache is keyed by page too)
  D.mem[D.dir .. "memo/db.json"] = { ["p/q"] = "<p>page q</p>", ["p/r"] = "<p>page r</p>" }
  local pq = Rd.local_page("memo", { path = "p/q", name = "q" })
  local pr = Rd.local_page("memo", { path = "p/r", name = "r" })
  assert(table.concat(pq, "\n"):find("page q", 1, true) and table.concat(pr, "\n"):find("page r", 1, true), "per page")
  Rr.render = real_render
  -- the dumped text route: one readfile for any number of entries of the page
  setup_doc("memo", html, "p/q#a")
  D.mem[D.dir .. "memo/db.json"] = nil
  dump_sync("memo")
  local reads, real_readfile = 0, vim.fn.readfile
  vim.fn.readfile = function(...)
    reads = reads + 1
    return real_readfile(...)
  end
  for _, f in ipairs({ "a", "b", "c", "b" }) do
    assert(Rd.local_page("memo", entry(f)), "text route: page for " .. f)
  end
  assert(reads == 1, "text route: one read for the same page: " .. reads)
  -- a new dump (update) replaces the anchors table: the page is read again and its new text shows
  setup_doc("memo", html:gsub("first", "changed"), "p/q#a")
  dump_sync("memo")
  assert(table.concat(Rd.local_page("memo", entry("a")), "\n"):find("changed", 1, true), "a new dump invalidates")
  vim.fn.readfile = real_readfile
end

-- (aa) the preview of a page that the viewer shows whole (under section_lines) is still cut to its section
do
  local Rd = require("devdocs.reader")
  local paras = {}
  for i = 1, 300 do
    paras[#paras + 1] = "<p>filler " .. i .. "</p>"
  end
  local body = {}
  for i = 1, 200 do -- a long section: longer than the preview limit
    body[#body + 1] = "<p>body " .. i .. "</p>"
  end
  setup_doc(
    "pv2",
    table.concat(paras) .. '<h2 id="deep">Deep</h2>' .. table.concat(body) .. '<h2 id="next">Next</h2>',
    "p/q#deep"
  )
  dump_sync("pv2")
  D.setup({ dir = data }) -- default section_lines (800): this 600-line page is not cut for the viewer
  local real_pick = D.pick
  D.pick = function(o)
    captured = o
  end
  D.entries("pv2")
  local shown
  captured.preview({
    item = captured.items[1],
    preview = {
      reset = function() end,
      set_lines = function(_, l)
        shown = l
      end,
      highlight = function() end,
      loc = function() end,
    },
  })
  D.pick = real_pick
  assert(shown and #shown <= 150, "the preview of a big page is capped: " .. tostring(shown and #shown))
  local joined = table.concat(shown, "\n")
  assert(
    joined:find("## Deep", 1, true) and joined:find("body 1", 1, true) and not joined:find("## Next", 1, true),
    "its section"
  )
  local whole = Rd.local_page("pv2", captured.items[1].entry)
  assert(#whole > 150, "without a limit (the viewer) the page is whole: " .. #whole)
  D.setup({ dir = data, section_lines = 100 }) -- a smaller section_lines wins over the preview limit
  assert(#Rd.local_page("pv2", captured.items[1].entry, 150) <= 100, "section_lines is the ceiling")
  D.setup({ dir = data })
  -- the db.json route (no dumped text) honours the limit as well
  os.remove(D.dir .. "pv2/txt/.anchors.json")
  D.mem[D.dir .. "pv2/txt/.anchors.json"] = nil
  D.mem[D.dir .. "pv2/db.json"] = vim.json.decode(table.concat(vim.fn.readfile(D.dir .. "pv2/db.json"), "\n"))
  local viadb = Rd.local_page("pv2", captured.items[1].entry, 150)
  assert(viadb and #viadb == 150, "db route: preview limit: " .. tostring(viadb and #viadb))
  D.setup({ dir = data })
end

-- (bb) renderer polish found by rendering whole real docs
do
  local Rr = require("devdocs.render")
  local function r(html)
    return table.concat((Rr.render(html)), "\n")
  end
  assert(Rr.FORMAT >= 3, "output changed: dumps made before must regenerate")
  -- named punctuation (SQLite) and the soft hyphen
  local e = r("<p>&lsqb;expr&rsqb; &lpar;x&rpar; a&shy;b &rarr; &le;</p>")
  assert(e:find("[expr] (x) ab → ≤", 1, true), "entities: " .. e)
  -- site-specific fence names resolve to a parser name
  for from, to in pairs({
    markup = "html",
    template = "html",
    md = "markdown",
    yml = "yaml",
    psql = "sql",
    ["js-nolint"] = "javascript",
  }) do
    local f = r('<pre data-language="' .. from .. '">x</pre>')
    assert(f:find("```" .. to .. "\n", 1, true), from .. " -> " .. to .. ": " .. f)
  end
  assert(not r('<pre data-language="plaintext">x</pre>'):find("```plaintext", 1, true), "plaintext is no language")
  -- the newline before </pre> is not a blank line inside the fence
  local lines = Rr.render('<pre data-language="css">width: 1px;\n</pre>')
  local close
  for i, l in ipairs(lines) do
    if l == "```" and i > 1 and lines[i - 1] == "width: 1px;" then
      close = i
    end
  end
  assert(close, "no blank line before the closing fence: " .. vim.inspect(lines))
  -- one space after the hashes, even when the heading text starts with a space
  assert(
    r("<h2> SELECT</h2>"):find("\n## SELECT") or r("<h2> SELECT</h2>"):find("^## SELECT"),
    "heading: " .. r("<h2> SELECT</h2>")
  )
  -- an SVG diagram with text says it is missing; an icon vanishes; script and style still go
  local d = r("<p>a</p><svg><text>NATURAL</text><text>LEFT</text></svg><p>b</p>")
  assert(d:find("_(diagram not shown)_", 1, true) and not d:find("NATURAL", 1, true), "diagram: " .. d)
  local icon = r('<p>a</p><svg><path d="M0"/></svg><p>b</p>')
  assert(not icon:find("diagram", 1, true) and icon:find("a", 1, true) and icon:find("b", 1, true), "icon: " .. icon)
  assert(not r("<p>a</p><script>evil()</script><style>.x{}</style>"):find("evil", 1, true), "script and style")
end

print("devdocs: all tests passed")

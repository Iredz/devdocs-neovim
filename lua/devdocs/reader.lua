--- Reading a page: the viewer buffer, the dumped text (`txt/`) and the automatic upgrade of old dumps.
local C = require("devdocs.core")
local R = require("devdocs.render")

local Rd = {}

--- Shows `lines` in the DevDocs viewer split (reusing it when it is already open).
---@param title string
---@param lines string[]
---@param line? integer  Line to scroll to (anchor of the entry).
---@param opts { slug: string, total?: integer, full?: fun() }  `slug`: doc being read (for `S`). `total` and `full`:
---  set when only a section of a big page is shown (`total` = lines of the whole page, `full` loads it).
function Rd.show(title, lines, line, opts)
  local win
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.b[vim.api.nvim_win_get_buf(w)].devdocs then
      win = w
    end
  end
  if not win then
    vim.cmd("botright vsplit")
    win = vim.api.nvim_get_current_win()
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.diagnostic.enable(false, { bufnr = buf }) -- generated document: markdown linters (MD012/MD013) do not apply
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "markdown"
  vim.bo[buf].modifiable = false
  vim.b[buf].devdocs = true
  vim.b[buf].devdocs_slug = opts.slug
  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, desc = "Close DevDocs" })
  vim.keymap.set("n", "S", function() -- jump to another section of the same doc without starting from scratch
    require("devdocs").entries(opts.slug)
  end, { buffer = buf, desc = "Search this doc" })
  local hint = "S: search this doc · q: close"
  if opts.full then
    vim.keymap.set("n", "F", opts.full, { buffer = buf, desc = "Show the full page" })
    hint = ("Section of a %d-line page · F: full page · "):format(opts.total) .. hint
  end
  vim.api.nvim_win_set_buf(win, buf)
  -- The hint lives in the window's winbar: always visible, whatever line the entry lands on. Neovim puts the
  -- window's own winbar back by itself when the window shows another buffer.
  vim.wo[win].winbar = hint
  pcall(vim.api.nvim_buf_set_name, buf, "devdocs://" .. title) -- after the swap the old buffer is already wiped
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.api.nvim_set_current_win(win)
  if line then
    vim.api.nvim_win_set_cursor(win, { line, 0 })
    vim.cmd("normal! zt")
  end
end

--- Contents of the doc's `.anchors.json` (`{ v = FORMAT, pages = {...} }`), or nil if missing or unreadable.
--- Cached in `mem`.
---@param slug string
---@return table|nil
function Rd.load_anchors(slug)
  local ap = C.anchors_path(slug)
  if C.mem[ap] then
    return C.mem[ap]
  end
  local ok, a = pcall(C.read_json, ap) -- read directly, NOT with `cached`: its TTL would try the network and delete it
  if ok and type(a) == "table" then
    C.mem[ap] = a
    return a
  end
end

-- The last page that was read or rendered. The preview asks for the same page on every cursor move (entries of a
-- doc often share one page), and reading it from disk or rendering its HTML costs from 7 to 150 ms each time.
-- `src` is the table the page comes from (the doc's anchors or its db.json): they are replaced, never edited, when a
-- doc is downloaded, updated or removed (`mem` entries are dropped), so a different table is the invalidation. It is
-- held weakly so that this cache never keeps a big db.json alive after `open` released it.
local last = { src = setmetatable({}, { __mode = "v" }) }

---@param src table  where the page comes from
---@param page string
---@param load fun(): string[]|nil, table<string, integer>|nil
local function memo(src, page, load)
  if last.src[1] ~= src or last.page ~= page then
    last.lines, last.anchors = load()
    last.src[1], last.page = src, page
    if not last.lines then -- nothing usable: try again next time
      last.page = nil
    end
  end
  return last.lines, last.anchors
end

--- Lines and anchors of a page from the dumped text (`txt/`), or nil when it is not usable: doc never dumped,
--- dump from another format version, invalid page path or unreadable file. Callers then fall back to db.json.
--- shortcut: with two Neovim instances, one can keep stale anchors in `mem` after an Update in the other.
---@param slug string
---@param page string
---@return string[]|nil lines, table<string, integer>|nil anchors
function Rd.from_text(slug, page)
  if not C.safe_page(page) then
    return
  end
  local a = Rd.load_anchors(slug)
  if not a or a.v ~= R.FORMAT then -- no anchors, or another format: `open` uses db.json and `upgrade` regenerates
    return
  end
  return memo(a, slug .. "/" .. page, function()
    -- "b" keeps the final empty line of render() and does not touch CRs
    local ok, lines = pcall(vim.fn.readfile, C.dir .. slug .. "/txt/" .. page .. ".md", "b")
    if ok then
      return lines, (a.pages or {})[page] or {}
    end
  end)
end

--- Cuts a big page down to the section that starts at `line` (see `render.section`): a page with thousands of
--- lines is slow to highlight, and a doc like Lua keeps all its entries in a single page.
---@param lines string[]
---@param line? integer
---@param limit? integer  smaller than `section_lines` for the preview, which only needs what fits in its window
---@return string[] lines, integer|nil line, boolean narrowed
local function narrow(lines, line, limit)
  if C.section_lines <= 0 then -- narrowing is off
    return lines, line, false
  end
  local cap = math.min(limit or math.huge, C.section_lines)
  if #lines <= cap then
    return lines, line, false
  end
  if not line then -- entry without a fragment on a big page: its beginning (capped), never the whole page
    return vim.list_slice(lines, 1, cap), 1, true
  elseif line > #lines then -- stale anchor (see `from_text`): show the page as it is
    return lines, nil, false
  end
  local first, last = R.section(lines, line, cap)
  return vim.list_slice(lines, first, last), 1, true
end

--- Lines and fragment line of an entry ONLY if they are already local (dumped text, or a db.json already in `mem`):
--- it never touches the network nor decodes db.json from disk (the preview runs on every cursor move).
---@param slug string
---@param entry table
---@param limit? integer  most lines to return for a big page (see `narrow`)
---@return string[]|nil lines, integer|nil line
function Rd.local_page(slug, entry, limit)
  local page, frag = entry.path:match("^([^#]*)#?(.*)$")
  local lines, anchors = Rd.from_text(slug, page)
  if lines then
    return narrow(lines, anchors[frag], limit)
  end
  local db = C.mem[C.dir .. slug .. "/db.json"]
  if db and db[page] then
    local l, a = memo(db, page, function()
      return R.render(db[page])
    end)
    return narrow(l, a[frag], limit)
  end
end

--- Shows a page in the viewer: the whole page, or only the entry's section when the page is big.
local function display(slug, entry, lines, line, full)
  local title = slug .. " / " .. entry.name
  local shown, at, cut = lines, line, false
  if not full then
    shown, at, cut = narrow(lines, line)
  end
  Rd.show(title, shown, at, {
    slug = slug,
    total = cut and #lines or nil,
    full = cut and function()
      display(slug, entry, lines, line, true)
    end or nil,
  })
end

--- Regenerates in the background the dumped text of a downloaded doc if it has an old format.
---@param slug string
function Rd.upgrade(slug)
  local M = require("devdocs")
  if C.tried[slug] or C.dumping[slug] or C.busy[slug] or not C.downloaded(slug) then
    return
  end
  if not vim.uv.fs_stat(C.dir .. slug .. "/txt") then
    return -- never dumped: nothing to upgrade
  end
  local a = Rd.load_anchors(slug)
  if a and a.v == R.FORMAT then
    return
  end
  C.tried[slug] = true
  M.dump(slug)
end

--- Opens an index entry in the viewer.
---@param slug string
---@param entry table  `{ name, type, path }` from the doc's index.json.
function Rd.open(slug, entry)
  local page, frag = entry.path:match("^([^#]*)#?(.*)$")
  local lines, anchors = Rd.from_text(slug, page) -- no need to decode the whole db.json (119-224 ms, tens of MB)
  if lines then
    return display(slug, entry, lines, anchors[frag])
  end
  local dbp = C.dir .. slug .. "/db.json"
  C.cached(dbp, C.CDN .. slug .. "/db.json", function(db)
    if C.last_db and C.last_db ~= dbp then -- keep only the db.json of the last opened doc in memory
      C.mem[C.last_db] = nil
    end
    C.last_db = dbp
    if not db[page] then
      return C.err("page not found: " .. page)
    end
    local lines2, anchors2 = memo(db, page, function()
      return R.render(db[page])
    end)
    display(slug, entry, lines2, anchors2[frag])
  end)
end

return Rd

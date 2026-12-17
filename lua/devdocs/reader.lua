--- Reading a page: the viewer buffer, the dumped text (`txt/`) and the automatic upgrade of old dumps.
local C = require("devdocs.core")
local R = require("devdocs.render")

local Rd = {}

--- Shows `lines` in the DevDocs viewer split (reusing it when it is already open).
---@param title string
---@param lines string[]
---@param line? integer  Line to scroll to (anchor of the entry).
function Rd.show(title, lines, line)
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
  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, desc = "Close DevDocs" })
  vim.api.nvim_win_set_buf(win, buf)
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
  local anchors = a.pages or {}
  -- "b" keeps the final empty line of render() and does not touch CRs
  local ok, lines = pcall(vim.fn.readfile, C.dir .. slug .. "/txt/" .. page .. ".md", "b")
  if not ok then
    return
  end
  return lines, anchors[page] or {}
end

--- Lines and fragment line of an entry ONLY if they are already local (dumped text, or a db.json already in `mem`):
--- it never touches the network nor decodes db.json from disk (the preview runs on every cursor move).
---@param slug string
---@param entry table
---@return string[]|nil lines, integer|nil line
function Rd.local_page(slug, entry)
  local page, frag = entry.path:match("^([^#]*)#?(.*)$")
  local lines, anchors = Rd.from_text(slug, page)
  if lines then
    return lines, anchors[frag]
  end
  local db = C.mem[C.dir .. slug .. "/db.json"]
  if db and db[page] then
    local l, a = R.render(db[page])
    return l, a[frag]
  end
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
    return Rd.show(slug .. " / " .. entry.name, lines, anchors[frag])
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
    local lines2, anchors2 = R.render(db[page])
    Rd.show(slug .. " / " .. entry.name, lines2, anchors2[frag])
  end)
end

return Rd

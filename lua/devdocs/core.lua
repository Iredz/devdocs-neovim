--- Shared state and low-level helpers used by every devdocs module.
--- This file must stay free of UI code: the dump child process (`dump.lua`) loads it too.
local C = {}

C.DOCS = "https://devdocs.io/docs.json"
C.CDN = "https://documents.devdocs.io/"

--- Default options; override them with `require("devdocs").setup({...})`.
C.defaults = {
  --- Where docs are stored: `<dir>/docs.json` and `<dir>/<slug>/{index.json,db.json,txt/}`.
  dir = vim.fn.stdpath("data") .. "/devdocs",
  --- Seconds before a cached (not downloaded) JSON file is fetched again.
  ttl = 30 * 24 * 3600,
  --- Pages longer than this many lines open (and preview) only the section of the entry, because highlighting
  --- thousands of lines is slow. Press `F` in the viewer for the full page. 0 always shows full pages.
  section_lines = 800,
}

--- Data directory, always with a trailing slash.
C.dir = nil
C.ttl = C.defaults.ttl
C.section_lines = C.defaults.section_lines

--- Sets the data directory (`~` is expanded, a trailing slash is added).
---@param path string
function C.set_dir(path)
  -- absolute (a relative dir would follow every `:cd`), `~` expanded, one trailing slash
  C.dir = vim.fs.normalize(vim.fn.fnamemodify(path, ":p")):gsub("/+$", "") .. "/"
end
C.set_dir(C.defaults.dir)

-- In-memory state. Everything is keyed by slug or by absolute file path.
C.mem = {} -- decoded JSON files, by path
C.waiting = {} -- callbacks waiting for a download that is already running, by path
C.busy = {} -- slugs being downloaded
C.dumping = {} -- slugs whose text dump is running
C.tried = {} -- slugs whose text was already regenerated (or tried) in this session
C.last = nil -- last slug used with entries/grep
C.last_db = nil -- path of the only db.json kept decoded in `mem`

--- Reports an error to the user.
---@param msg string
function C.err(msg)
  vim.notify("devdocs: " .. msg, vim.log.levels.ERROR)
end

--- Returns the snacks.nvim global, loading it if the user lazy-loads it; nil when it is not installed.
---@return table|nil
function C.snacks()
  if not _G.Snacks then
    pcall(require, "snacks")
  end
  return _G.Snacks and _G.Snacks.picker and _G.Snacks or nil
end

C.NO_SNACKS = "snacks.picker is not available (install folke/snacks.nvim)"

--- Reports information to the user.
---@param msg string
function C.info(msg)
  vim.notify("devdocs: " .. msg)
end

--- A slug becomes a directory name, so it can never be "", "." or "..": `remove` would delete the whole data dir.
---@param slug any
---@return boolean
function C.valid(slug)
  return type(slug) == "string" and slug:match("^[%w_][%w_.~+-]*$") ~= nil and not slug:find("..", 1, true)
end

--- A page name comes from the CDN and ends up as a file path: no part may escape the directory.
---@param page string
---@return boolean
function C.safe_page(page)
  if page:sub(1, 1) == "/" then
    return false
  end
  for _, part in ipairs(vim.split(page, "/", { plain = true })) do
    if part == "" or part == "." or part == ".." then
      return false
    end
  end
  return true
end

--- Reads and decodes a JSON file. Raises on a missing or invalid file.
---@param path string
function C.read_json(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("*a")
  f:close()
  return vim.json.decode(s)
end

--- True when the doc was downloaded on purpose (it never expires and never touches the network).
---@param slug string
---@return boolean
function C.downloaded(slug)
  return vim.uv.fs_stat(C.dir .. slug .. "/.offline") ~= nil
end

--- Single definition of the path (and `mem` key) of the anchors file: open, dump, remove and download use it.
---@param slug string
---@return string
function C.anchors_path(slug)
  return C.dir .. slug .. "/txt/.anchors.json"
end

local function pinned(path)
  return vim.uv.fs_stat(vim.fs.dirname(path) .. "/.offline") ~= nil
end

--- Passes the JSON at `path` to `cb` (memory cache > disk > network).
--- Without network, an expired copy is used if there is one.
---@param path string
---@param url string
---@param cb fun(data: table)
function C.cached(path, url, cb)
  local mem = C.mem
  if mem[path] then
    return cb(mem[path])
  end
  local st = vim.uv.fs_stat(path)
  local function done()
    local ok, data = pcall(C.read_json, path)
    if not ok then -- corrupt cache: delete it so the next call downloads it again
      os.remove(path)
      return C.err("invalid cache file, try again")
    end
    mem[path] = data
    cb(data)
  end
  if st and (pinned(path) or os.time() - st.mtime.sec < C.ttl) then
    return done()
  end
  if C.waiting[path] then -- a download is already running
    return table.insert(C.waiting[path], cb)
  end
  C.waiting[path] = { cb }
  C.info("downloading " .. url)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.system(
    { "curl", "-fsSL", "--compressed", "-o", path .. ".part", url },
    {},
    vim.schedule_wrap(function(o)
      local cbs = C.waiting[path]
      C.waiting[path] = nil
      if o.code == 0 then
        os.rename(path .. ".part", path)
      else
        os.remove(path .. ".part")
        if not st then
          return C.err("could not download " .. url)
        end
      end
      for _, f in ipairs(cbs) do
        local ok, data = pcall(C.read_json, path)
        if not ok then
          os.remove(path)
          return C.err("invalid cache file, try again")
        end
        mem[path] = data
        f(data)
      end
    end)
  )
end

return C

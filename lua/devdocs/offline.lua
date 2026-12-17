--- Offline docs: download, text dump, removal, content search and slug completion.
--- Adds `dump`, `download`, `downloaded_slugs`, `remove`, `grep` and `complete` to the main module.
local C = require("devdocs.core")
local M = require("devdocs")

-- The child process that dumps db.json to text. Resolved from this file so it works wherever the plugin lives.
local DUMP_SCRIPT = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")) .. "/dump.lua"

--- Dumps every page of `slug` to text in `<slug>/txt/` using a separate Neovim (db.json can weigh 100 MB:
--- decoding it here would freeze the editor). `txt/` is replaced only if the child finished successfully.
---@param slug string
---@param cb? fun(ok: boolean)
function M.dump(slug, cb)
  if C.dumping[slug] then
    return
  end
  C.dumping[slug] = true
  M.refresh()
  local base = C.dir .. slug .. "/"
  vim.system(
    { vim.v.progpath, "--headless", "-l", DUMP_SCRIPT },
    { text = true, env = { DEVDOCS_DUMP = slug, DEVDOCS_DIR = C.dir } },
    vim.schedule_wrap(function(o)
      C.dumping[slug] = nil
      M.refresh()
      local function fail(msg)
        vim.fn.delete(base .. "txt.dl", "rf")
        C.err(msg)
        if cb then
          cb(false)
        end
      end
      if o.code ~= 0 then
        return fail("text dump of " .. slug .. " failed: " .. (o.stderr or ""))
      end
      vim.fn.delete(base .. "txt.old", "rf")
      local had = vim.uv.fs_stat(base .. "txt")
      -- rename does not replace a non-empty directory: the old one is moved aside first
      if had and not os.rename(base .. "txt", base .. "txt.old") then
        return fail("could not move txt/ aside")
      end
      if not os.rename(base .. "txt.dl", base .. "txt") then
        if had then
          os.rename(base .. "txt.old", base .. "txt")
        end
        return fail("could not activate the text of " .. slug)
      end
      C.mem[C.anchors_path(slug)] = nil -- the new anchors arrive together with the new text
      vim.fn.delete(base .. "txt.old", "rf")
      C.info("text search ready for " .. slug)
      if cb then
        cb(true)
      end
    end)
  )
end

--- Downloads (or updates) `slug` for offline use. Without an argument it asks which one.
---@param slug? string
function M.download(slug)
  if not slug then
    return M.docs(M.download)
  end
  if not C.valid(slug) then
    return C.err("invalid slug")
  end
  if C.busy[slug] or C.dumping[slug] then
    return C.info(slug .. " is already being downloaded")
  end
  C.busy[slug] = true
  M.refresh()
  local base = C.dir .. slug .. "/"
  vim.fn.mkdir(base, "p")
  local files = { "index.json", "db.json" }
  local function abort(msg)
    C.busy[slug] = nil
    for _, n in ipairs(files) do
      os.remove(base .. n .. ".dl")
    end
    M.refresh()
    C.err(msg)
  end
  -- Both files go to `.dl` and are renamed together at the end: if anything fails, the previous copy stays intact.
  -- (`.dl` and not `.part`, so it does not clash with the download done by `cached`.)
  local function fetch(i)
    local name = files[i]
    if not name then
      -- Until a new complete dump brings new anchors, pages open from the freshly downloaded db.json
      -- (the old text keeps serving grep). Text and anchors of different versions are never mixed.
      os.remove(C.anchors_path(slug))
      C.mem[C.anchors_path(slug)] = nil
      for _, n in ipairs({ "db.json", "index.json" }) do -- index last: never a new index with an old db
        if not os.rename(base .. n .. ".dl", base .. n) then
          return abort("could not save " .. n)
        end
        C.mem[base .. n] = nil
      end
      local f = io.open(base .. ".offline", "w")
      if not f then
        return abort("could not mark " .. slug .. " as downloaded")
      end
      f:close()
      C.busy[slug] = nil
      C.info(slug .. " downloaded, generating search text…")
      return M.dump(slug)
    end
    C.info("downloading " .. slug .. "/" .. name)
    vim.system(
      {
        "curl",
        "-fsSL",
        "--compressed",
        "--connect-timeout",
        "15",
        "--speed-limit",
        "1",
        "--speed-time",
        "60",
        "-o",
        base .. name .. ".dl",
        C.CDN .. slug .. "/" .. name,
      },
      {},
      vim.schedule_wrap(function(o)
        if o.code ~= 0 then
          return abort("could not download " .. slug .. "/" .. name)
        end
        -- db.json is not decoded here (it is big): only check that it looks like a JSON object (a proxy can
        -- return HTML with exit code 0). shortcut: it does not detect a JSON truncated in the middle.
        local ok
        if name == "index.json" then
          ok = pcall(C.read_json, base .. name .. ".dl")
        else
          local f = io.open(base .. name .. ".dl", "rb")
          if f then
            local first = f:read(1)
            f:seek("end", -2)
            ok = first == "{" and (f:read("*a") or ""):match("}%s*$") ~= nil
            f:close()
          end
        end
        if not ok then
          return abort("invalid file: " .. slug .. "/" .. name)
        end
        fetch(i + 1)
      end)
    )
  end
  fetch(1)
end

--- Slugs that were downloaded on purpose.
---@return string[]
function M.downloaded_slugs()
  local r = {}
  if not vim.uv.fs_stat(C.dir) then
    return r
  end
  for name, t in vim.fs.dir(C.dir) do
    if t == "directory" and C.downloaded(name) then
      r[#r + 1] = name
    end
  end
  return r
end

--- Deletes `slug` from disk (index, pages and text). Without an argument it asks which one.
---@param slug? string
function M.remove(slug)
  if not slug then
    return vim.ui.select(M.downloaded_slugs(), { prompt = "DevDocs: delete" }, function(s)
      if s then
        M.remove(s)
      end
    end)
  end
  if not C.valid(slug) then
    return C.err("invalid slug")
  end
  if C.busy[slug] or C.dumping[slug] then
    return C.err(slug .. " is being downloaded, wait until it finishes")
  end
  local base = C.dir .. slug
  local st = vim.uv.fs_stat(base)
  if not st or st.type ~= "directory" then
    return C.err(slug .. " is not on disk")
  end
  if vim.fn.delete(base, "rf") ~= 0 then
    return C.err("could not delete " .. base)
  end
  C.mem[base .. "/index.json"], C.mem[base .. "/db.json"], C.mem[C.anchors_path(slug)] = nil, nil, nil
  M.refresh()
  C.info(slug .. " deleted")
end

--- Searches the content of a downloaded doc with snacks.picker (grep over `<slug>/txt/`).
---@param slug? string
function M.grep(slug)
  slug = slug or C.last
  if not slug then
    return M.docs(M.grep)
  end
  if not C.valid(slug) then
    return C.err("invalid slug")
  end
  local txt = C.dir .. slug .. "/txt"
  if not vim.uv.fs_stat(txt) then
    return C.err("no local text for " .. slug .. "; run :DevDocs download " .. slug)
  end
  local S = C.snacks()
  if not S then
    return C.err(C.NO_SNACKS)
  end
  C.last = slug
  S.picker.grep({ dirs = { txt }, title = "DevDocs " .. slug })
end

--- Known slugs, for command completion (only when docs.json is already on disk).
---@return string[]
function M.complete()
  -- From `mem` when docs.json is already loaded (decoding it costs ~6 ms per keypress); otherwise from disk.
  local list = C.mem[C.dir .. "docs.json"]
  if not list then
    local ok, l = pcall(C.read_json, C.dir .. "docs.json")
    list = ok and l
  end
  return list and vim.tbl_map(function(d)
    return d.slug
  end, list) or {}
end

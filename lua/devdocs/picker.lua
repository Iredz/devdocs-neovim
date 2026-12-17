--- The two snacks.picker windows: the compact list of docs and the entries of one doc (with preview).
--- Adds `pick`, `refresh`, `docs` and `entries` to the main module.
local C = require("devdocs.core")
local Rd = require("devdocs.reader")
local M = require("devdocs")

local docs_pick -- `pick(slug)` of the open docs picker (read by `confirm`; reassigned when the picker is reused)

--- Seam for the tests: they replace this function to capture the picker options.
---@param opts table
function M.pick(opts)
  return C.snacks().picker.pick(opts)
end

--- Re-formats the visible rows of the open docs picker (cursor and filter are kept).
--- It must never raise: it runs from async callbacks, always AFTER the state has changed.
function M.refresh()
  if not _G.Snacks then
    return
  end
  local ok, ps = pcall(Snacks.picker.get, { source = "devdocs", tab = false })
  for _, p in ipairs(ok and ps or {}) do
    pcall(p.list.update, p.list, { force = true })
  end
end

local function current_doc(picker)
  local item = picker:current()
  return item and item.doc
end

-- Keys are UPPERCASE (like lazy.nvim): lowercase is not mapped, so a stray keypress never deletes anything.
local ACTIONS = {
  devdocs_download = function(picker)
    local d = current_doc(picker)
    if not d then
      return
    end
    if C.downloaded(d.slug) then
      return C.info(d.slug .. " is already downloaded; press U to update")
    end
    M.download(d.slug)
  end,
  devdocs_update = function(picker)
    local d = current_doc(picker)
    if not d then
      return
    end
    if not C.downloaded(d.slug) then
      return C.info(d.slug .. " is not downloaded; press D first")
    end
    M.download(d.slug)
  end,
  devdocs_remove = function(picker)
    local d = current_doc(picker)
    if not d then
      return
    end
    if not C.downloaded(d.slug) then
      return C.info(d.slug .. " is not downloaded")
    end
    if vim.fn.confirm("Delete " .. d.slug .. " from disk?", "&Yes\n&No", 2) == 1 then
      M.remove(d.slug)
    end
  end,
}

local FOOTER = {
  { " D ", "PmenuSel" },
  { " Download  " },
  { " U ", "PmenuSel" },
  { " Update  " },
  { " R ", "PmenuSel" },
  { " Remove  " },
  { " ⏎ ", "PmenuSel" },
  { " Open    " },
  { "★ detected  ● downloaded" },
}
local DOCS_KEYS = { D = "devdocs_download", U = "devdocs_update", R = "devdocs_remove" }

--- Row of the docs picker. Reads the state on every call, so refreshing is just formatting again.
local function docs_format(item)
  local d = item.doc
  local ret = {
    { ("%3d. "):format(item.idx), "SnacksPickerIdx" },
    { item.isdet and "★ " or "  ", "DiagnosticWarn" },
    { C.downloaded(d.slug) and "● " or "  ", "DiagnosticOk" },
    { d.name .. ((d.version or "") ~= "" and " " .. d.version or "") },
  }
  local state, hl
  if C.busy[d.slug] then
    state, hl = "downloading…", "DiagnosticInfo"
  elseif C.dumping[d.slug] then
    state, hl = "generating text…", "DiagnosticInfo"
  elseif d.db_size then
    state, hl = string.format("%.1f MB", d.db_size / 1048576), "Comment"
  end
  if state then
    ret[#ret + 1] = { col = 0, virt_text = { { state .. " ", hl } }, virt_text_pos = "right_align" }
  end
  return ret
end

--- Compact picker of docs: detected ones first, then downloaded ones, then the rest.
---@param pick? fun(slug: string)  Replaces "open the entries" on <CR> (used by download/remove/grep).
function M.docs(pick)
  if not C.snacks() then -- before touching the network
    return C.err(C.NO_SNACKS)
  end
  C.cached(C.dir .. "docs.json", C.DOCS, function(list)
    -- INSIDE the callback: while docs.json is still downloading, two quick calls would both arrive here.
    local S = C.snacks()
    local existing = S and S.picker.get({ source = "devdocs", tab = false })[1]
    if existing then -- already open: focus it instead of creating another
      docs_pick = pick
      return existing:focus()
    end
    if not S then
      return C.err(C.NO_SNACKS)
    end
    local items, isdet = {}, {}
    local function add(d, det)
      items[#items + 1] = {
        idx = #items + 1,
        doc = d,
        isdet = det,
        text = d.name .. " " .. (d.version or "") .. " " .. d.slug,
      }
    end
    for _, d in ipairs(M.detect(list, M.roots(), M.filetypes())) do
      isdet[d.slug] = true
      add(d, true)
    end
    -- Then the downloaded ones (quick access) and the rest. `list` lives in `mem`: it is walked, never reordered.
    for _, wanted in ipairs({ true, false }) do
      for _, d in ipairs(list) do
        if not isdet[d.slug] and C.downloaded(d.slug) == wanted then
          add(d, false)
        end
      end
    end
    local input_keys, list_keys = {}, { ["/"] = "focus_input" }
    for k, a in pairs(DOCS_KEYS) do
      input_keys[k] = { a, mode = "n" } -- in insert mode capitals are typed (filtering "Python")
      list_keys[k] = a
    end
    docs_pick = pick
    M.pick({
      source = "devdocs",
      title = "DevDocs",
      items = items,
      focus = "list", -- so D/U/R work from the first keypress; "/" jumps to the filter
      layout = { preset = "select", layout = { footer = FOOTER, footer_pos = "center" } },
      format = docs_format,
      actions = ACTIONS,
      win = { input = { keys = input_keys }, list = { keys = list_keys } },
      confirm = function(picker, item)
        picker:close()
        if item then
          (docs_pick or M.entries)(item.doc.slug)
        end
      end,
    })
  end)
end

-- The preview runs on every cursor move and highlighting costs time per line (measured: a 700-line Go page added
-- ~100 ms), while the window shows a few dozen lines: a big page previews only its section, capped to this.
local PREVIEW_LINES = 150

--- Fuzzy-finds entries inside `slug` (default: the last one used), with a preview on the right.
---@param slug? string
function M.entries(slug)
  slug = slug or C.last
  if not slug then
    return M.docs()
  end
  if not C.valid(slug) then
    return C.err("invalid slug")
  end
  C.last = slug
  C.cached(C.dir .. slug .. "/index.json", C.CDN .. slug .. "/index.json", function(idx)
    if not C.snacks() then
      return C.err(C.NO_SNACKS)
    end
    Rd.upgrade(slug)
    local items = {}
    for i, e in ipairs(idx.entries) do
      items[i] = { idx = i, entry = e, text = e.type .. " · " .. e.name }
    end
    M.pick({
      source = "devdocs_entries",
      title = "DevDocs " .. slug,
      items = items,
      format = function(item)
        return { { ("%3d. "):format(item.idx), "SnacksPickerIdx" }, { item.text } }
      end,
      preview = function(ctx)
        local lines, line = Rd.local_page(slug, ctx.item.entry, PREVIEW_LINES)
        ctx.preview:reset()
        if not lines then
          return ctx.preview:set_lines({
            C.dumping[slug] and "Generating this doc's text... the preview will appear when it finishes."
              or "Download this doc (press D in :DevDocs) to see a preview.",
          })
        end
        ctx.preview:set_lines(lines)
        ctx.preview:highlight({ ft = "markdown" })
        if line then
          ctx.item.pos = { line, 0 }
          ctx.preview:loc()
        end
      end,
      confirm = function(picker, item)
        picker:close()
        if item then
          Rd.open(slug, item.entry)
        end
      end,
    })
  end)
end

--- Detection of the languages used by the current project.
--- Adds `roots`, `filetypes` and `detect` to the main module.
local C = require("devdocs.core")
local M = require("devdocs")

-- marker file -> base slugs (without version). A list, not a map: the order decides which one comes first.
local MARKERS = {
  { "package.json", { "javascript", "node" } },
  { "tsconfig.json", { "typescript" } },
  { "pyproject.toml", { "python" } },
  { "requirements.txt", { "python" } },
  { "setup.py", { "python" } },
  { "Cargo.toml", { "rust" } },
  { "go.mod", { "go" } },
  { "composer.json", { "php" } },
  { "Gemfile", { "ruby" } },
  { "pom.xml", { "openjdk" } },
  { "build.gradle", { "openjdk" } },
  { "CMakeLists.txt", { "c", "cpp" } },
  { ".luarc.json", { "lua" } },
  { "init.lua", { "lua" } },
}

-- Neovim filetype -> base slugs.
local FILETYPES = {
  python = { "python" },
  lua = { "lua" },
  javascript = { "javascript" },
  typescript = { "typescript" },
  javascriptreact = { "javascript", "react" },
  typescriptreact = { "typescript", "react" },
  rust = { "rust" },
  go = { "go" },
  c = { "c" },
  cpp = { "cpp" },
  html = { "html" },
  css = { "css" },
  sh = { "bash" },
  bash = { "bash" },
  php = { "php" },
  ruby = { "ruby" },
  java = { "openjdk" },
}

--- Directories to inspect: the repository root (or cwd) and the directory of the current buffer.
--- shortcut: in a monorepo with .git the repo root wins; the buffer directory covers the subfolder.
---@return string[]
function M.roots()
  local r = { vim.fs.root(0, ".git") or vim.uv.cwd() }
  local f = vim.api.nvim_buf_get_name(0)
  if f ~= "" and vim.bo.buftype == "" then
    r[#r + 1] = vim.fs.dirname(f)
  end
  return r
end

--- Filetypes of the open file buffers (ignores panels, help, the DevDocs viewer...).
---@return string[]
function M.filetypes()
  local r = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and vim.bo[b].buftype == "" and not vim.b[b].devdocs then
      r[#r + 1] = vim.bo[b].filetype
    end
  end
  return r
end

--- Docs (entries of docs.json) detected for `roots` and `fts`, most relevant first.
---@param list table[]  Decoded docs.json.
---@param roots string[]
---@param fts? string[]
---@return table[]
function M.detect(list, roots, fts)
  local bases = {}
  local function add(...)
    for _, b in ipairs({ ... }) do
      bases[#bases + 1] = b
    end
  end
  for _, root in ipairs(roots) do
    for _, m in ipairs(MARKERS) do
      if vim.uv.fs_stat(root .. "/" .. m[1]) then
        add(unpack(m[2]))
      end
    end
    local ok, pkg = pcall(C.read_json, root .. "/package.json")
    if ok and type(pkg) == "table" then
      local names = {}
      for _, k in ipairs({ "dependencies", "devDependencies" }) do
        for n in pairs(type(pkg[k]) == "table" and pkg[k] or {}) do
          names[#names + 1] = n
        end
      end
      table.sort(names)
      for _, n in ipairs(names) do
        add((n:gsub("^@([^/]+)/.*", "%1"))) -- @angular/core -> angular
      end
    end
  end
  for _, ft in ipairs(fts or {}) do
    add(unpack(FILETYPES[ft] or {}))
  end

  local res, seen = {}, {}
  for _, base in ipairs(bases) do
    for _, d in ipairs(list) do -- docs.json lists the newest version first
      if d.slug == base or vim.startswith(d.slug, base .. "~") then
        if not seen[d.slug] then
          seen[d.slug] = true
          res[#res + 1] = d
        end
        break
      end
    end
  end
  return res
end

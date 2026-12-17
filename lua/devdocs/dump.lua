--- Child process: dumps `<slug>/db.json` to text files in `<slug>/txt.dl/`.
---
--- Run by `devdocs.offline` as `nvim --headless -l <this file>` with the environment variables
--- DEVDOCS_DUMP=<slug> and DEVDOCS_DIR=<data dir>. `nvim -l` loads neither the user config nor any plugin manager,
--- so the plugin's own modules are made reachable through `package.path`.
--- Exits with a non-zero code if anything fails, so the parent never activates a half-written dump.
local SELF = debug.getinfo(1, "S").source:sub(2)
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(SELF, ":p")))) -- <root>/lua/devdocs/dump.lua
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local C = require("devdocs.core")
local R = require("devdocs.render")

--- Dumps the doc `slug`.
---@param slug string
local function run(slug)
  assert(C.valid(slug), "invalid slug") -- it arrives through the environment: validated like any other input
  local base = C.dir .. slug .. "/"
  local f = assert(io.open(base .. "db.json", "rb"))
  local db = vim.json.decode(f:read("*a"))
  f:close()

  vim.fn.delete(base .. "txt.dl", "rf") -- leftovers of an interrupted attempt
  vim.fn.mkdir(base .. "txt.dl", "p")

  -- page -> { id -> line }: what lets a page open from txt/ without decoding db.json
  local all = {}
  for page, html in pairs(db) do
    -- The name is not altered (so file -> page is reversible); keys that would escape the directory are skipped.
    if C.safe_page(page) then
      local path = base .. "txt.dl/" .. page .. ".md"
      if pcall(vim.fn.mkdir, vim.fs.dirname(path), "p") then
        local out = io.open(path, "wb") -- nil e.g. for names over 255 bytes: the page is skipped
        if out then
          local lines, anchors = R.render(html)
          -- A full disk must not leave truncated pages with the child exiting 0: writes are asserted.
          assert(out:write(table.concat(lines, "\n")))
          assert(out:close())
          if next(anchors) then
            all[page] = anchors
          end
        end
      end
    end
  end
  -- Hidden and inside txt/: it travels with the atomic txt.dl -> txt swap and ripgrep/snacks do not search it.
  local af = assert(io.open(base .. "txt.dl/.anchors.json", "wb"))
  af:write(vim.json.encode({ v = R.FORMAT, pages = all }))
  af:close()
end

-- `arg[0]` equals this file only when it runs as `nvim -l <this file>` (never on a plain `require`).
if vim.env.DEVDOCS_DUMP and arg and arg[0] == SELF then
  C.set_dir(vim.env.DEVDOCS_DIR or C.dir)
  run(vim.env.DEVDOCS_DUMP)
end

return run

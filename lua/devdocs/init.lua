--- devdocs-neovim: read https://devdocs.io inside Neovim, with offline downloads, project language detection
--- and content search (snacks.picker).
---
--- Layout: `detect`, `picker`, `offline` and `command` attach their functions to this module table, and the parts
--- call each other through it (`M.download`, `M.dump`...), so any function can be replaced in the tests.
--- `core`, `render` and `reader` return their own tables. Shared state lives in `core`.
--- Always enter through `require("devdocs")`: the attaching parts are not standalone modules.
---
---   core     state, paths, JSON cache and the download helper (also loaded by the dump child process)
---   render   HTML -> Markdown (pure, also loaded by the child)
---   reader   viewer buffer, dumped text and automatic upgrade of old dumps
---   detect   languages of the current project
---   picker   the docs picker and the entries picker (with preview)
---   offline  download, text dump, remove, grep, completion
---   command  the `:DevDocs` command
---   dump     the child process script (never required: it runs as `nvim -l`)
local M = {}
package.loaded["devdocs"] = M -- set before loading the parts, which `require("devdocs")` themselves

local C = require("devdocs.core")

M.mem = C.mem -- exposed for the tests
M.dir = C.dir
M.valid = C.valid
M.downloaded = C.downloaded
M.render = require("devdocs.render").render

require("devdocs.detect")
require("devdocs.picker")
require("devdocs.offline")
require("devdocs.command")

---@class devdocs.Config
---@field dir? string  Where docs are stored. Default: `stdpath("data") .. "/devdocs"`.
---@field ttl? integer  Seconds before a cached (not downloaded) JSON file is fetched again. Default: 30 days.
---@field section_lines? integer  Pages longer than this show only the entry's section (`F` shows it all). Default: 800.

--- Optional configuration; the plugin works without calling it.
---@param opts? devdocs.Config
function M.setup(opts)
  opts = vim.tbl_extend("force", C.defaults, opts or {})
  vim.validate("dir", opts.dir, "string")
  vim.validate("ttl", opts.ttl, "number")
  vim.validate("section_lines", opts.section_lines, "number")
  C.set_dir(opts.dir)
  C.ttl = opts.ttl
  C.section_lines = opts.section_lines
  M.dir = C.dir
end

return M

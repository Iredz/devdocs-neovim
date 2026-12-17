--- The `:DevDocs` user command: dispatch and completion.
--- Adds `command` and `cmdcomplete` to the main module.
local M = require("devdocs")

-- Subcommands call through `M` (not by direct reference) so the tests can replace the functions.
local SUB = {
  download = function(s)
    return M.download(s)
  end,
  update = function(s)
    return M.download(s)
  end,
  remove = function(s)
    return M.remove(s)
  end,
  grep = function(s)
    return M.grep(s)
  end,
}

--- `:DevDocs [download|update|remove|grep] [slug]` or `:DevDocs <slug>`.
---@param o table  Command arguments (`o.args`).
function M.command(o)
  local sub, arg = o.args:match("^(%S+)%s*(%S*)$")
  if sub and SUB[sub] then
    return SUB[sub](arg ~= "" and arg or nil)
  end
  if o.args == "" then
    M.docs()
  else
    M.entries(o.args)
  end
end

--- Completion for `:DevDocs`.
---@param lead string
---@param line string
---@return string[]
function M.cmdcomplete(lead, line)
  local words = vim.split(vim.trim(line), "%s+")
  local trailing = line:match("%s$") ~= nil
  local n = #words - (trailing and 0 or 1) -- words already complete, counting "DevDocs"
  local cand
  if n <= 1 then
    cand = vim.list_extend({ "download", "update", "remove", "grep" }, M.complete())
  elseif words[2] == "remove" or words[2] == "grep" then
    cand = M.downloaded_slugs()
  else
    cand = M.complete()
  end
  return vim.tbl_filter(function(s)
    return vim.startswith(s, lead)
  end, cand)
end

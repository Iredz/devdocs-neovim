-- Registers the `:DevDocs` command. The plugin itself is only loaded when the command is used.
if vim.g.loaded_devdocs then
  return
end
vim.g.loaded_devdocs = 1

vim.api.nvim_create_user_command("DevDocs", function(o)
  require("devdocs").command(o)
end, {
  nargs = "*",
  desc = "Read devdocs.io documentation (download, update, remove, grep)",
  complete = function(lead, line)
    return require("devdocs").cmdcomplete(lead, line)
  end,
})

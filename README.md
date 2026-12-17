# devdocs-neovim

Read [DevDocs](https://devdocs.io) inside Neovim: fuzzy-find any documentation, open it in a Markdown buffer,
**download it for offline use**, and **search inside the content** with [snacks.nvim](https://github.com/folke/snacks.nvim).

## Features

- **Compact picker of 870+ docs** (a `snacks.picker` window): numbered rows, a live filter with a counter, the size of
  each doc on the right.
- **Project-aware ordering.** Docs for the languages detected in your project come first (`★`), then the docs you
  already downloaded (`●`), then the rest. Detection uses marker files (`package.json`, `Cargo.toml`, `go.mod`,
  `pyproject.toml`, ...), the dependencies in `package.json` and the filetypes of your open buffers.
- **Offline mode.** Download a doc once and it never touches the network again. A background Neovim converts it to
  plain text, so opening a page is instant and does not freeze your editor, even for the biggest docs.
- **Search inside the docs.** Fuzzy-find the entries of a doc with a **live preview** on the right, or live-grep the
  whole content of a downloaded doc.
- **Readable pages.** Code examples become fenced code blocks with their language (highlighted by treesitter when the
  parser is installed), HTML entities (`&copy;`, `&#x41;`, ...) are decoded and invisible characters are removed.
- **Lazy-style keys.** Actions in the docs window are single **uppercase** letters (`D`ownload, `U`pdate, `R`emove),
  shown in the window footer. Lowercase keys do nothing, so a stray keypress never deletes anything.
- **Self-healing.** If a future version changes how pages are rendered, docs downloaded with the old format are
  regenerated in the background the first time you open them. No manual update needed.

## Requirements

| Requirement | Why |
| --- | --- |
| Neovim **>= 0.11** (developed and tested on 0.12) | recent `vim.system` / `vim.fs` / `vim.diagnostic` APIs; older versions are untested |
| [folke/snacks.nvim](https://github.com/folke/snacks.nvim) with the **picker** module | all the windows and the content search. Included and enabled in [LazyVim](https://www.lazyvim.org) |
| `curl` | downloading docs |
| [`ripgrep`](https://github.com/BurntSushi/ripgrep) (`rg`) | the content search (`:DevDocs grep`) uses snacks' grep |
| Internet access | only to download docs and the list; downloaded docs work offline |

Optional: treesitter parsers for the languages you read (code highlighting), and a Markdown renderer such as
[render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim) for a nicer reading buffer.

A code block is only highlighted when you have the treesitter parser of its language: if a doc shows plain code,
install the parser (for example `:TSInstall sql` for the PostgreSQL and SQLite docs). Names that other sites use for a
language are mapped to the parser name (`markup` to `html`, `yml` to `yaml`, `psql` to `sql`, ...). Blocks that the doc
does not label with a language stay plain, and the syntax diagrams of the SQLite docs (SVG) are replaced by
`_(diagram not shown)_`.

## Installation

### lazy.nvim

```lua
{
  "Iredz/devdocs-neovim",
  dependencies = { "folke/snacks.nvim" },
  cmd = "DevDocs",
  keys = {
    { "<leader>hd", function() require("devdocs").docs() end, desc = "DevDocs: pick documentation" },
    { "<leader>he", function() require("devdocs").entries() end, desc = "DevDocs: search the last doc" },
    { "<leader>hg", function() require("devdocs").grep() end, desc = "DevDocs: search content" },
  },
  opts = {}, -- see Configuration
}
```

If you use LazyVim, snacks.nvim is already there. Otherwise make sure it is installed with the picker available
(see the [snacks.nvim docs](https://github.com/folke/snacks.nvim)). snacks may be lazy-loaded: the plugin loads it
when needed.

### Other plugin managers

Any manager that puts the repository on the `runtimepath` works. The plugin registers `:DevDocs` by itself, and
`require("devdocs").setup()` is optional. With `vim.pack` (Neovim 0.12):

```lua
vim.pack.add({ "https://github.com/folke/snacks.nvim", "https://github.com/Iredz/devdocs-neovim" })
```

## Usage

1. Run `:DevDocs` (or your key mapping). The window opens with the cursor on the list.
2. Move to a doc and press `D` to download it (optional: without downloading, pages are fetched on demand and
   cached for 30 days).
3. Press `<CR>` to search the entries of the doc: type to filter, and the right side previews the page.
4. `<CR>` on an entry opens the page in a split. Press `S` inside it to search another section of the same doc,
   and `q` to close the viewer. A hint bar (the window's `winbar`) at the top of the viewer lists these keys.

### Big pages

Some docs keep all their entries in a single huge page (the whole Lua manual is one page with 6000+ lines, so
highlighting it makes everything slow). For pages longer than `section_lines` (default 800), opening an entry and the
preview show **only the section of that entry**, and the hint bar says so. Press `F` in the viewer to load the full
page. Small pages are always shown in full. A very long section is capped at `section_lines` lines, and entries without
a fragment on a big page show the first `section_lines` lines. The preview in the entries window is capped further, to 150 lines, because it only
needs what fits in its window; the viewer still uses `section_lines`. Set `section_lines = 0` to always show full pages.

To search the *content* of a downloaded doc, use `:DevDocs grep <slug>` (or `require("devdocs").grep()`).

## Keybindings

### Docs window (`:DevDocs`)

| Key | Action |
| --- | --- |
| `D` | **D**ownload the doc under the cursor (for offline use) |
| `U` | **U**pdate a downloaded doc (downloads it again) |
| `R` | **R**emove a downloaded doc from disk (asks for confirmation) |
| `<CR>` | Open the entries of the doc |
| `/` | Jump to the filter input (capital letters are typed normally while filtering) |
| `<Esc>`, `q` | Close |

The usual snacks.picker keys (`j`/`k`, `<C-n>`/`<C-p>`, ...) work too. In the filter input, `D`, `U` and `R` also work
in normal mode.

### Viewer

| Key | Action |
| --- | --- |
| `S` | **S**earch another section of the same doc (no need to start over from the docs list) |
| `q` | Close the viewer |
| `F` | Show the full page (only when a big page was cut down to a section) |

### Entries window

| Key | Action |
| --- | --- |
| `<CR>` | Open the page |
| `<C-n>` / `<C-p>`, `<Up>` / `<Down>` | Move; the preview follows the cursor |

The preview only reads local data. For a doc that is not downloaded it shows a hint instead of hitting the network.

### Suggested global mappings

The plugin does **not** create mappings by default. The `keys` shown in the installation section are suggestions:

| Mapping | Action |
| --- | --- |
| `<leader>hd` | Open the docs window |
| `<leader>he` | Search the entries of the last doc you used |
| `<leader>hg` | Search the content of a downloaded doc |

## Commands

| Command | Description |
| --- | --- |
| `:DevDocs` | Open the docs window |
| `:DevDocs <slug>` | Search the entries of a doc, e.g. `:DevDocs python~3.14` |
| `:DevDocs download [slug]` | Download a doc for offline use (asks which one without a slug) |
| `:DevDocs update [slug]` | Download a doc again |
| `:DevDocs remove [slug]` | Delete a downloaded doc |
| `:DevDocs grep [slug]` | Search the content of a downloaded doc |

Slugs complete with `<Tab>` once the list of docs is cached (after the first `:DevDocs`); `remove` and `grep`
complete the docs you downloaded.

## Configuration

`setup()` is optional. These are the defaults:

```lua
require("devdocs").setup({
  -- Where docs are stored (docs.json, <slug>/index.json, <slug>/db.json, <slug>/txt/).
  dir = vim.fn.stdpath("data") .. "/devdocs",
  -- Seconds before a cached (not downloaded) JSON file is fetched again.
  ttl = 30 * 24 * 3600,
  -- Pages longer than this many lines open only the section of the entry (see "Big pages"). 0 = always full pages.
  section_lines = 800,
})
```

## Lua API

```lua
local devdocs = require("devdocs")

devdocs.docs()              -- docs window
devdocs.docs(function(slug) -- ... or pick a doc and run your own action
  print(slug)
end)
devdocs.entries("lua~5.4")  -- entries of a doc (no argument: the last one)
devdocs.grep("lua~5.4")     -- content search of a downloaded doc
devdocs.download("lua~5.4")
devdocs.remove("lua~5.4")
devdocs.downloaded("lua~5.4") --> boolean
```

## How it works

- `https://devdocs.io/docs.json` lists the available docs. Each doc has an `index.json` (the entries) and a
  `db.json` (the HTML of every page), served from `documents.devdocs.io`.
- Downloading saves both files in `dir`, marks the doc as downloaded (so it never expires) and starts a separate
  headless Neovim that converts every page to Markdown text in `<slug>/txt/`. That child process is why the editor
  never freezes (the biggest docs weigh hundreds of MB). The text is swapped in atomically, only if the child
  succeeded, and the previous copy is kept when anything fails.
- Opening a page reads the text file (about 1 ms) instead of decoding the whole `db.json`.
- Docs you did not download are fetched on demand and cached for `ttl` seconds.

## Running the tests

```sh
nvim --headless -l tests/devdocs_test.lua
```

The tests use a temporary data directory and a real snacks.nvim. Set `SNACKS_PATH` if it is not in
`~/.local/share/nvim/lazy/snacks.nvim`.

## Credits

Documentation content comes from [DevDocs](https://devdocs.io) and belongs to its respective authors
(see the [DevDocs repository](https://github.com/freeCodeCamp/devdocs) for licenses). This project is not
affiliated with DevDocs.

## License

[MIT](LICENSE)

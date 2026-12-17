--- HTML -> Markdown conversion for DevDocs pages.
--- Pure functions only (no UI, no state): the dump child process uses this module as well.
local R = {}

--- Version of the dumped-text format (fences, entities...). BUMP IT whenever `render()` changes its output:
--- text dumped with another version (or none) is regenerated automatically when its doc is opened.
R.FORMAT = 3

-- Named entities that appear in the real docs (plus a few common ones). Unknown entities are left untouched.
local ents = {
  lt = "<",
  gt = ">",
  amp = "&",
  quot = '"',
  apos = "'",
  nbsp = " ",
  copy = "©",
  ndash = "–",
  mdash = "—",
  hellip = "…",
  reg = "®",
  trade = "™",
  times = "×",
  shy = "", -- soft hyphen: invisible, and Neovim would draw it as <ad>
  -- Punctuation spelled as names (SQLite writes its syntax with `&lsqb;expr&rsqb;`).
  lsqb = "[",
  rsqb = "]",
  lbrack = "[",
  rbrack = "]",
  lpar = "(",
  rpar = ")",
  lcub = "{",
  rcub = "}",
  lbrace = "{",
  rbrace = "}",
  verbar = "|",
  vert = "|",
  bsol = "\\",
  sol = "/",
  colon = ":",
  comma = ",",
  period = ".",
  excl = "!",
  quest = "?",
  num = "#",
  dollar = "$",
  percnt = "%",
  ast = "*",
  plus = "+",
  equals = "=",
  commat = "@",
  Hat = "^",
  lowbar = "_",
  grave = "`",
  semi = ";",
  -- Symbols that are common in prose and in API docs.
  rarr = "→",
  larr = "←",
  uarr = "↑",
  darr = "↓",
  harr = "↔",
  rArr = "⇒",
  lArr = "⇐",
  le = "≤",
  ge = "≥",
  ne = "≠",
  plusmn = "±",
  deg = "°",
  middot = "·",
  bull = "•",
  laquo = "«",
  raquo = "»",
  lsquo = "‘",
  rsquo = "’",
  ldquo = "“",
  rdquo = "”",
  sect = "§",
  para = "¶",
  micro = "µ",
  frac12 = "½",
  minus = "−",
  infin = "∞",
}

--- Decodes HTML entities and removes invisible characters.
---@param s string
---@return string
local function unent(s)
  -- Single pass: `&#38;lt;` must give `&lt;` (two passes would turn it into `<`).
  s = s:gsub("&(#?%w+);", function(e)
    local n = e:match("^#[xX](%x+)$") and tonumber(e:sub(3), 16) or e:match("^#(%d+)$") and tonumber(e:sub(2))
    if n then
      if n == 0 or (n >= 0xD800 and n <= 0xDFFF) or n > 0x10FFFF then
        return nil -- invalid code point: keep the original text
      end
      return vim.fn.nr2char(n)
    end
    return ents[e] -- nil (unknown entity) keeps the original text
  end)
  -- U+FEFF, U+200B and the soft hyphen U+00AD (`&shy;`) are invisible, but Neovim draws them as <feff> / <200b> /
  -- <ad>. Removed after decoding, so the ones that come from `&#8203;` go away too (and also inside <pre>).
  return (s:gsub("\239\187\191", ""):gsub("\226\128\139", ""):gsub("\194\173", ""))
end

-- Tags that start a new line.
local block = {
  p = 1,
  div = 1,
  ul = 1,
  ol = 1,
  dl = 1,
  dt = 1,
  dd = 1,
  tr = 1,
  table = 1,
  section = 1,
  blockquote = 1,
  br = 1,
  hr = 1,
  details = 1,
  summary = 1,
}

--- Converts the inline HTML between code blocks to Markdown text.
---@param h string
---@return string
local function inline(h)
  -- Most fragments have none of these tags, so look for them cheaply before running the patterns.
  if h:find("<script", 1, true) then
    h = h:gsub("<script.-</script>", "")
  end
  if h:find("<style", 1, true) then
    h = h:gsub("<style.-</style>", "")
  end
  if h:find("<svg", 1, true) then
    -- A syntax diagram (SQLite) is an SVG whose words come out as a meaningless jumble: say it is missing.
    -- Icons and other drawings without text just go away.
    h = h:gsub("<svg.-</svg>", function(svg)
      return svg:find("<text", 1, true) and "\n_(diagram not shown)_\n" or ""
    end)
  end
  h = h:gsub("%s+", " ")
  h = h:gsub("<(/?)(%w+)[^>]*>", function(close, tag)
    if tag:match("^h%d$") then
      return close == "" and "\n\n" .. ("#"):rep(tonumber(tag:sub(2))) .. " " or "\n\n"
    end
    if tag == "li" then
      return close == "" and "\n- " or ""
    end
    if tag == "code" then
      return "`"
    end
    if tag == "td" or tag == "th" then
      return close == "" and "" or " | "
    end
    return block[tag] and "\n" or ""
  end)
  -- `<h2> Title</h2>` would give "##  Title": keep one space after the hashes
  return (unent(h):gsub(" *\n *", "\n"):gsub("\n(#+)  +", "\n%1 "):gsub("\n\n\n+", "\n\n"))
end

-- `data-language` values -> treesitter parser names. Neovim does not guess a fence language from a file
-- extension, so "js" would not be highlighted. An empty string means "no language".
local FENCE_LANG = {
  js = "javascript",
  jsx = "javascript",
  ts = "typescript",
  sh = "bash",
  shell = "bash",
  console = "bash",
  ["c++"] = "cpp",
  svg = "xml",
  none = "",
  text = "",
  plain = "",
  plaintext = "",
  txt = "",
  output = "",
  -- Names that other sites use for languages that have a parser under another name.
  markup = "html",
  template = "html", -- Vue templates
  jinja = "html",
  ["html+jinja"] = "html",
  ["xml+django"] = "xml",
  ["typescript+html"] = "typescript",
  ["js-nolint"] = "javascript",
  mjs = "javascript",
  cjs = "javascript",
  md = "markdown",
  yml = "yaml",
  psql = "sql",
  pgsql = "sql",
  sqlite3 = "sql",
  apacheconf = "apache",
}

--- Renders a DevDocs page.
---@param html string
---@return string[] lines, table<string, integer> anchors  The page lines and a map `anchor id -> line number`.
function R.render(html)
  -- Mark every id/name with \1id\2 before the tags are removed.
  html = html:gsub("(<%w+[^>]*>)", function(tag)
    local id = tag:match('%sid="([^"]+)"') or tag:match('%sname="([^"]+)"')
    return id and ("\1" .. id .. "\2" .. tag) or tag
  end)
  local out, pos = {}, 1
  while true do
    local s, e, attrs, body = html:find("<pre([^>]*)>(.-)</pre>", pos)
    if not s then
      break
    end
    out[#out + 1] = inline(html:sub(pos, s - 1))
    local lang = attrs:match('data%-language="([^"]*)"') or ""
    lang = (FENCE_LANG[lang] or lang):gsub("[^%w_+-]", "") -- sanitized: it ends up inside the fence line
    local code = unent((body:gsub("<[^>]*>", ""))):gsub("\n+$", "") -- the newline before </pre> is not a blank line
    local fence = "```"
    for run in code:gmatch("`+") do -- the fence must be longer than any run of backticks in the code
      if #run >= #fence then
        fence = ("`"):rep(#run + 1)
      end
    end
    out[#out + 1] = "\n\n" .. fence .. lang .. "\n" .. code .. "\n" .. fence .. "\n\n"
    pos = e + 1
  end
  out[#out + 1] = inline(html:sub(pos))

  local lines, anchors, pending = {}, {}, {}
  for line in (table.concat(out) .. "\n"):gmatch("(.-)\n") do
    for id in line:gmatch("\1(.-)\2") do
      pending[#pending + 1] = id
    end
    line = line:gsub("\1.-\2", "")
    lines[#lines + 1] = line
    if line:match("%S") then -- an anchor lands on the next line that has text
      for _, id in ipairs(pending) do
        anchors[id] = #lines
      end
      pending = {}
    end
  end
  return lines, anchors
end

--- Line range of the section that starts at `line`, for pages that hold many entries (e.g. the whole Lua manual
--- is one page). When `line` is a Markdown heading the section ends before the next heading of the same or a
--- higher level (so subsections are included); otherwise before the next heading of any level. Headings inside
--- fenced code blocks (shell comments such as `# foo`) are not headings. The range is capped to `max` lines.
---@param lines string[]
---@param line integer
---@param max integer
---@return integer first, integer last
function R.section(lines, line, max)
  local level = #(lines[line]:match("^(#+) ") or "")
  local last, fenced = line, nil -- `fenced`: length of the open fence, like render() closes them
  for i = line + 1, math.min(#lines, line + max - 1) do
    local l = lines[i]
    local run = l:match("^(`+)")
    if fenced then
      if run and #run >= fenced and l:match("^`+%s*$") then
        fenced = nil
      end
    elseif run and #run >= 3 then
      fenced = #run
    else
      local h = #(l:match("^(#+) ") or "")
      if h > 0 and (level == 0 or h <= level) then
        break
      end
    end
    last = i
  end
  return line, last
end

return R

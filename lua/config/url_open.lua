-- Underlines http(s) URLs in every window and opens them in the default browser
-- with Ctrl+Click. A click outside a URL goes to the LSP definition.
local M = {}

local URL = "https?://[^%s<>\"'`|\\]+"
local MATCH = [[\<https\?://[^ \t<>"'`|\\]*[^ \t<>"'`|\\.,;:!?)\]}]\+]]
local pairs_open = { [")"] = "(", ["]"] = "[", ["}"] = "{" }

local function count(s, char)
  return select(2, s:gsub("%" .. char, ""))
end

-- Drop trailing punctuation and closing brackets that do not belong to the URL
local function trim(url)
  while true do
    local last = url:sub(-1)
    local open = pairs_open[last]
    if last:match("[%.,;:!%?]") or (open and count(url, last) > count(url, open)) then
      url = url:sub(1, -2)
    else
      return url
    end
  end
end

-- Returns the URL that covers the 1-based byte column, or nil
function M.url_at(line, col)
  local init = 1
  while true do
    local from, to = line:find(URL, init)
    if not from then
      return nil
    end
    local url = trim(line:sub(from, to))
    if col >= from and col < from + #url then
      return url
    end
    init = to + 1
  end
end

function M.click()
  local mouse = vim.fn.getmousepos()
  if mouse.winid == 0 or mouse.line == 0 then
    return
  end
  local buf = vim.api.nvim_win_get_buf(mouse.winid)
  local line = vim.api.nvim_buf_get_lines(buf, mouse.line - 1, mouse.line, false)[1] or ""
  local url = M.url_at(line, mouse.column)
  if url then
    local _, err = vim.ui.open(url)
    if err then
      vim.notify(err, vim.log.levels.ERROR)
    end
    return
  end
  vim.api.nvim_set_current_win(mouse.winid)
  vim.api.nvim_win_set_cursor(mouse.winid, { mouse.line, math.max(mouse.column - 1, 0) })
  vim.lsp.buf.definition()
end

local function highlight_window()
  if not vim.w.url_match then
    vim.w.url_match = vim.fn.matchadd("ClickableUrl", MATCH)
  end
end

local function set_highlight()
  vim.api.nvim_set_hl(0, "ClickableUrl", { fg = "#197d91", underline = true, bold = true, default = true })
end

function M.setup()
  set_highlight()
  local group = vim.api.nvim_create_augroup("url_open", { clear = true })
  vim.api.nvim_create_autocmd({ "WinEnter", "BufWinEnter" }, { group = group, callback = highlight_window })
  vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = set_highlight })
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    vim.api.nvim_win_call(win, highlight_window)
  end
  vim.keymap.set("n", "<C-LeftMouse>", M.click, { desc = "Open URL or go to definition (Ctrl+Click)" })
end

return M

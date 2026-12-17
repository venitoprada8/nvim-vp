-- Autocmds are automatically loaded on the VeryLazy event
-- Default autocmds that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/autocmds.lua
--
-- Add any additional autocmds here
-- with `vim.api.nvim_create_autocmd`
--
-- Or remove existing autocmds by their group name (which is prefixed with `lazyvim_` for the defaults)
-- e.g. vim.api.nvim_del_augroup_by_name("lazyvim_wrap_spell")

-- rest.nvim writes the raw response body into the buffer without charset conversion.
-- Non-UTF-8 bodies (e.g. ISO-8859-1 / CP1252 with accents) break win32yank on yank,
-- so convert them to UTF-8 before the result buffer is rendered.
-- vim.iconv(s, "utf-8", "utf-8") always returns nil, so validate by hand.
local function is_utf8(s)
  local i, n = 1, #s
  while i <= n do
    local c = s:byte(i)
    local len = c < 0x80 and 1
      or (c >= 0xC2 and c <= 0xDF) and 2
      or (c >= 0xE0 and c <= 0xEF) and 3
      or (c >= 0xF0 and c <= 0xF4) and 4
    if not len then
      return false
    end
    for j = i + 1, i + len - 1 do
      local b = s:byte(j)
      if not b or b < 0x80 or b > 0xBF then
        return false
      end
    end
    i = i + len
  end
  return true
end

-- Coloreado y validacion de comandos curl en buffers .http (lua/config/curl_highlight.lua)
require("config.curl_highlight").setup()

vim.api.nvim_create_autocmd("User", {
  pattern = "RestResponsePre",
  group = vim.api.nvim_create_augroup("rest_response_utf8", { clear = true }),
  callback = function()
    local res = _G.rest_response
    if not res or type(res.body) ~= "string" or res.body == "" then
      return
    end
    if is_utf8(res.body) then
      return
    end
    local content_type = res.headers and res.headers["content-type"]
    if type(content_type) == "table" then
      content_type = content_type[1]
    end
    local charset = type(content_type) == "string" and content_type:lower():match("charset=([%w%-_]+)")
    local source = (charset and charset ~= "utf-8") and charset or "cp1252"
    res.body = vim.iconv(res.body, source, "utf-8") or res.body
  end,
})

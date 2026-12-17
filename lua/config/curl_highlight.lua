-- Coloreado y validacion de comandos curl dentro de buffers .http.
-- El parser treesitter de http no entiende "curl ...", asi que se colorea aparte:
--   * comando, flags, URL, headers y strings
--   * body JSON con llaves/corchetes coloreados por nivel de anidamiento
--   * si el body JSON es invalido: subrayado en el caracter exacto y un diagnostico
--   * comillas sin cerrar
-- Los $(date +FMT) y $(uuidgen) se aceptan como en el runner (<leader>Rs).
-- Variables del runner: "@nombre = valor" las define y {{nombre}} las usa; las no definidas
-- se subrayan con un diagnostico (el runner no ejecuta en ese caso).
local M = {}

local VAR_USE = "(){{%s*([%w_%.%-]+)%s*}}()"
local VAR_DEF = "^(%s*)(@[%w_%.%-]+)(%s*=%s*)(.-)%s*$"

M.filetypes = { "http" }

local ns = vim.api.nvim_create_namespace("curl_highlight")

local data_flags = {
  ["-d"] = true,
  ["--data"] = true,
  ["--data-raw"] = true,
  ["--data-binary"] = true,
  ["--data-ascii"] = true,
}
local header_flags = { ["-H"] = true, ["--header"] = true }

local function setup_highlights()
  local links = {
    CurlCmd = "Keyword",
    CurlFlag = "Special",
    CurlUrl = "Underlined",
    CurlString = "String",
    CurlHeaderName = "Identifier",
    CurlJsonKey = "@property",
    CurlJsonString = "String",
    CurlJsonNumber = "Number",
    CurlJsonBoolean = "Boolean",
    CurlJsonNull = "Constant",
    CurlJsonPunct = "Delimiter",
    CurlBrace1 = "Function",
    CurlBrace2 = "Type",
    CurlBrace3 = "Statement",
    CurlBodyError = "DiagnosticUnderlineError",
    CurlVar = "PreProc",
    CurlVarDef = "Identifier",
    CurlVarMissing = "DiagnosticUnderlineError",
  }
  for group, target in pairs(links) do
    vim.api.nvim_set_hl(0, group, { link = target, default = true })
  end
end

-- Mismo criterio que el runner: sigue mientras haya comillas abiertas o la linea termine en "\".
-- Una comilla abierta no cruza una linea "###" (evita pintar medio archivo por una comilla olvidada).
local function command_end(lines, start)
  local quote = nil
  for i = start, #lines do
    local line = lines[i]
    local j = 1
    while j <= #line do
      local c = line:sub(j, j)
      if quote == "'" then
        if c == "'" then
          quote = nil
        end
      elseif quote == '"' then
        if c == "\\" then
          j = j + 1
        elseif c == '"' then
          quote = nil
        end
      elseif c == "'" or c == '"' then
        quote = c
      end
      j = j + 1
    end
    if not quote and not line:match("\\%s*$") then
      return i
    end
    if quote and lines[i + 1] and lines[i + 1]:match("^###") then
      return i
    end
  end
  return #lines
end

-- Divide el comando en palabras con sus segmentos (plain, comilla simple, comilla doble).
-- Las posiciones son offsets 1-based dentro del texto del comando.
local function read_words(text)
  local words, i, n = {}, 1, #text
  local function continuation(at)
    return text:match("^\\[ \t]*\r?\n", at)
  end
  while i <= n do
    local cont = continuation(i)
    if cont then
      i = i + #cont
    elseif text:sub(i, i):match("%s") then
      i = i + 1
    else
      local word = { from = i, segs = {} }
      while i <= n do
        local c = text:sub(i, i)
        if continuation(i) or c:match("%s") then
          break
        end
        if c == "'" then
          local close = text:find("'", i + 1, true)
          table.insert(word.segs, { kind = "sq", from = i, to = close or n, open = close == nil })
          i = (close or n) + 1
        elseif c == '"' then
          local j, closed = i + 1, false
          while j <= n do
            local ch = text:sub(j, j)
            if ch == "\\" then
              j = j + 2
            elseif ch == '"' then
              closed = true
              break
            else
              j = j + 1
            end
          end
          local to = closed and j or n
          table.insert(word.segs, { kind = "dq", from = i, to = to, open = not closed })
          i = to + 1
        else
          local j = i
          while j <= n do
            local ch = text:sub(j, j)
            if ch == "'" or ch == '"' or ch:match("%s") or continuation(j) then
              break
            end
            j = j + 1
          end
          table.insert(word.segs, { kind = "plain", from = i, to = j - 1 })
          i = j
        end
      end
      word.to = i - 1
      table.insert(words, word)
    end
  end
  return words
end

-- $(date +FMT) y $(uuidgen) se reemplazan por ceros del mismo largo: validos como numero
-- o dentro de un string, y las posiciones de error no se desplazan.
local function neutralize_dynamic(s)
  local function zeros(m)
    return string.rep("0", #m)
  end
  s = s:gsub("%$%(%s*date%s*%+[^)]*%)", zeros)
  s = s:gsub("%$%(%s*uuidgen%s*%)", zeros)
  s = s:gsub("{{%s*[%w_%.%-]+%s*}}", zeros)
  return s
end

-- Traduce el mensaje de vim.json.decode a algo legible
local json_tokens = {
  T_OBJ_END = "}",
  T_OBJ_BEGIN = "{",
  T_ARR_END = "]",
  T_ARR_BEGIN = "[",
  T_COMMA = ",",
  T_COLON = ":",
  T_STRING = "una cadena",
  T_NUMBER = "un numero",
  T_END = "el fin del texto",
}

local function friendly_json_error(err)
  local msg = tostring(err):gsub("%s*at character %d+%s*$", "")
  msg = msg:gsub("Expected object key string", "se esperaba una clave entre comillas dobles")
  msg = msg:gsub("Expected comma or object end", "se esperaba , o }")
  msg = msg:gsub("Expected comma or array end", "se esperaba , o ]")
  msg = msg:gsub("Expected colon", "se esperaba :")
  msg = msg:gsub("Expected value", "se esperaba un valor")
  msg = msg:gsub("Expected the end", "se esperaba el fin del JSON")
  msg = msg:gsub("but found invalid token", "pero hay un token invalido")
  msg = msg:gsub("but found unexpected end of string", "pero hay una cadena sin cerrar")
  msg = msg:gsub("but found (T_[%w_]+)", function(token)
    return "pero se encontro " .. (json_tokens[token] or token)
  end)
  return msg
end

-- Colorea tokens JSON de forma tolerante (sirve aunque el JSON este roto).
-- Las llaves y corchetes toman un color distinto por nivel de anidamiento.
local function highlight_json(inner, base, add)
  local braces = { "CurlBrace1", "CurlBrace2", "CurlBrace3" }
  local depth, i, n = 0, 1, #inner
  while i <= n do
    local c = inner:sub(i, i)
    if c == '"' then
      local j = i + 1
      while j <= n and inner:sub(j, j) ~= '"' do
        j = j + (inner:sub(j, j) == "\\" and 2 or 1)
      end
      j = math.min(j, n)
      local is_key = inner:match("^%s*:", j + 1) ~= nil
      add(base + i - 1, base + j - 1, is_key and "CurlJsonKey" or "CurlJsonString")
      i = j + 1
    elseif c == "{" and inner:match("^{{%s*[%w_%.%-]+%s*}}", i) then
      -- {{variable}}: no cuenta como llave JSON (se colorea aparte)
      i = i + #inner:match("^{{%s*[%w_%.%-]+%s*}}", i)
    elseif c == "{" or c == "[" then
      depth = depth + 1
      add(base + i - 1, base + i - 1, braces[(depth - 1) % 3 + 1])
      i = i + 1
    elseif c == "}" or c == "]" then
      if depth == 0 then
        add(base + i - 1, base + i - 1, "CurlBodyError")
      else
        add(base + i - 1, base + i - 1, braces[(depth - 1) % 3 + 1])
        depth = depth - 1
      end
      i = i + 1
    elseif c == "," or c == ":" then
      add(base + i - 1, base + i - 1, "CurlJsonPunct")
      i = i + 1
    else
      local number = inner:match("^%-?%d[%d%.eE%+%-]*", i)
      local word = inner:match("^%a+", i)
      if number then
        add(base + i - 1, base + i - 2 + #number, "CurlJsonNumber")
        i = i + #number
      elseif word then
        if word == "true" or word == "false" then
          add(base + i - 1, base + i - 2 + #word, "CurlJsonBoolean")
        elseif word == "null" then
          add(base + i - 1, base + i - 2 + #word, "CurlJsonNull")
        end
        i = i + #word
      else
        i = i + 1
      end
    end
  end
end

-- Analiza un comando (texto) y devuelve marcas y diagnosticos como offsets 1-based inclusivos
local function scan_command(text, vars)
  local marks, diags = {}, {}
  local function add(from, to, group, priority)
    if to >= from then
      table.insert(marks, { from = from, to = to, group = group, priority = priority })
    end
  end
  local function diag(from, to, message)
    table.insert(diags, { from = from, to = math.max(from, to), message = message })
  end

  local function analyze_body(seg)
    local a = seg.from + 1
    local b = seg.open and seg.to or seg.to - 1
    local inner = text:sub(a, b)
    add(seg.from, seg.from, "CurlString")
    if not seg.open then
      add(seg.to, seg.to, "CurlString")
    end
    if not inner:match("^%s*[%[{]") then
      add(a, b, "CurlString")
      return
    end

    local candidate = inner
    if seg.kind == "dq" then
      -- Dentro de comillas dobles el shell quita los backslash: se valida el texto resultante
      candidate = inner:gsub('\\(["\\])', "%1")
    else
      highlight_json(inner, a, add)
    end
    local ok, err = pcall(vim.json.decode, neutralize_dynamic(candidate))
    if ok then
      if seg.kind == "dq" then
        add(a, b, "CurlString")
      end
      return
    end

    local message = "JSON invalido: " .. friendly_json_error(err)
    local index = tonumber(tostring(err):match("at character (%d+)"))
    if seg.kind == "sq" and index then
      local pos = a + math.min(math.max(index, 1), #inner) - 1
      add(pos, pos, "CurlBodyError")
      diag(pos, pos, message .. " (caracter " .. index .. ")")
    else
      add(a, b, "CurlString")
      add(a, b, "CurlBodyError")
      diag(a, b, message)
    end
  end

  local prev_flag = nil
  for index, word in ipairs(read_words(text)) do
    local first = word.segs[1]
    local plain = (#word.segs == 1 and first.kind == "plain") and text:sub(word.from, word.to) or nil
    local next_flag = nil

    if index == 1 and plain == "curl" then
      add(word.from, word.to, "CurlCmd")
    elseif plain and plain:match("^%-") then
      add(word.from, word.to, "CurlFlag")
      next_flag = plain
    else
      local quoted = #word.segs == 1 and first.kind ~= "plain"
      if quoted and first.open then
        add(first.from, first.to, "CurlBodyError")
        diag(first.from, first.from, "Comilla sin cerrar")
      elseif quoted and prev_flag and data_flags[prev_flag] then
        analyze_body(first)
      elseif quoted and prev_flag and header_flags[prev_flag] then
        local inner = text:sub(first.from + 1, first.to - 1)
        local name = inner:match("^([%w%-_]+)%s*:")
        if name then
          add(first.from, first.from + #name, "CurlHeaderName")
          add(first.from + #name + 1, first.to, "CurlString")
        else
          add(first.from, first.to, "CurlString")
        end
      else
        local inner = quoted and text:sub(first.from + 1, first.to - 1) or text:sub(word.from, word.to)
        if prev_flag == "--url" or inner:match("^https?://") or inner:match("^{{[^}]*}}/") then
          add(word.from, word.to, "CurlUrl")
        elseif quoted then
          add(first.from, first.to, "CurlString")
        end
      end
    end
    prev_flag = next_flag
  end

  for from, name, after in text:gmatch(VAR_USE) do
    local defined = vars[name] ~= nil
    add(from, after - 1, defined and "CurlVar" or "CurlVarMissing", 250)
    if not defined then
      diag(from, after - 1, "Variable sin definir: " .. name)
    end
  end
  return marks, diags
end

-- Lineas fuera de un comando curl: definiciones "@nombre = valor" y usos {{nombre}}.
-- Devuelve marcas y diagnosticos con columnas 0-based (fin exclusivo).
local function scan_plain_line(line, vars)
  local marks, diags = {}, {}
  if line:match("^%s*#") then
    return marks, diags
  end
  local lead, name, eq, value = line:match(VAR_DEF)
  if name then
    local c = #lead
    table.insert(marks, { col = c, end_col = c + #name, group = "CurlVarDef" })
    local v = c + #name + #eq
    if #value > 0 then
      table.insert(marks, { col = v, end_col = v + #value, group = "CurlString" })
    end
  end
  for from, var, after in line:gmatch(VAR_USE) do
    local defined = vars[var] ~= nil
    table.insert(marks, { col = from - 1, end_col = after - 1, group = defined and "CurlVar" or "CurlVarMissing", priority = 250 })
    if not defined then
      table.insert(diags, { col = from - 1, end_col = after - 1, message = "Variable sin definir: " .. var })
    end
  end
  return marks, diags
end

local function collect_var_names(lines)
  local vars = {}
  for _, line in ipairs(lines) do
    local n = line:match("^%s*@([%w_%.%-]+)%s*=")
    if n then
      vars[n] = true
    end
  end
  return vars
end

-- Analiza todas las lineas y devuelve marcas y diagnosticos con posiciones del buffer (0-based).
function M.analyze(lines)
  local marks, diagnostics = {}, {}
  local vars = collect_var_names(lines)
  local idx = 1
  while idx <= #lines do
    if lines[idx]:match("^%s*curl%s") or lines[idx]:match("^%s*curl$") then
      local last = command_end(lines, idx)
      local cmd_lines = vim.list_slice(lines, idx, last)
      local text = table.concat(cmd_lines, "\n")

      local starts, offset = {}, 1
      for k, line in ipairs(cmd_lines) do
        starts[k] = offset
        offset = offset + #line + 1
      end
      local function pos(o)
        local k = #starts
        while k > 1 and starts[k] > o do
          k = k - 1
        end
        return idx - 1 + k - 1, o - starts[k]
      end

      local cmd_marks, cmd_diags = scan_command(text, vars)
      for _, m in ipairs(cmd_marks) do
        local row, col = pos(m.from)
        local end_row, end_col = pos(m.to)
        table.insert(marks, {
          row = row,
          col = col,
          end_row = end_row,
          end_col = end_col + 1,
          group = m.group,
          priority = m.priority,
        })
      end
      for _, d in ipairs(cmd_diags) do
        local row, col = pos(d.from)
        local end_row, end_col = pos(d.to)
        table.insert(diagnostics, {
          lnum = row,
          col = col,
          end_lnum = end_row,
          end_col = end_col + 1,
          severity = vim.diagnostic.severity.ERROR,
          message = d.message,
          source = "curl",
        })
      end
      idx = last + 1
    else
      local line_marks, line_diags = scan_plain_line(lines[idx], vars)
      for _, m in ipairs(line_marks) do
        table.insert(marks, {
          row = idx - 1,
          col = m.col,
          end_row = idx - 1,
          end_col = m.end_col,
          group = m.group,
          priority = m.priority,
        })
      end
      for _, d in ipairs(line_diags) do
        table.insert(diagnostics, {
          lnum = idx - 1,
          col = d.col,
          end_lnum = idx - 1,
          end_col = d.end_col,
          severity = vim.diagnostic.severity.ERROR,
          message = d.message,
          source = "curl",
        })
      end
      idx = idx + 1
    end
  end
  return { marks = marks, diagnostics = diagnostics }
end

local function apply(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if vim.api.nvim_buf_line_count(buf) > 20000 then
    vim.diagnostic.reset(ns, buf)
    return
  end
  local result = M.analyze(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  for _, m in ipairs(result.marks) do
    pcall(vim.api.nvim_buf_set_extmark, buf, ns, m.row, m.col, {
      end_row = m.end_row,
      end_col = m.end_col,
      hl_group = m.group,
      priority = m.priority or 200,
      strict = false,
    })
  end
  vim.diagnostic.set(ns, buf, result.diagnostics)
end

local timers = {}

local function schedule(buf)
  local timer = timers[buf]
  if not timer then
    timer = vim.uv.new_timer()
    timers[buf] = timer
  end
  timer:stop()
  timer:start(120, 0, vim.schedule_wrap(function()
    apply(buf)
  end))
end

local function attach(buf, group)
  if vim.b[buf].curl_highlight_attached then
    return
  end
  vim.b[buf].curl_highlight_attached = true
  apply(buf)
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "InsertLeave" }, {
    group = group,
    buffer = buf,
    callback = function()
      schedule(buf)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = buf,
    callback = function()
      local timer = timers[buf]
      if timer then
        timer:stop()
        timer:close()
        timers[buf] = nil
      end
    end,
  })
end

function M.setup()
  setup_highlights()
  local group = vim.api.nvim_create_augroup("curl_highlight", { clear = true })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = M.filetypes,
    callback = function(args)
      attach(args.buf, group)
    end,
  })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = setup_highlights,
  })
  -- Buffers que ya estaban abiertos antes de cargar este modulo
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.tbl_contains(M.filetypes, vim.bo[buf].filetype) then
      attach(buf, group)
    end
  end
end

return M

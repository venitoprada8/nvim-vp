-- Runner SQL sobre nvim-dbee. No llama a psql/mysql: manda la sentencia
-- bajo el cursor (o la seleccion visual) a dbee, que usa las conexiones de
-- ~/.config/dbee/connections.json (plantillas env/exec, sin passwords literales).
local M = {}

local function is_blank(s)
  return s:match("^%s*$") ~= nil
end

local function is_separator(s)
  return s:match("^###") ~= nil
end

-- Parte un bloque en sentencias separadas por ";", ignorando ";" dentro de
-- comillas simples/dobles y comentarios "--". Devuelve { first, last } (1-based, inclusive).
local function split_statements(text)
  local pieces, start, quote, i, n = {}, 1, nil, 1, #text
  while i <= n do
    local c = text:sub(i, i)
    if quote then
      if c == quote then
        quote = nil
      end
    elseif c == "'" or c == '"' then
      quote = c
    elseif c == "-" and text:sub(i + 1, i + 1) == "-" then
      i = text:find("\n", i, true) or n
    elseif c == ";" then
      table.insert(pieces, { first = start, last = i })
      start = i + 1
    end
    i = i + 1
  end
  table.insert(pieces, { first = start, last = n })
  return pieces
end

-- Sentencia que contiene la posicion (row 1-based, col 0-based) o nil.
-- El bloque es el grupo de lineas no vacias contiguas, sin cortar en "###".
function M.statement_at_cursor(lines, row, col)
  if not lines[row] or is_blank(lines[row]) or is_separator(lines[row]) then
    return nil
  end

  local top = row
  while top > 1 and not is_blank(lines[top - 1]) and not is_separator(lines[top - 1]) do
    top = top - 1
  end
  local bottom = row
  while bottom < #lines and not is_blank(lines[bottom + 1]) and not is_separator(lines[bottom + 1]) do
    bottom = bottom + 1
  end

  local block = table.concat(vim.list_slice(lines, top, bottom), "\n")
  local offset = col + 1
  for r = top, row - 1 do
    offset = offset + #lines[r] + 1
  end

  for _, piece in ipairs(split_statements(block)) do
    if offset >= piece.first and offset <= piece.last then
      local text = vim.trim((block:sub(piece.first, piece.last):gsub(";%s*$", "")))
      -- Un trozo que solo tiene comentarios no es una sentencia
      if (text:gsub("%-%-[^\n]*", "")):match("^%s*$") then
        return nil
      end
      return text
    end
  end
  return nil
end

-- Texto de la seleccion visual actual (llamar antes de salir de visual).
function M.selection_text()
  local region = vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = vim.fn.mode() })
  return vim.trim(table.concat(region, "\n"))
end

-- Elige una conexion de dbee y la deja como actual; luego ejecuta on_pick si existe.
function M.pick_connection(on_pick)
  local core = require("dbee.api").core
  local current = core.get_current_connection()
  local items = {}
  for _, source in ipairs(core.get_sources()) do
    for _, conn in ipairs(core.source_get_connections(source:name())) do
      local mark = (current and current.id == conn.id) and "* " or "  "
      table.insert(items, { id = conn.id, name = conn.name, label = mark .. conn.name })
    end
  end
  if #items == 0 then
    vim.notify("No hay conexiones en dbee", vim.log.levels.WARN)
    return
  end
  vim.ui.select(items, {
    prompt = "Conexion SQL",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if not choice then
      return
    end
    core.set_current_connection(choice.id)
    vim.notify("Conexion activa: " .. choice.name)
    if on_pick then
      on_pick()
    end
  end)
end

-- Palabras que nunca deben aparecer fuera de comillas y comentarios.
-- "with" puede esconder escrituras (WITH x AS (DELETE ...)), por eso tambien se bloquean aqui.
local FORBIDDEN = {
  "insert", "update", "delete", "drop", "truncate", "alter", "create", "grant",
  "revoke", "merge", "replace", "into", "call", "exec", "execute", "copy",
  "vacuum", "lock", "attach", "pragma", "reindex", "refresh",
}

-- Quita comentarios y contenido de literales para analizar solo el SQL.
local function strip_literals(text)
  local s = text:gsub("/%*.-%*/", " ")
  s = s:gsub("%-%-[^\n]*", " ")
  s = s:gsub("'[^']*'", "''")
  s = s:gsub('"[^"]*"', '""')
  return s:lower()
end

-- Solo permite sentencias que empiecen por SELECT o WITH y no contengan palabras de escritura.
-- Devuelve true o false, motivo.
function M.check_read_only(text)
  local clean = strip_literals(text)
  for _, piece in ipairs(split_statements(clean)) do
    local body = clean:sub(piece.first, piece.last):gsub(";%s*$", "")
    if body:match("%S") then
      local first = body:match("^%s*(%a+)")
      if first ~= "select" and first ~= "with" then
        return false, "Solo se permiten sentencias SELECT o WITH"
      end
    end
  end
  for _, word in ipairs(FORBIDDEN) do
    if clean:find("%f[%w_]" .. word .. "%f[^%w_]") then
      return false, "Sentencia no permitida: '" .. word .. "' (solo consultas de lectura)"
    end
  end
  return true
end

-- Ejecuta el texto en la conexion actual; si no hay, pide una primero.
function M.run(text)
  if not text or text == "" then
    vim.notify("No hay sentencia SQL bajo el cursor", vim.log.levels.WARN)
    return
  end
  local ok, reason = M.check_read_only(text)
  if not ok then
    vim.notify(reason, vim.log.levels.ERROR)
    return
  end
  local function execute()
    require("dbee").execute(text)
  end
  if require("dbee.api").core.get_current_connection() then
    execute()
  else
    M.pick_connection(execute)
  end
end

-- Cancela las consultas en curso de la conexion actual (sin reiniciar nvim).
function M.cancel()
  local core = require("dbee.api").core
  local conn = core.get_current_connection()
  if not conn then
    vim.notify("No hay conexion activa en dbee", vim.log.levels.WARN)
    return
  end
  local running = { executing = true, retrieving = true }
  local count = 0
  for _, call in ipairs(core.connection_get_calls(conn.id)) do
    if running[call.state] then
      core.call_cancel(call.id)
      count = count + 1
    end
  end
  if count == 0 then
    vim.notify("No hay consultas en curso", vim.log.levels.INFO)
  else
    vim.notify(("Cancelando %d consulta(s) en curso"):format(count), vim.log.levels.WARN)
  end
end

return M

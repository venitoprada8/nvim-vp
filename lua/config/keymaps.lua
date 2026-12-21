-- Keymaps are automatically loaded on the VeryLazy event
-- Default keymaps that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/keymaps.lua
-- Add any additional keymaps here

-- Ctrl+Click: abre la URL bajo el mouse en el navegador, o va a la definicion LSP
require("config.url_open").setup()

-- Ejecutar requests con curl (sin plugins)
-- Acepta dos formatos bajo el cursor:
--   1) Bloque .http separado por "###": "METODO URL", headers "Clave: valor", linea en blanco, body.
--      Una linea "# @insecure" antes de "METODO URL" equivale a curl -k.
--   2) Comando curl copiado tal cual (--location, --header, --data-raw, --form, etc.).
-- Variables: una linea "@base_url = https://api.dev.com" en el archivo, usada como {{base_url}}
--   en la URL, headers o body. Si falta una variable, no se ejecuta y se avisa.
-- La ventana de resultado muestra primero el request enviado (para validar) y luego la respuesta.
--   Se cierra con "q" (mapeo solo de ese buffer).
-- Las opciones de curl no soportadas se ignoran y se avisan con "!!" en la seccion Request.
local function tokenize_shell(text)
  local tokens, current, i, n = {}, nil, 1, #text
  local function push()
    if current then
      table.insert(tokens, current)
      current = nil
    end
  end
  while i <= n do
    local c = text:sub(i, i)
    local continuation = text:match("^\\[ \t]*\r?\n", i)
    if continuation then
      push()
      i = i + #continuation
    elseif c:match("%s") then
      push()
      i = i + 1
    elseif c == "'" then
      local close = text:find("'", i + 1, true) or (n + 1)
      current = (current or "") .. text:sub(i + 1, close - 1)
      i = close + 1
    elseif c == '"' then
      current = current or ""
      i = i + 1
      while i <= n and text:sub(i, i) ~= '"' do
        local ch = text:sub(i, i)
        if ch == "\\" and i < n then
          i = i + 1
          ch = text:sub(i, i)
        end
        current = current .. ch
        i = i + 1
      end
      i = i + 1
    else
      current = (current or "") .. c
      i = i + 1
    end
  end
  push()
  return tokens
end

local body_flags = {
  ["-d"] = true,
  ["--data"] = true,
  ["--data-raw"] = true,
  ["--data-binary"] = true,
  ["--data-ascii"] = true,
}

-- Multipart: se pasan tal cual a curl, que lee los archivos (@ruta) y arma el boundary
local form_flags = {
  ["-F"] = "-F",
  ["--form"] = "-F",
  ["--form-string"] = "--form-string",
}

-- Opciones sin argumento que run_request ya aplica siempre (-sS -i -L)
local applied_flags = {
  ["-L"] = true,
  ["--location"] = true,
  ["-s"] = true,
  ["--silent"] = true,
  ["-S"] = true,
  ["--show-error"] = true,
  ["-i"] = true,
  ["--include"] = true,
}

-- Postman en Windows exporta rutas como "/C:/Users/..."; curl.exe necesita "C:/Users/..."
local function normalize_form_path(value)
  if vim.fn.has("win32") == 0 then
    return value
  end
  return (value:gsub('^([^=]*=[@<]"?)/(%a:[/\\])', "%1%2"))
end

-- Percent-encoding como curl: solo A-Z a-z 0-9 - . _ ~ quedan sin codificar
local function url_encode(value)
  return (value:gsub("[^%w%-%._~]", function(c)
    return string.format("%%%02X", c:byte())
  end))
end

-- --data-urlencode: "nombre=contenido", "=contenido", "contenido", "nombre@archivo", "@archivo"
-- Devuelve el fragmento ya codificado, o nil y un mensaje si el archivo no se puede leer
local function encode_data_urlencode(arg)
  local name, content = arg:match("^([^=@]*)=(.*)$")
  if name then
    return (name ~= "" and (name .. "=") or "") .. url_encode(content)
  end
  local fname, path = arg:match("^([^=@]*)@(.+)$")
  if path then
    local fh = io.open(vim.fn.expand(path), "rb")
    if not fh then
      return nil, "Archivo no encontrado en --data-urlencode: " .. path
    end
    local data = fh:read("*a")
    fh:close()
    return (fname ~= "" and (fname .. "=") or "") .. url_encode(data)
  end
  return url_encode(arg)
end

local function parse_curl(text)
  local tokens = tokenize_shell(text)
  local request = { method = nil, url = nil, headers = {}, body = nil, forms = {}, unsupported = {}, dropped = {}, notes = {} }
  local body_parts = {}
  local last_unsupported = 0
  local i = 1
  while i <= #tokens do
    local t = tokens[i]
    if t == "-X" or t == "--request" then
      request.method = tokens[i + 1]
      i = i + 2
    elseif t == "-H" or t == "--header" then
      table.insert(request.headers, tokens[i + 1])
      i = i + 2
    elseif body_flags[t] then
      -- curl une todos los -d/--data* con "&"
      if tokens[i + 1] then
        table.insert(body_parts, tokens[i + 1])
      end
      i = i + 2
    elseif t == "--data-urlencode" then
      if tokens[i + 1] then
        local encoded, err = encode_data_urlencode(tokens[i + 1])
        if encoded then
          table.insert(body_parts, encoded)
        else
          table.insert(request.notes, err)
        end
      end
      i = i + 2
    elseif t == "--oauth2-bearer" then
      if tokens[i + 1] then
        table.insert(request.headers, "Authorization: Bearer " .. tokens[i + 1])
      end
      i = i + 2
    elseif form_flags[t] then
      if tokens[i + 1] then
        local flag = form_flags[t]
        local value = flag == "-F" and normalize_form_path(tokens[i + 1]) or tokens[i + 1]
        table.insert(request.forms, { flag = flag, value = value })
      end
      i = i + 2
    elseif t == "--url" then
      request.url = tokens[i + 1]
      i = i + 2
    elseif t:match("^https?://") then
      request.url = t
      i = i + 1
    elseif t == "--insecure" then
      request.insecure = true
      i = i + 1
    elseif applied_flags[t] or t:match("^%-[sSLik]+$") then
      -- -k desactiva la verificacion SSL (ej: certificados internos de QA)
      if t:match("^%-[sSLi]*k") then
        request.insecure = true
      end
      i = i + 1
    elseif t:match("^%-") then
      table.insert(request.unsupported, t)
      last_unsupported = i
      i = i + 1
    else
      -- Valor suelto justo despues de un flag no soportado: probablemente su argumento
      if last_unsupported > 0 and last_unsupported == i - 1 then
        table.insert(request.dropped, t)
      end
      i = i + 1
    end
  end
  if #body_parts > 0 then
    request.body = table.concat(body_parts, "&")
  end
  if not request.url then
    return nil
  end
  request.method = request.method or ((request.body or #request.forms > 0) and "POST" or "GET")
  return request
end

-- .http: "METODO URL", headers "Clave: valor", linea en blanco y body
local function parse_http_block(lines)
  local request, headers, body, in_body, insecure = nil, {}, {}, false, false
  for _, line in ipairs(lines) do
    if not request then
      local method, url = line:match("^(%u+)%s+(%S+)")
      if method then
        request = { method = method, url = url, insecure = insecure }
      elseif line:match("^#%s*@insecure%s*$") then
        insecure = true
      end
    elseif in_body then
      table.insert(body, line)
    elseif line:match("^%s*$") then
      in_body = true
    else
      local key, value = line:match("^([%w%-_]+):%s*(.+)$")
      if key then
        table.insert(headers, key .. ": " .. value)
      end
    end
  end
  return request, headers, table.concat(body, "\n")
end

-- Devuelve el texto del comando curl bajo el cursor, o nil si no hay uno.
-- Sigue leyendo lineas mientras terminen en "\" o haya comillas abiertas (body multilinea).
local function extract_curl_command(all, cursor)
  local start
  for i = cursor, 1, -1 do
    if all[i]:match("^###") then
      break
    end
    if all[i]:match("^%s*curl%s") or all[i]:match("^%s*curl$") then
      start = i
      break
    end
  end
  if not start then
    return nil
  end

  local lines, quote = {}, nil
  for i = start, #all do
    local line = all[i]
    table.insert(lines, line)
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
      break
    end
  end
  return table.concat(lines, "\n")
end

-- Devuelve la ruta del archivo de un campo multipart "campo=@ruta" (o "campo=<ruta"), o nil
local function form_file_path(value)
  local rest = value:match("^[^=]*=[@<](.*)$")
  if not rest then
    return nil
  end
  return rest:match('^"([^"]*)"') or rest:match("^[^;]*")
end

-- Headers con secretos: en pantalla se muestran ocultos (curl recibe el valor completo).
-- Para ocultar otro header, agrega su nombre en minusculas.
local secret_headers = {
  ["authorization"] = true,
  ["client-secret"] = true,
  ["client-id"] = true,
  ["cookie"] = true,
}

local function hide(secret)
  local visible = #secret > 12 and secret:sub(1, 6) or ""
  return visible .. "...(oculto)"
end

local function mask_header(header)
  local name, value = header:match("^([^:]+):%s*(.*)$")
  local key = name and vim.trim(name):lower()
  if not key or not secret_headers[key] then
    return header
  end
  -- Authorization conserva el esquema visible (Bearer, Basic, ...)
  if key == "authorization" then
    local scheme, secret = value:match("^(%S+)%s+(.+)$")
    if scheme then
      return name .. ": " .. scheme .. " " .. hide(secret)
    end
  end
  return name .. ": " .. hide(value)
end

-- Arma la seccion "Request" de la ventana de resultado y valida el request
local function describe_request(request)
  local method, url, headers, body = request.method, request.url, request.headers, request.body
  local curl_path = vim.fn.exepath("curl")
  local lines = {
    "### Request",
    "curl: " .. (curl_path ~= "" and curl_path or "NO ENCONTRADO en el PATH"),
    method .. " " .. url,
  }
  if request.insecure then
    table.insert(lines, "-k (verificacion SSL desactivada)")
  end

  local is_json = false
  for _, header in ipairs(headers) do
    table.insert(lines, mask_header(header))
    if header:lower():match("^content%-type:.*json") then
      is_json = true
    end
  end

  local warnings, json_range = {}, nil

  for _, form in ipairs(request.forms or {}) do
    table.insert(lines, form.flag .. " " .. form.value)
    local path = form.flag == "-F" and form_file_path(form.value)
    if path and vim.fn.filereadable(vim.fn.expand(path)) == 0 then
      table.insert(warnings, "Archivo no encontrado: " .. path)
    end
  end

  for _, flag in ipairs(request.unsupported or {}) do
    table.insert(warnings, "Opcion no soportada (se ignoro): " .. flag)
  end
  for _, value in ipairs(request.dropped or {}) do
    table.insert(warnings, "Valor descartado tras opcion no soportada: " .. value)
  end
  for _, note in ipairs(request.notes or {}) do
    table.insert(warnings, note)
  end
  if body and body ~= "" then
    table.insert(lines, "")
    local first = #lines + 1
    for _, line in ipairs(vim.split(body, "\n", { plain = true })) do
      table.insert(lines, (line:gsub("\r$", "")))
    end
    if is_json then
      local ok, err = pcall(vim.json.decode, body)
      if ok then
        json_range = { first, #lines }
      else
        table.insert(warnings, "Body JSON invalido: " .. tostring(err))
      end
    end
  elseif is_json and (method == "POST" or method == "PUT" or method == "PATCH") then
    table.insert(warnings, "Body vacio con Content-Type JSON en " .. method)
  end

  if #warnings > 0 then
    table.insert(lines, "")
    for _, warning in ipairs(warnings) do
      table.insert(lines, "!! " .. warning)
      vim.notify(warning, vim.log.levels.WARN)
    end
  end
  return lines, json_range
end

-- vim.iconv(s, "utf-8", "utf-8") devuelve nil siempre, por eso se valida a mano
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

-- Agrega texto a la lista de lineas, quitando el "\r" final de Windows
local function append_lines(lines, text)
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    table.insert(lines, (line:gsub("\r$", "")))
  end
end

-- Separa la salida de "curl -i" en headers y body.
-- Con -L puede haber varios bloques de headers (redirecciones); el body va despues del ultimo.
local function split_response(raw)
  local headers, rest = {}, raw
  while rest:match("^HTTP/") do
    local s, e = rest:find("\r?\n\r?\n")
    if not s then
      break
    end
    table.insert(headers, rest:sub(1, s - 1))
    rest = rest:sub(e + 1)
  end
  return table.concat(headers, "\n\n"), rest
end

-- Formatea JSON con indentacion de 2 espacios, conservando el orden de las claves y los valores tal cual
local function format_json(text)
  local out, indent, in_string, escape = {}, 0, false, false
  local function newline()
    table.insert(out, "\n" .. string.rep("  ", indent))
  end
  local i, n = 1, #text
  while i <= n do
    local c = text:sub(i, i)
    if in_string then
      table.insert(out, c)
      if escape then
        escape = false
      elseif c == "\\" then
        escape = true
      elseif c == '"' then
        in_string = false
      end
    elseif c == '"' then
      in_string = true
      table.insert(out, c)
    elseif c == "{" or c == "[" then
      local close = c == "{" and "}" or "]"
      if text:match("^%s*(.)", i + 1) == close then
        -- objeto o arreglo vacio: se deja en una linea
        table.insert(out, c .. close)
        i = text:find(close, i + 1, true)
      else
        indent = indent + 1
        table.insert(out, c)
        newline()
      end
    elseif c == "}" or c == "]" then
      indent = indent - 1
      newline()
      table.insert(out, c)
    elseif c == "," then
      table.insert(out, c)
      newline()
    elseif c == ":" then
      table.insert(out, ": ")
    elseif not c:match("%s") then
      table.insert(out, c)
    end
    i = i + 1
  end
  return table.concat(out)
end

-- Colores de la ventana de resultado (enlazados al colorscheme activo)
local result_ns = vim.api.nvim_create_namespace("curl_request_result")

local function setup_highlights()
  local links = {
    CurlTitle = "Title",
    CurlMethod = "Keyword",
    CurlHeaderName = "Identifier",
    CurlStatusOk = "DiagnosticOk",
    CurlStatusRedirect = "DiagnosticWarn",
    CurlStatusError = "DiagnosticError",
    CurlWarning = "DiagnosticWarn",
    CurlError = "DiagnosticError",
    CurlJsonKey = "@property",
    CurlJsonString = "String",
    CurlJsonNumber = "Number",
    CurlJsonBoolean = "Boolean",
    CurlJsonNull = "Constant",
  }
  for group, target in pairs(links) do
    vim.api.nvim_set_hl(0, group, { link = target, default = true })
  end
end

local function mark(buf, row, col, end_col, group)
  vim.api.nvim_buf_set_extmark(buf, result_ns, row, col, { end_col = end_col, hl_group = group })
end

-- Colorea una linea de JSON: claves, strings, numeros, booleanos y null
local function highlight_json_line(buf, row, line)
  local i, n = 1, #line
  while i <= n do
    if line:sub(i, i) == '"' then
      local j = i + 1
      while j <= n and line:sub(j, j) ~= '"' do
        j = j + (line:sub(j, j) == "\\" and 2 or 1)
      end
      local is_key = line:match("^%s*:", j + 1) ~= nil
      mark(buf, row, i - 1, math.min(j, n), is_key and "CurlJsonKey" or "CurlJsonString")
      i = j + 1
    else
      local number = line:match("^%-?%d[%d%.eE%+%-]*", i)
      local word = line:match("^%a+", i)
      if number then
        mark(buf, row, i - 1, i - 1 + #number, "CurlJsonNumber")
        i = i + #number
      elseif word then
        if word == "true" or word == "false" then
          mark(buf, row, i - 1, i - 1 + #word, "CurlJsonBoolean")
        elseif word == "null" then
          mark(buf, row, i - 1, i - 1 + #word, "CurlJsonNull")
        end
        i = i + #word
      else
        i = i + 1
      end
    end
  end
end

-- Colorea la ventana: titulos, avisos, status HTTP, metodo, nombres de headers y los bodies JSON
local function highlight_result(buf, lines, json_ranges)
  setup_highlights()
  local in_json = {}
  for _, range in ipairs(json_ranges) do
    for i = range[1], range[2] do
      in_json[i] = true
    end
  end

  for i, line in ipairs(lines) do
    local row = i - 1
    local status = line:match("^HTTP/%S+%s+(%d)%d%d")
    local method = line:match("^(%u+)%s+%S")
    local header = line:match("^([%w%-]+):")
    if in_json[i] then
      highlight_json_line(buf, row, line)
    elseif line:match("^###") then
      mark(buf, row, 0, #line, "CurlTitle")
    elseif line:match("^!! ") then
      mark(buf, row, 0, #line, "CurlWarning")
    elseif line:match("^curl termino") then
      mark(buf, row, 0, #line, "CurlError")
    elseif status then
      local group = status == "2" and "CurlStatusOk" or (status == "4" or status == "5") and "CurlStatusError"
        or "CurlStatusRedirect"
      mark(buf, row, 0, #line, group)
    elseif method then
      mark(buf, row, 0, #method, "CurlMethod")
    elseif header then
      mark(buf, row, 0, #header, "CurlHeaderName")
    end
  end
end

-- Valores dinamicos: reemplaza $(date +FORMATO) por os.date(FORMATO), sin pasar por ningun shell.
-- Acepta "date +%Y" y "date+%Y". Cualquier otro $(...) se deja literal (no se ejecuta nada).
local function uuid_v4()
  local bytes = vim.uv.random and vim.uv.random(16)
  local b = {}
  for i = 1, 16 do
    b[i] = bytes and bytes:byte(i) or math.random(0, 255)
  end
  b[7] = (b[7] % 16) + 0x40
  b[9] = (b[9] % 64) + 0x80
  local hex = {}
  for i = 1, 16 do
    hex[i] = string.format("%02x", b[i])
  end
  local s = table.concat(hex)
  return table.concat({ s:sub(1, 8), s:sub(9, 12), s:sub(13, 16), s:sub(17, 20), s:sub(21, 32) }, "-")
end

-- Lista blanca: $(date +FORMATO) y $(uuidgen). Cada $(uuidgen) genera un UUID v4 distinto.
local function expand_dynamic(text)
  if type(text) ~= "string" or not text:find("$(", 1, true) then
    return text
  end
  text = text:gsub("%$%(%s*date%s*%+([^)]*)%)", function(fmt)
    local ok, out = pcall(os.date, fmt)
    if ok then
      return out
    end
  end)
  text = text:gsub("%$%(%s*uuidgen%s*%)", uuid_v4)
  return text
end

local function expand_request(request)
  request.url = expand_dynamic(request.url)
  request.body = expand_dynamic(request.body)
  for i, header in ipairs(request.headers or {}) do
    request.headers[i] = expand_dynamic(header)
  end
  for _, form in ipairs(request.forms or {}) do
    form.value = expand_dynamic(form.value)
  end
end

local function run_request(request)
  expand_request(request)
  local method, url, headers, body = request.method, request.url, request.headers, request.body
  local args = { "curl", "-sS", "-i", "-L", "-X", method, url }
  if request.insecure then
    table.insert(args, "-k")
  end
  for _, header in ipairs(headers) do
    vim.list_extend(args, { "-H", header })
  end
  for _, form in ipairs(request.forms or {}) do
    vim.list_extend(args, { form.flag, form.value })
  end

  local opts = { text = true }
  if body and body ~= "" then
    vim.list_extend(args, { "--data-binary", "@-" })
    opts.stdin = body
  end

  local lines, request_json = describe_request(request)
  local json_ranges = {}
  if request_json then
    table.insert(json_ranges, request_json)
  end

  vim.notify(method .. " " .. url, vim.log.levels.INFO)
  local result = vim.system(args, opts):wait()

  vim.list_extend(lines, { "", "### Response" })
  if result.code ~= 0 then
    table.insert(lines, "curl termino con codigo " .. result.code)
    -- curl.exe (schannel) escribe los errores de Windows en CP1252; sin convertir rompen el yank
    local stderr = result.stderr or ""
    if not is_utf8(stderr) then
      stderr = vim.iconv(stderr, "cp1252", "utf-8") or stderr
    end
    append_lines(lines, stderr)
  else
    local response_headers, response_body = split_response(result.stdout or "")
    if response_headers ~= "" then
      append_lines(lines, response_headers)
    end
    if response_body ~= "" then
      table.insert(lines, "")
      local is_json = pcall(vim.json.decode, response_body)
      local first = #lines + 1
      append_lines(lines, is_json and format_json(response_body) or response_body)
      if is_json then
        table.insert(json_ranges, { first, #lines })
      end
    end
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  highlight_result(buf, lines, json_ranges)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false
  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, silent = true, desc = "Cerrar resultado" })
  vim.cmd("botright 15split")
  vim.api.nvim_win_set_buf(0, buf)
end

-- Variables del archivo: lineas "@nombre = valor" (en cualquier parte del buffer).
-- Se usan como {{nombre}}. Un valor puede referenciar variables definidas antes.
local VAR_PATTERN = "{{%s*([%w_%.%-]+)%s*}}"

local function apply_vars(text, vars, missing)
  return (text:gsub(VAR_PATTERN, function(name)
    if vars[name] ~= nil then
      return vars[name]
    end
    missing[name] = true
  end))
end

local function collect_vars(all)
  local vars = {}
  for _, line in ipairs(all) do
    local name, value = line:match("^%s*@([%w_%.%-]+)%s*=%s*(.-)%s*$")
    if name then
      vars[name] = apply_vars(value, vars, {})
    end
  end
  return vars
end

-- Avisa y devuelve true si quedaron variables sin definir.
local function report_missing(missing)
  local names = vim.tbl_keys(missing)
  if #names == 0 then
    return false
  end
  table.sort(names)
  vim.notify("Variable sin definir: " .. table.concat(names, ", "), vim.log.levels.ERROR)
  return true
end

local function send_request()
  local all = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local cursor = vim.api.nvim_win_get_cursor(0)[1]
  local vars = collect_vars(all)
  local missing = {}

  local curl_text = extract_curl_command(all, cursor)
  if curl_text then
    curl_text = apply_vars(curl_text, vars, missing)
    if report_missing(missing) then
      return
    end
    local request = parse_curl(curl_text)
    if not request then
      vim.notify("No se encontro una URL en el comando curl", vim.log.levels.ERROR)
      return
    end
    run_request(request)
    return
  end

  -- Bloque .http: entre dos lineas "###"
  if vim.bo.filetype ~= "http" then
    vim.notify("Pon el cursor en un comando curl o en un bloque de un archivo .http", vim.log.levels.WARN)
    return
  end

  local start = 1
  for i = cursor, 1, -1 do
    if all[i]:match("^###") then
      start = i + 1
      break
    end
  end
  local stop = #all
  for i = cursor + 1, #all do
    if all[i]:match("^###") then
      stop = i - 1
      break
    end
  end

  local block = {}
  for i = start, stop do
    table.insert(block, apply_vars(all[i], vars, missing))
  end
  if report_missing(missing) then
    return
  end

  local request, headers, body = parse_http_block(block)
  if not request then
    vim.notify("No se encontro una linea METODO URL en este bloque", vim.log.levels.ERROR)
    return
  end

  run_request({ method = request.method, url = request.url, headers = headers, body = body, insecure = request.insecure })
end

vim.keymap.set("n", "<leader>Rs", send_request, { desc = "Ejecutar request (curl)" })

-- Largo de palabra y linea, sin contar comillas simples ni dobles
local function strip_quotes(s)
  return (s:gsub("[\"']", ""))
end

-- Texto entre comillas (simples o dobles) que contiene el cursor, o nil
local function quoted_at_cursor()
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1
  for _, q in ipairs({ '"', "'" }) do
    local pos = 1
    while true do
      local open = line:find(q, pos, true)
      if not open then
        break
      end
      local close = line:find(q, open + 1, true)
      if not close then
        break
      end
      if col >= open and col <= close then
        return line:sub(open + 1, close - 1)
      end
      pos = close + 1
    end
  end
  return nil
end

-- Dentro de comillas: cuenta todo lo de adentro. Fuera de comillas: el WORD bajo el cursor sin comillas.
vim.keymap.set("n", "<leader>nw", function()
  local text = quoted_at_cursor() or strip_quotes(vim.fn.expand("<cWORD>"))
  vim.notify(("word -> %d"):format(vim.fn.strchars(text)))
end, { desc = "Largo de texto entre comillas o palabra" })

vim.keymap.set("n", "<leader>nl", function()
  local clean = strip_quotes(vim.api.nvim_get_current_line())
  vim.notify(("linea -> %d"):format(vim.fn.strchars(clean)))
end, { desc = "Largo de linea (sin comillas)" })

-- Runner SQL sobre nvim-dbee (modulo en lua/config/sql_runner.lua)
local sql = require("config.sql_runner")

vim.keymap.set("n", "<leader>Rq", function()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  sql.run(sql.statement_at_cursor(vim.api.nvim_buf_get_lines(0, 0, -1, false), row, col))
end, { desc = "Ejecutar sentencia SQL bajo el cursor (dbee)" })

vim.keymap.set("x", "<leader>Rq", function()
  local text = sql.selection_text()
  vim.cmd("normal! \27")
  sql.run(text)
end, { desc = "Ejecutar seleccion SQL (dbee)" })

vim.keymap.set("n", "<leader>Rc", function()
  sql.pick_connection()
end, { desc = "Elegir conexion SQL (dbee)" })

vim.keymap.set("n", "<leader>Rx", function()
  sql.cancel()
end, { desc = "Cancelar consulta SQL en curso (dbee)" })

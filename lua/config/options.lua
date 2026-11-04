-- Options are automatically loaded before lazy.nvim startup
-- Default options that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/options.lua
-- Add any additional options here

-- Configurar Git Bash como el shell interno de Neovim SOLO en Windows.
-- Se usa path absoluto para no depender del PATH al resolver bash.exe.
-- En macOS y Linux se respeta el shell del sistema ($SHELL, p. ej. zsh).
if vim.fn.has("win32") == 1 then
  local bash_options = {
    shell = "C:/PROGRA~1/Git/usr/bin/bash.exe",
    shellcmdflag = "-c",
    shellredir = ">%s 2>&1",
    shellpipe = "2>&1 | tee",
    shellquote = "",
    shellxquote = "",
  }

  for option, value in pairs(bash_options) do
    vim.opt[option] = value
  end
end

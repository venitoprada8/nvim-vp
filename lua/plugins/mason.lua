-- Tools que Mason debe instalar automaticamente para tus stacks.
-- LazyVim instalara los LSPs declarados por cada extra (lang.typescript,
-- lang.python, lang.java, lang.rust) al activarlos con :LazyExtras; aqui
-- dejamos formatters/linters/debuggers complementarios.
return {
  {
    "mason-org/mason.nvim",
    opts = {
      ensure_installed = {
        -- Lua
        "stylua",
        -- Bash
        "shfmt",
        "shellcheck",
        -- Python
        "ruff",
        "mypy",
        -- TypeScript / JavaScript
        "prettier",
        "eslint_d",
        -- Java (Spring Boot)
        "google-java-format",
        "java-debug-adapter",
        "java-test",
      },
    },
  },
}

-- nvim-dbee: database client (postgres, mysql/mariadb, mongodb, redis).
--
-- Security notes:
--   * Connections live OUTSIDE this repo and OUTSIDE stdpath("data"), so a plugin
--     update or wiping nvim-data does not lose them:
--         ~/.config/dbee/connections.json
--   * That file must hold templates only, never literal passwords:
--         {{ env `VAR` }}                                  local (podman) databases
--         {{ exec `node <helper> <secret-id> password` }}  remote (AWS Secrets Manager)
--     See ~/.config/dbee/README.md and ~/.config/dbee/connections.example.json
--   * dbee writes its call log to a fixed path (/tmp/dbee-calllog.json, which on
--     Windows resolves to <current drive>:\tmp\). It is not configurable; see the
--     README for how to review and clear it.
--   * Install compiles the backend from source (go build) instead of downloading
--     a prebuilt binary, because the upstream installer does not verify checksums.
--     Requires Go (and a C compiler for cgo drivers) in PATH.
--   * dbee is alpha software: keep the commit pinned in lazy-lock.json.
local connections_file = vim.fs.normalize((vim.uv.os_homedir() or "~") .. "/.config/dbee/connections.json")

return {
  {
    "kndndrj/nvim-dbee",
    dependencies = { "MunifTanjim/nui.nvim" },
    cmd = "Dbee",
    keys = {
      {
        "<leader>Q",
        function()
          require("dbee").toggle()
        end,
        desc = "Toggle Dbee (database client)",
      },
    },
    build = function()
      require("dbee").install("go")
    end,
    opts = function()
      local sources = require("dbee.sources")
      return {
        -- Only the explicit file outside the repo. No default state/cache file,
        -- and no EnvSource, so nothing else can persist connection data.
        sources = { sources.FileSource:new(connections_file) },
      }
    end,
    config = function(_, opts)
      require("dbee").setup(opts)
    end,
  },
}

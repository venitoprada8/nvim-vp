-- jdtls (the Java LSP server) needs Java 25 to RUN, while the system PATH
-- may point to another version. We tell the jdtls launcher to use JDK 25.
-- This does NOT change the Java used to compile your projects (that is defined
-- by build.gradle / pom.xml); it only sets the server runtime.
--
-- JDKs are discovered per machine, so the same config works on Windows, macOS
-- and Linux:
--   * ~/.sdkman/candidates/java/*  (all platforms; the "current" link is skipped)
--   * ~/.jdks/*                    (Windows IntelliJ/other installs)
-- The major version is the first number in the folder name ("25-tem",
-- "21.0.5-tem", "ms-17.0.19"). jdtls picks the runtime that matches each
-- project's Java level (e.g. sourceCompatibility 17 uses JavaSE-17).
local SERVER_JAVA_MAJOR = 25
local DEFAULT_RUNTIME_MAJOR = 21

local function discover_jdks()
  local home = vim.fs.normalize(vim.uv.os_homedir() or "~")
  local roots = { home .. "/.sdkman/candidates/java", home .. "/.jdks" }
  local found = {} -- major -> path (first root wins)
  for _, root in ipairs(roots) do
    local ok, entries = pcall(vim.fn.readdir, root)
    if ok then
      for _, name in ipairs(entries) do
        local path = root .. "/" .. name
        local major = tonumber(name:match("%d+"))
        if name ~= "current" and major and not found[major] and vim.fn.isdirectory(path) == 1 then
          found[major] = path
        end
      end
    end
  end
  return found
end

return {
  {
    "mfussenegger/nvim-jdtls",
    opts = function(_, opts)
      local jdks = discover_jdks()

      local server = jdks[SERVER_JAVA_MAJOR]
      if server then
        local exe = vim.fn.has("win32") == 1 and "/bin/java.exe" or "/bin/java"
        opts.cmd = opts.cmd or {}
        vim.list_extend(opts.cmd, { "--java-executable", server .. exe })
      else
        vim.notify("jdtls: JDK " .. SERVER_JAVA_MAJOR .. " not found in SDKMAN (sdk install java 25-tem)", vim.log.levels.WARN)
      end

      local runtimes = {}
      local majors = vim.tbl_keys(jdks)
      table.sort(majors)
      for _, major in ipairs(majors) do
        local runtime = { name = "JavaSE-" .. major, path = jdks[major] }
        if major == DEFAULT_RUNTIME_MAJOR then
          runtime.default = true
        end
        table.insert(runtimes, runtime)
      end

      opts.settings = vim.tbl_deep_extend("force", opts.settings or {}, {
        java = { configuration = { runtimes = runtimes } },
      })
    end,
  },
}

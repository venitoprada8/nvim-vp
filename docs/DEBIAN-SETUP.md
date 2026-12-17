# Debian server setup

How to reuse this Neovim config (LazyVim + Java, JSON and SQL extras) on a fresh Debian server.

## Config locations

| System  | Path                                      |
| ------- | ----------------------------------------- |
| Windows | `C:\Users\venpra\AppData\Local\nvim`      |
| Debian  | `${XDG_CONFIG_HOME:-$HOME/.config}/nvim`  |

Plugin data lives elsewhere (`nvim-data` on Windows, `~/.local/share/nvim` on Linux) and is NOT part of the repo.
Versions are pinned by `lazy-lock.json`, which is committed.

## What the config needs

| Requirement              | Why                                               |
| ------------------------ | ------------------------------------------------- |
| Neovim >= 0.11.2         | LazyVim (assumed minimum; adjust `MIN_NVIM` in the script if `:checkhealth` says otherwise) |
| git, curl, unzip, tar    | plugin and Mason downloads                        |
| build-essential          | Treesitter parsers and dbee (cgo)                 |
| ripgrep, fd, fzf         | search pickers                                    |
| jq                       | JSON tooling                                      |
| Go                       | dbee is compiled from source (`go build`)         |
| Node.js, npm             | Mason LSP servers, dbee secrets helper            |
| python3, python3-venv    | Mason Python tools                                |
| SDKMAN + JDK 25 (and 21) | jdtls runs on JDK 25; 21 is the default runtime   |

## Step by step

### 1. Publish the config (from Windows)

```powershell
cd $env:LOCALAPPDATA\nvim
git remote -v
git remote add origin git@github.com:<user>/nvim-config.git   # only if no remote
git push -u origin main
```

Use a private repository and check that no secrets are tracked.
dbee connections are stored outside the repo (`~/.config/dbee/connections.json`).

### 2. Install system packages (Debian)

```bash
sudo apt update
sudo apt install -y git curl wget unzip tar gzip build-essential \
  ripgrep fd-find fzf xclip jq golang-go nodejs npm python3 python3-venv
sudo ln -sf "$(which fdfind)" /usr/local/bin/fd
```

If the apt Go is too old for dbee, install a newer one from go.dev.

### 3. Install Neovim (official tarball)

The apt package is usually too old for LazyVim.

```bash
curl -LO https://github.com/neovim/neovim/releases/latest/download/nvim-linux-x86_64.tar.gz
sudo rm -rf /opt/nvim-linux-x86_64
sudo tar -C /opt -xzf nvim-linux-x86_64.tar.gz
sudo ln -sf /opt/nvim-linux-x86_64/bin/nvim /usr/local/bin/nvim
nvim --version | head -1
```

On ARM use `nvim-linux-arm64.tar.gz`.

### 4. Install Java with SDKMAN

```bash
curl -s "https://get.sdkman.io" | bash
source ~/.sdkman/bin/sdkman-init.sh
sdk install java 25-tem
sdk install java 21.0.5-tem
```

`lua/plugins/java.lua` discovers JDKs under `~/.sdkman/candidates/java` and `~/.jdks`.

### 5. Clone the config

```bash
[ -d ~/.config/nvim ] && mv ~/.config/nvim ~/.config/nvim.bak
git clone git@github.com:<user>/nvim-config.git ~/.config/nvim
```

For a new server, create a key with `ssh-keygen -t ed25519` and register it as a read-only deploy key, or clone over HTTPS.

### 6. First start

```bash
nvim --headless "+Lazy! restore" +qa
nvim
```

`restore` installs the exact versions from `lazy-lock.json`. `sync` would update them, so avoid it on first install.
Inside Neovim run `:Mason` and `:checkhealth`.

### 7. dbee connections

```bash
mkdir -p ~/.config/dbee
scp <windows-host>:<path>/connections.json ~/.config/dbee/connections.json
chmod 600 ~/.config/dbee/connections.json
```

The file must hold templates only (`{{ env `VAR` }}` or `{{ exec `...` }}`), never literal passwords.
Then run `:Lazy build nvim-dbee` inside Neovim.

## Validation

```bash
bash ~/.config/nvim/scripts/validate-debian.sh
```

Checks: OS, Neovim version, config files, required tools, JDK 25, dbee connections file, headless startup and clipboard.
Output uses `[ OK ]`, `[WARN]` and `[FAIL]`. Exit code is 0 when there is no FAIL, otherwise 1.

## Platform differences

- `options.lua` sets a Git Bash shell only when `vim.fn.has("win32") == 1`, so Linux ignores it.
- Clipboard: without a display, `xclip` does not help. Neovim 0.10+ supports OSC52 over SSH if your terminal allows it.
- `keymaps.lua` normalizes Postman paths like `/C:/Users/...` only on Windows.

## Troubleshooting

| Symptom                        | Check                                                         |
| ------------------------------ | ------------------------------------------------------------- |
| Startup errors about APIs      | `nvim --version`; install the official tarball                |
| Treesitter build fails         | `build-essential` installed? `gcc --version`                  |
| jdtls does not start           | JDK 25 present in `~/.sdkman/candidates/java`                 |
| `:Dbee` fails to build         | `go version`, gcc present, run `:Lazy build nvim-dbee`        |
| Plugins differ from Windows    | You ran `sync` instead of `restore`; run `Lazy! restore`      |

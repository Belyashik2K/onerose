<div align="center">

# onerose

**Warm-monochrome terminal environment with a single pastel-rose accent (`#f5849a`) for macOS and Linux.**

[![CI](https://github.com/Belyashik2K/onerose/actions/workflows/ci.yml/badge.svg)](https://github.com/Belyashik2K/onerose/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/Belyashik2K/onerose?label=release&labelColor=171716&color=f5849a)](https://github.com/Belyashik2K/onerose/releases/latest)
![Platforms](https://img.shields.io/badge/platforms-macOS%20%7C%20Linux%20%7C%20WSL2-222220?labelColor=171716&color=a8a8a2)
![Shell](https://img.shields.io/badge/shell-Zsh%20%2B%20Starship-222220?labelColor=171716&color=a8a8a2)
[![License: MIT](https://img.shields.io/badge/license-MIT-222220?labelColor=171716&color=a8a8a2)](LICENSE)

<br />

<img src="assets/preview.gif" alt="onerose terminal preview" width="880" />

</div>

- **Offline Zsh + Starship setup** — zero runtime network calls, no Oh My Zsh, single cross-platform `config/`.
- **Warm monochrome + pastel rose** — `#0e0e0e` surfaces, `#f2f2ee` ink, `#f5849a` accent, automatic OS badge (`ONEROSE_MARK` override).
- **SSH status banner (`ff`)** — Braille rose with CPU/RAM/disk/net/Docker/alerts, shown automatically on SSH login only.
- **Reversible install** — `--user` and `--system` modes with primary backups, state manifest, and `--uninstall`.

## Install

> Requires a **Nerd Font** in your terminal (e.g. **JetBrainsMono Nerd Font** or **MesloLGS NF**).  
> Supports **macOS** (Homebrew), **Debian 12–13**, **Ubuntu 22.04–26.04**, **Arch Linux**, and **WSL2** (missing `starship`/`eza`/`git-delta` on older `apt` distros are downloaded with SHA-256 verification).

```sh
# macOS or Linux (current user only)
curl -fsSL https://raw.githubusercontent.com/Belyashik2K/onerose/main/install.sh | bash -s -- --user

# Linux system-wide (root, regular local users, and new accounts)
curl -fsSL https://raw.githubusercontent.com/Belyashik2K/onerose/main/install.sh | sudo bash -s -- --system

# Offline / image build from a local clone
sudo ./install.sh --system --offline
```

`--system` switches `root`, regular local `bash`/`sh`/`dash` users, and `useradd`/`adduser` defaults to Zsh while preserving personal files (pass `-s /usr/sbin/nologin` for `useradd -r` service accounts). Re-running in the same mode updates configs in place (including upgrades from `monorose`).

## Uninstall / Rollback

`install.sh` tracks its first-install state (`/var/lib/onerose/state` or `~/.local/state/onerose/state`) so you can cleanly revert configs, starter files, and login shells without removing system packages. Add `--dry-run` to preview first.

```sh
# System-wide rollback (Linux)
curl -fsSL https://raw.githubusercontent.com/Belyashik2K/onerose/main/install.sh | sudo bash -s -- --uninstall --system

# User-level rollback (macOS / Linux)
curl -fsSL https://raw.githubusercontent.com/Belyashik2K/onerose/main/install.sh | bash -s -- --uninstall --user

# Also remove saved host mark and binaries downloaded by install.sh
sudo ./install.sh --uninstall --system --purge
```

Personal edits outside managed `# >>> onerose >>>` blocks and modified `~/.zshrc`/`.hushlogin` files are preserved. On older installs without a state manifest (`v1.1.1` and earlier), `--uninstall` restores the earliest `*.onerose.bak.*` backups and leaves login shells untouched unless you pass `--restore-shell /bin/bash`.

<details>
<summary>All installer flags</summary>

| Flag | Description |
| --- | --- |
| `--user` / `--system` | User-level (`~/.config/onerose`, `~/.local/bin`) or Linux system-wide (`/etc/zsh/zshrc`, `/etc/onerose`, `/usr/local/bin`). |
| `--offline` | Copy local `config/` only, no network or package manager (implies `--no-packages --no-chsh`). |
| `--no-packages` | Skip `brew` / `apt` / `pacman` package installation. |
| `--mark <value>` | Set persistent host badge (`~/.config/onerose/mark` or `/etc/onerose-mark`). |
| `--keep-motd` | Do not create `~/.hushlogin`. |
| `--no-chsh` | Do not change or restore login shells and new-account defaults. |
| `--uninstall` | Revert an installation using its state manifest (or safe fallback). |
| `--purge` | With `--uninstall`: also remove host mark and binaries downloaded by `install.sh`. |
| `--restore-shell <path>` | With `--uninstall` when no state manifest exists: switch Zsh accounts and defaults back to `<path>`. |
| `--dry-run` | Print planned actions without modifying files. |

</details>

## Included Tools & Shortcuts

| Tool | Shortcut | Role |
| --- | --- | --- |
| `starship` | prompt | Two-line frame, OS badge, Git status, active `.venv`, exit code, clock |
| `eza` | `ls`, `ll`, `lla`, `lt` | Monochrome file lists & trees with Nerd Font icons and Git status |
| `bat` / `fd` / `ripgrep` | `bat`, `fd`, `rg` | Syntax-highlighted viewer and fast file/text search (`batcat`/`fdfind` auto-aliased) |
| `fzf` / `zoxide` | `Ctrl+R`, `Ctrl+T`, `z` | Fuzzy history/file search and smart directory jumping |
| `git-delta` | `gd`, `gs`, `gl` | Dark syntax-highlighted Git diffs (linked only when `delta` is installed) |
| `duf` / `btop` | `df`, `btop` | Disk usage overview and system monitor |
| `onerose-banner` | `ff` | Compact SSH status banner (`< 100` cols collapses cleanly) |
| `zsh-autosuggestions` & `zsh-syntax-highlighting` | automatic | Muted inline suggestions and calm command highlighting |

## Customization

```sh
# Host badge override (precedence: ONEROSE_MARK > ~/.config/onerose/mark > /etc/onerose-mark > auto OS icon)
export ONEROSE_MARK="prod"
echo prod | sudo tee /etc/onerose-mark

# Banner mode: auto (SSH login only, default) | always | never
export ONEROSE_BANNER=auto
```

Palette: backgrounds `#0e0e0e` / `#171716` / `#222220` · borders `#2b2b29` / `#3a3a37` / `#47453f` · text `#f2f2ee` / `#a8a8a2` / `#7a7a73` / `#5e5b55` · accent `#f5849a` · status `#9be15d` / `#ff6b6b`.

## Demo & Tests

```sh
# Interactive Docker preview (debian | ubuntu | arch)
docker compose -f demo/compose.yaml run --rm -u demo debian zsh -l

# Automated test suite (local isolated HOME + all 6 Docker distros)
./tests/test-install.sh all   # or: local | debian12 | debian13 | ubuntu22 | ubuntu24 | ubuntu26 | arch
```

Optional [Task](https://taskfile.dev/) shortcuts are in `Taskfile.yml` (`task install`, `task update`, `task uninstall`, `task demo:debian`, `task test`).

## License

[MIT](LICENSE)

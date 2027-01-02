#!/usr/bin/env bash
set -euo pipefail

# onerose installer · macOS (Homebrew) & Linux (Debian 13, Ubuntu 24.04, Arch)
# Compatible with Bash 3.2+ (default /bin/bash on macOS) and GNU Bash 5+.

ONEROSE_REPO="${ONEROSE_REPO:-${MONOROSE_REPO:-Belyashik2K/onerose}}"
ONEROSE_REF="${ONEROSE_REF:-${MONOROSE_REF:-main}}"

# Pinned official releases for distros where tools are missing from native repos
# (e.g. Debian 12, Ubuntu 22.04, Ubuntu 24.04)
STARSHIP_VERSION="v1.28.1"
STARSHIP_SHA256_X86_64="e37c84a07c3ed34da273934c2474380ddac1f1c67a6593051e8a938b04e3e168"
STARSHIP_SHA256_AARCH64="d75976c3c9dc52da148657e7615ac04f7aa93ae0c87e5c67cd938e252812bdb4"

EZA_VERSION="v0.23.5"
EZA_SHA256_X86_64="e06eebab74b73d6b7d51a796a353824b001bea82df077706382e100815d28904"
EZA_SHA256_AARCH64="40b87ae8628aa2ff0f0d2dc24ab52f689631366385c3da630bae745671fd71ec"

DELTA_VERSION="0.25.0"
DELTA_SHA256_X86_64="40a419159a6edcc8f8e23cdb68c7cbc6bb3648410e3d0261f680894ce57e9960"
DELTA_SHA256_AARCH64="116f1fc17f8eb68a41c2fb80222b6a5ff6c864403b224b7da71eb98264df6db8"

MODE=""
OFFLINE=0
NO_PACKAGES=0
KEEP_MOTD=0
NO_CHSH=0
DRY_RUN=0
UNINSTALL=0
PURGE=0
RESTORE_SHELL=""
MARK_VALUE=""
MARK_SET=0
SOURCE_DIR=""
TMP_DIR=""
STATE_DIR=""
STATE_FILE=""
BACKUP_DIR=""
STARTER_ZSHRC_LINE="# User overrides can go here; defaults come from /etc/zsh/zshrc"

log()  { printf '[onerose] %s\n' "$*"; }
warn() { printf '[onerose] warning: %s\n' "$*" >&2; }
die()  { printf '[onerose] error: %s\n' "$*" >&2; exit 1; }

cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

usage() {
    cat << 'EOF'
Usage: install.sh [OPTIONS]

Install onerose or upgrade an existing monorose installation on macOS or Linux.

Options:
  --user            Install for the current user (~/.config/onerose, ~/.local/bin)
                    Default on macOS and non-root Linux.
  --system          Install system-wide on Linux (/etc/zsh/zshrc, /etc/starship.toml,
                    /etc/onerose/gitconfig, /usr/local/bin/onerose-banner).
                    Set Zsh for root, regular local Bash/sh/dash users and new
                    accounts (useradd and Debian/Ubuntu adduser).
                    Default on Linux when run as root.
  --offline         Do not access the network; copy configs only from local config/.
                    Implies --no-packages and --no-chsh.
  --no-packages     Skip installing packages via brew/apt/pacman.
  --mark <value>    Set a custom host badge override (replaces auto OS icon).
  --keep-motd       Skip .hushlogin in home directories and /etc/skel.
  --no-chsh         Keep existing login shells and new-account defaults.
  --source <dir>    Path to repository root containing config/.
  --uninstall       Revert an onerose installation (--user or --system).
  --purge           With --uninstall: also remove host mark and downloaded binaries.
  --restore-shell <shell>
                    With --uninstall when no state manifest exists: switch Zsh
                    accounts and new-user defaults back to <shell> (e.g. /bin/bash).
  --dry-run         Print actions without modifying the system.
  -h, --help        Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --user)        MODE="user" ;;
        --system)      MODE="system" ;;
        --offline)     OFFLINE=1; NO_PACKAGES=1; NO_CHSH=1 ;;
        --no-packages) NO_PACKAGES=1 ;;
        --keep-motd)   KEEP_MOTD=1 ;;
        --no-chsh)     NO_CHSH=1 ;;
        --dry-run)     DRY_RUN=1 ;;
        --uninstall)   UNINSTALL=1 ;;
        --purge)       PURGE=1 ;;
        --restore-shell)
            [[ $# -ge 2 ]] || die "--restore-shell requires a shell path"
            RESTORE_SHELL="$2"
            shift
            ;;
        --mark)
            [[ $# -ge 2 ]] || die "--mark requires a value"
            MARK_VALUE="$2"
            MARK_SET=1
            shift
            ;;
        --source)
            [[ $# -ge 2 ]] || die "--source requires a directory path"
            SOURCE_DIR="$2"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "unknown option: $1 (use --help)"
            ;;
    esac
    shift
done

OS_UNAME="$(uname -s 2>/dev/null || echo Unknown)"
IS_ROOT=0
if [[ "$(id -u)" -eq 0 ]]; then
    IS_ROOT=1
fi

if [[ -z "$MODE" ]]; then
    if [[ "$OS_UNAME" == "Darwin" ]]; then
        MODE="user"
    elif [[ "$IS_ROOT" -eq 1 ]]; then
        MODE="system"
    else
        MODE="user"
    fi
fi

if [[ "$OS_UNAME" == "Darwin" && "$MODE" == "system" ]]; then
    die "--system installation is only supported on Linux; use --user on macOS"
fi

if [[ "$PURGE" -eq 1 && "$UNINSTALL" -eq 0 ]]; then
    die "--purge can only be used with --uninstall"
fi

if [[ -n "$RESTORE_SHELL" ]]; then
    if [[ "$UNINSTALL" -eq 0 ]]; then
        die "--restore-shell can only be used with --uninstall"
    fi
    [[ "$RESTORE_SHELL" == /* ]] || die "--restore-shell requires an absolute path (e.g. /bin/bash)"
    if [[ "$DRY_RUN" -eq 0 && ! -x "$RESTORE_SHELL" ]]; then
        die "restore shell is not executable: ${RESTORE_SHELL}"
    fi
fi

if [[ "$MODE" == "system" && "$IS_ROOT" -ne 1 && "$DRY_RUN" -ne 1 ]]; then
    if ! command -v sudo >/dev/null 2>&1; then
        die "--system requires root privileges (run as root or install sudo)"
    fi
fi

run_cmd() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] %s\n' "$*"
        return 0
    fi
    "$@"
}

run_root() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        if [[ "$IS_ROOT" -eq 1 ]]; then
            printf '[dry-run] %s\n' "$*"
        else
            printf '[dry-run] sudo %s\n' "$*"
        fi
        return 0
    fi
    if [[ "$IS_ROOT" -eq 1 ]]; then
        "$@"
    else
        sudo "$@"
    fi
}

read_os_release_field() {
    local key="$1" line="" val=""
    [[ -r /etc/os-release ]] || return 1
    while IFS= read -r line; do
        case "$line" in
            "${key}="*)
                val="${line#"${key}="}"
                val="${val#\"}"
                val="${val%\"}"
                val="${val#\'}"
                val="${val%\'}"
                printf '%s' "$val"
                return 0
                ;;
        esac
    done < /etc/os-release
    return 1
}

resolve_source_dir() {
    if [[ -n "$SOURCE_DIR" ]]; then
        [[ -d "${SOURCE_DIR}/config" ]] || die "config/ directory not found in --source ${SOURCE_DIR}"
        return 0
    fi

    local script_dir=""
    if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
        script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        if [[ -d "${script_dir}/config" ]]; then
            SOURCE_DIR="$script_dir"
            return 0
        fi
    fi

    if [[ "$OFFLINE" -eq 1 ]]; then
        die "--offline requires a local repository checkout (pass --source <dir>)"
    fi

    command -v curl >/dev/null 2>&1 || die "curl is required to download onerose configs"
    command -v tar >/dev/null 2>&1 || die "tar is required to extract onerose configs"

    local url="https://github.com/${ONEROSE_REPO}/archive/${ONEROSE_REF}.tar.gz"
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] download and extract %s\n' "$url"
        SOURCE_DIR="/tmp/onerose-dry-run"
        return 0
    fi

    TMP_DIR="$(mktemp -d)"
    log "Downloading onerose configs from ${ONEROSE_REPO} (${ONEROSE_REF})..."
    curl -fsSL "$url" -o "${TMP_DIR}/onerose.tar.gz"
    tar -xzf "${TMP_DIR}/onerose.tar.gz" -C "$TMP_DIR"
    local extracted=""
    for d in "${TMP_DIR}"/*; do
        if [[ -d "${d}/config" ]]; then
            extracted="$d"
            break
        fi
    done
    [[ -n "$extracted" ]] || die "downloaded archive does not contain config/"
    SOURCE_DIR="$extracted"
}

run_install() {
    if [[ "$MODE" == system ]]; then
        run_root "$@"
    else
        run_cmd "$@"
    fi
}

backup_file() {
    local target="$1"
    [[ -f "$target" ]] || return 0
    local stamp
    stamp="$(date +%Y%m%d-%H%M%S)"
    local bak="${target}.onerose.bak.${stamp}"
    if [[ -e "$bak" ]]; then bak="${bak}.$$"; fi
    log "Backing up ${target} -> ${bak}"
    run_install cp -p "$target" "$bak"
}

file_sha256() {
    local target="$1"
    [[ -f "$target" ]] || return 1
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$target" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$target" | awk '{print $1}'
    else
        return 1
    fi
}

string_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        printf '%s' "$1" | sha256sum | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
    else
        return 1
    fi
}

files_equal() {
    local a="$1" b="$2"
    [[ -f "$a" && -f "$b" ]] || return 1
    if command -v cmp >/dev/null 2>&1; then
        cmp -s "$a" "$b"
        return $?
    fi
    local ha="" hb=""
    ha="$(file_sha256 "$a" || true)"
    hb="$(file_sha256 "$b" || true)"
    [[ -n "$ha" && "$ha" == "$hb" ]]
}

init_state_paths() {
    if [[ "$MODE" == "system" ]]; then
        STATE_DIR="/var/lib/onerose"
    else
        STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/onerose"
    fi
    STATE_FILE="${STATE_DIR}/state"
    BACKUP_DIR="${STATE_DIR}/backups"
}

ensure_state_file() {
    [[ "$DRY_RUN" -eq 0 ]] || return 0
    if [[ -f "$STATE_FILE" ]]; then
        return 0
    fi
    run_install install -d -m 0755 "$STATE_DIR" "$BACKUP_DIR"
    local tmp_state=""
    tmp_state="$(mktemp)"
    printf 'version\t1\nmode\t%s\n' "$MODE" > "$tmp_state"
    run_install install -m 0644 "$tmp_state" "$STATE_FILE"
    rm -f "$tmp_state"
}

state_has_entry() {
    local rec_type="$1" rec_key="$2"
    [[ -r "$STATE_FILE" ]] || return 1
    awk -F '\t' -v t="$rec_type" -v k="$rec_key" '
        $1 == t && $2 == k { found = 1; exit }
        END { exit !found }
    ' "$STATE_FILE"
}

state_get_value() {
    local rec_type="$1" rec_key="$2"
    [[ -r "$STATE_FILE" ]] || return 1
    awk -F '\t' -v t="$rec_type" -v k="$rec_key" '
        $1 == t && $2 == k { print $3; found = 1; exit }
        END { exit !found }
    ' "$STATE_FILE"
}

state_iter_type() {
    local rec_type="$1"
    [[ -r "$STATE_FILE" ]] || return 0
    awk -F '\t' -v t="$rec_type" '
        $1 == t {
            if (NF >= 3) printf "%s\t%s\n", $2, $3
            else         printf "%s\n", $2
        }
    ' "$STATE_FILE"
}

state_record_once() {
    local rec_type="$1" rec_key="$2" rec_val="${3:-}"
    [[ "$DRY_RUN" -eq 0 ]] || return 0
    ensure_state_file
    if state_has_entry "$rec_type" "$rec_key"; then
        return 0
    fi
    if [[ $# -ge 3 ]]; then
        printf '%s\t%s\t%s\n' "$rec_type" "$rec_key" "$rec_val" | run_install tee -a "$STATE_FILE" >/dev/null
    else
        printf '%s\t%s\n' "$rec_type" "$rec_key" | run_install tee -a "$STATE_FILE" >/dev/null
    fi
}

record_file_origin() {
    local target="$1" backup_name="$2"
    [[ "$DRY_RUN" -eq 0 ]] || return 0
    ensure_state_file
    if state_has_entry "file_orig" "$target" || state_has_entry "file_absent" "$target"; then
        return 0
    fi
    if [[ -f "$target" ]]; then
        run_install cp -p "$target" "${BACKUP_DIR}/${backup_name}"
        state_record_once "file_orig" "$target" "$backup_name"
    elif [[ ! -e "$target" && ! -L "$target" ]]; then
        state_record_once "file_absent" "$target"
    fi
}

record_file_presence() {
    local target="$1"
    [[ "$DRY_RUN" -eq 0 ]] || return 0
    ensure_state_file
    if state_has_entry "file_present" "$target" || state_has_entry "file_absent" "$target" || state_has_entry "file_orig" "$target"; then
        return 0
    fi
    if [[ -e "$target" || -L "$target" ]]; then
        state_record_once "file_present" "$target"
    else
        state_record_once "file_absent" "$target"
    fi
}

install_pinned_tarball() {
    local bin_name="$1" version="$2" filename="$3" url="$4" expected_sha="$5" dest_dir="$6" use_root="$7"

    if command -v "$bin_name" >/dev/null 2>&1; then
        log "${bin_name} is already installed ($(command -v "$bin_name"))"
        return 0
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] download %s, verify SHA-256 (%s), install to %s/%s\n' "$url" "$expected_sha" "$dest_dir" "$bin_name"
        return 0
    fi

    command -v curl >/dev/null 2>&1 || die "curl is required to install ${bin_name}"
    command -v tar >/dev/null 2>&1 || die "tar is required to install ${bin_name}"
    command -v sha256sum >/dev/null 2>&1 || die "sha256sum is required to verify ${bin_name} checksum"

    local work_dir
    work_dir="$(mktemp -d)"
    log "Downloading ${bin_name} ${version} (${filename})..."
    curl -fsSL "$url" -o "${work_dir}/${filename}"

    log "Verifying SHA-256 checksum for ${filename}..."
    printf '%s  %s\n' "$expected_sha" "${work_dir}/${filename}" | sha256sum -c - >/dev/null \
        || { rm -rf "$work_dir"; die "SHA-256 verification failed for ${filename}"; }

    tar -xzf "${work_dir}/${filename}" -C "$work_dir"
    local extracted_bin=""
    extracted_bin="$(find "$work_dir" -type f -name "$bin_name" | head -n 1 || true)"
    [[ -n "$extracted_bin" ]] || { rm -rf "$work_dir"; die "binary '${bin_name}' not found inside ${filename}"; }

    if [[ "$use_root" -eq 1 ]]; then
        run_root install -d -m 0755 "$dest_dir"
        run_root install -m 0755 "$extracted_bin" "${dest_dir}/${bin_name}"
    else
        install -d -m 0755 "$dest_dir"
        install -m 0755 "$extracted_bin" "${dest_dir}/${bin_name}"
    fi
    rm -rf "$work_dir"
    state_record_once "installed_bin" "${dest_dir}/${bin_name}"
    log "Installed ${bin_name} ${version} to ${dest_dir}/${bin_name}"
}

install_starship_binary() {
    local dest_dir="$1" use_root="$2" arch filename sha
    arch="$(uname -m)"
    case "$arch" in
        x86_64|amd64)
            filename="starship-x86_64-unknown-linux-musl.tar.gz"
            sha="$STARSHIP_SHA256_X86_64"
            ;;
        aarch64|arm64)
            filename="starship-aarch64-unknown-linux-musl.tar.gz"
            sha="$STARSHIP_SHA256_AARCH64"
            ;;
        *) die "unsupported architecture for starship download: ${arch}" ;;
    esac
    install_pinned_tarball "starship" "$STARSHIP_VERSION" "$filename" \
        "https://github.com/starship/starship/releases/download/${STARSHIP_VERSION}/${filename}" \
        "$sha" "$dest_dir" "$use_root"
}

install_eza_binary() {
    local dest_dir="$1" use_root="$2" arch filename sha
    arch="$(uname -m)"
    case "$arch" in
        x86_64|amd64)
            filename="eza_x86_64-unknown-linux-musl.tar.gz"
            sha="$EZA_SHA256_X86_64"
            ;;
        aarch64|arm64)
            filename="eza_aarch64-unknown-linux-gnu.tar.gz"
            sha="$EZA_SHA256_AARCH64"
            ;;
        *) die "unsupported architecture for eza download: ${arch}" ;;
    esac
    install_pinned_tarball "eza" "$EZA_VERSION" "$filename" \
        "https://github.com/eza-community/eza/releases/download/${EZA_VERSION}/${filename}" \
        "$sha" "$dest_dir" "$use_root"
}

install_delta_binary() {
    local dest_dir="$1" use_root="$2" arch filename sha
    arch="$(uname -m)"
    case "$arch" in
        x86_64|amd64)
            filename="delta-${DELTA_VERSION}-x86_64-unknown-linux-musl.tar.gz"
            sha="$DELTA_SHA256_X86_64"
            ;;
        aarch64|arm64)
            filename="delta-${DELTA_VERSION}-aarch64-unknown-linux-gnu.tar.gz"
            sha="$DELTA_SHA256_AARCH64"
            ;;
        *) die "unsupported architecture for git-delta download: ${arch}" ;;
    esac
    install_pinned_tarball "delta" "$DELTA_VERSION" "$filename" \
        "https://github.com/dandavison/delta/releases/download/${DELTA_VERSION}/${filename}" \
        "$sha" "$dest_dir" "$use_root"
}

install_packages_macos() {
    local brew_bin=""
    if command -v brew >/dev/null 2>&1; then
        brew_bin="$(command -v brew)"
    elif [[ -x /opt/homebrew/bin/brew ]]; then
        brew_bin="/opt/homebrew/bin/brew"
    elif [[ -x /usr/local/bin/brew ]]; then
        brew_bin="/usr/local/bin/brew"
    else
        die "Homebrew is required on macOS (https://brew.sh) or pass --no-packages"
    fi

    local pkgs=(
        starship eza bat fd ripgrep fzf zoxide git-delta duf btop
        zsh-autosuggestions zsh-syntax-highlighting
    )
    log "Installing packages via Homebrew..."
    run_cmd env -u HOMEBREW_ASK NONINTERACTIVE=1 "$brew_bin" install "${pkgs[@]}"
}

install_packages_apt() {
    local wanted=(
        ca-certificates curl zsh zsh-autosuggestions zsh-syntax-highlighting
        starship eza bat fd-find ripgrep fzf zoxide git git-delta duf btop
    )
    local available=()
    local need_starship_bin=0
    local need_eza_bin=0
    local need_delta_bin=0

    log "Updating apt package index..."
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] apt-get update && apt-get install -y --no-install-recommends %s\n' "${wanted[*]}"
        printf '[dry-run] if starship/eza/git-delta are missing from apt, install pinned binaries with SHA-256 check\n'
        return 0
    fi

    if [[ "$IS_ROOT" -ne 1 ]] && ! command -v sudo >/dev/null 2>&1; then
        die "apt package installation requires root or sudo (or pass --no-packages)"
    fi

    run_root env DEBIAN_FRONTEND=noninteractive apt-get update -qq
    local pkg=""
    for pkg in "${wanted[@]}"; do
        if apt-cache show "$pkg" >/dev/null 2>&1; then
            available+=("$pkg")
        elif [[ "$pkg" == "starship" ]]; then
            need_starship_bin=1
        elif [[ "$pkg" == "eza" ]]; then
            need_eza_bin=1
        elif [[ "$pkg" == "git-delta" ]]; then
            need_delta_bin=1
        else
            warn "package '${pkg}' is not available in apt repositories; skipping"
        fi
    done

    if [[ "${#available[@]}" -gt 0 ]]; then
        log "Installing apt packages: ${available[*]}"
        run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${available[@]}"
    fi

    local bin_dest="/usr/local/bin" bin_root=1
    if [[ "$MODE" != "system" ]]; then
        bin_dest="${HOME}/.local/bin"
        bin_root=0
    fi

    if [[ "$need_starship_bin" -eq 1 ]]; then
        install_starship_binary "$bin_dest" "$bin_root"
    fi
    if [[ "$need_eza_bin" -eq 1 ]]; then
        install_eza_binary "$bin_dest" "$bin_root"
    fi
    if [[ "$need_delta_bin" -eq 1 ]]; then
        install_delta_binary "$bin_dest" "$bin_root"
    fi
}

install_packages_pacman() {
    local pkgs=(
        zsh zsh-autosuggestions zsh-syntax-highlighting
        starship eza bat fd ripgrep fzf zoxide git git-delta duf btop
    )
    if [[ "$DRY_RUN" -ne 1 && "$IS_ROOT" -ne 1 ]] && ! command -v sudo >/dev/null 2>&1; then
        die "pacman package installation requires root or sudo (or pass --no-packages)"
    fi
    log "Installing packages via pacman..."
    if [[ -f /.dockerenv || -f /run/.containerenv ]] && pacman --disable-sandbox --version >/dev/null 2>&1; then
        run_root pacman --disable-sandbox -Sy --needed --noconfirm "${pkgs[@]}"
        return 0
    fi
    if ! run_root pacman -Sy --needed --noconfirm "${pkgs[@]}"; then
        if [[ "$DRY_RUN" -eq 0 ]] && pacman --disable-sandbox --version >/dev/null 2>&1; then
            warn "pacman sandbox failed (container/chroot environment); retrying with --disable-sandbox"
            run_root pacman --disable-sandbox -Sy --needed --noconfirm "${pkgs[@]}"
        else
            return 1
        fi
    fi
}

install_packages() {
    if [[ "$NO_PACKAGES" -eq 1 ]]; then
        log "Skipping package installation (--no-packages / --offline)"
        return 0
    fi

    case "$OS_UNAME" in
        Darwin)
            install_packages_macos
            ;;
        Linux)
            if command -v apt-get >/dev/null 2>&1; then
                install_packages_apt
            elif command -v pacman >/dev/null 2>&1; then
                install_packages_pacman
            else
                die "unsupported Linux package manager (supported: apt, pacman); install dependencies manually and re-run with --no-packages"
            fi
            ;;
        *)
            die "unsupported OS for package installation: ${OS_UNAME} (use --no-packages)"
            ;;
    esac
}

# Replace only complete installer-generated blocks, in place relative to user settings.
render_zshrc() {
    local hook='[ -r "${XDG_CONFIG_HOME:-$HOME/.config}/onerose/zshrc" ] && source "${XDG_CONFIG_HOME:-$HOME/.config}/onerose/zshrc"'
    awk -v hook="$hook" '
        function emit() {
            print "# >>> onerose >>>"
            print hook
            print "# <<< onerose <<<"
            found = 1
        }
        /^# >>> (monorose|onerose) >>>$/ {
            name = $3
            expected = hook
            gsub(/onerose/, name, expected)
            if ((getline line) != 1 || line != expected ||
                (getline line) != 1 || line != "# <<< " name " <<<") exit 1
            if (!found) emit()
            next
        }
        /^# <<< (monorose|onerose) <<<$/ { exit 1 }
        { print }
        END { if (!found) { if (NR) print ""; emit() } }
    ' "$1"
}

render_gitconfig() {
    INCLUDE_PATH="$2" awk '
        function expanded(path) {
            if (substr(path, 1, 2) == "~/") return ENVIRON["HOME"] substr(path, 2)
            return path
        }
        function extract_path(line,    p) {
            p = line
            sub(/^[[:space:]]*path[[:space:]]*=[[:space:]]*/, "", p)
            sub(/[[:space:]]*$/, "", p)
            return p
        }
        function is_our_path(p,    ep) {
            ep = expanded(p)
            return (ep == old || ep == current)
        }
        function emit_block() {
            print "# >>> onerose >>>"
            print "[include]"
            print "    path = " dest
            print "# <<< onerose <<<"
            printed_any = 1
            last_blank = 0
            found = 1
        }
        function out_line(s) {
            print s
            printed_any = 1
            last_blank = (s ~ /^[[:space:]]*$/)
        }
        BEGIN {
            dest = ENVIRON["INCLUDE_PATH"]
            current = expanded(dest)
            old = current
            sub(/\/onerose\/gitconfig$/, "/monorose/gitconfig", old)
        }
        { lines[++n] = $0 }
        END {
            i = 1
            while (i <= n) {
                if (lines[i] ~ /^# >>> (monorose|onerose) >>>$/) {
                    name = lines[i]
                    sub(/^# >>> /, "", name)
                    sub(/ >>>$/, "", name)
                    if (i + 3 > n) exit 1
                    if (tolower(lines[i + 1]) !~ /^[[:space:]]*\[include\][[:space:]]*$/) exit 1
                    if (lines[i + 2] !~ /^[[:space:]]*path[[:space:]]*=/) exit 1
                    p = extract_path(lines[i + 2])
                    if (!is_our_path(p) && p !~ /\/(mono|one)rose\/gitconfig$/) exit 1
                    if (lines[i + 3] != "# <<< " name " <<<") exit 1
                    if (!found) emit_block()
                    i += 4
                    continue
                }
                if (lines[i] ~ /^# <<< (monorose|onerose) <<<$/) {
                    exit 1
                }
                if (tolower(lines[i]) ~ /^[[:space:]]*\[include\][[:space:]]*$/) {
                    j = i + 1
                    has_ours = 0
                    has_other = 0
                    while (j <= n && lines[j] !~ /^[[:space:]]*\[/ && lines[j] !~ /^# >>> (monorose|onerose) >>>$/ && lines[j] !~ /^# <<< (monorose|onerose) <<<$/) {
                        if (lines[j] ~ /^[[:space:]]*path[[:space:]]*=/ && is_our_path(extract_path(lines[j]))) {
                            has_ours = 1
                        } else if (lines[j] !~ /^[[:space:]]*$/) {
                            has_other = 1
                        }
                        j++
                    }
                    if (!has_ours) {
                        for (k = i; k < j; k++) out_line(lines[k])
                    } else if (!has_other) {
                        if (!found) emit_block()
                        k = j - 1
                        trailing = 0
                        while (k > i && lines[k] ~ /^[[:space:]]*$/) {
                            trailing++
                            k--
                        }
                        for (k = 0; k < trailing; k++) out_line("")
                    } else {
                        out_line(lines[i])
                        for (k = i + 1; k < j; k++) {
                            if (lines[k] ~ /^[[:space:]]*path[[:space:]]*=/ && is_our_path(extract_path(lines[k]))) {
                                continue
                            }
                            out_line(lines[k])
                        }
                    }
                    i = j
                    continue
                }
                out_line(lines[i])
                i++
            }
            if (!found) {
                if (printed_any && !last_blank) print ""
                emit_block()
            }
        }
    ' "$1"
}

update_config() {
    local target="$1" tmp="$2"
    if files_equal "$target" "$tmp"; then return 0; fi
    if [[ -s "$target" ]]; then backup_file "$target"; fi
    log "Updating ${target}"
    if [[ "$MODE" == system && ! -e "$target" ]]; then
        run_root install -m 0644 "$tmp" "$target"
    else
        run_install cp "$tmp" "$target"
    fi
}

install_gitconfig() {
    local target="$1" include_path="$2" bin_dir="$3" input=/dev/null
    if [[ "$NO_PACKAGES" -eq 0 && "$DRY_RUN" -eq 0 ]] && ! command -v delta >/dev/null 2>&1 && [[ ! -x "${bin_dir}/delta" ]]; then
        warn "delta is not installed; skipping ${target} include so git pager stays functional"
        return 0
    fi
    [[ -f "$target" ]] && input="$target"
    render_gitconfig "$input" "$include_path" > "$TMP_DIR/gitconfig" \
        || die "Check the edited or incomplete theme block in ${target} before upgrading"
    record_file_presence "$target"
    update_config "$target" "$TMP_DIR/gitconfig"
}

install_banner() {
    local bin_dir="$1" old="$1/monorose-banner"
    run_install install -m 0755 "${SOURCE_DIR}/config/bin/onerose-banner" "${bin_dir}/onerose-banner"
    # Keep scripts and already-open shells working, without replacing unrelated commands.
    if [[ -f "$old" && ! -L "$old" ]] && grep -Fq '# monorose-banner · Cross-platform' "$old"; then
        record_file_origin "$old" "legacy-monorose-banner"
        backup_file "$old"
        run_install ln -sf onerose-banner "$old"
        state_record_once "created_symlink" "$old" "onerose-banner"
    fi
}

migrate_mark() {
    if [[ "$MARK_SET" -eq 0 && -f "$1" && ! -e "$2" ]]; then
        log "Copying host mark from $1 to $2"
        run_install cp -p "$1" "$2"
    fi
}

install_configs_user() {
    local config="${XDG_CONFIG_HOME:-$HOME/.config}"
    local conf_dir="${config}/onerose"
    local bin_dir="${HOME}/.local/bin"
    local include_path="${conf_dir}/gitconfig"
    if [[ -z "${XDG_CONFIG_HOME:-}" ]]; then
        # shellcheck disable=SC2088
        include_path="~/.config/onerose/gitconfig"
    fi

    log "Installing user-level configs into ${conf_dir} and ${bin_dir}..."
    ensure_state_file
    run_cmd mkdir -p "$conf_dir" "$bin_dir"
    run_cmd cp "${SOURCE_DIR}/config/zshrc" "${conf_dir}/zshrc"
    run_cmd cp "${SOURCE_DIR}/config/starship.toml" "${conf_dir}/starship.toml"
    run_cmd cp "${SOURCE_DIR}/config/gitconfig" "${conf_dir}/gitconfig"
    install_banner "$bin_dir"
    migrate_mark "$config/monorose/mark" "$conf_dir/mark"
    record_file_presence "$HOME/.zshrc"
    update_config "$HOME/.zshrc" "$TMP_DIR/zshrc"
    install_gitconfig "$HOME/.gitconfig" "$include_path" "$bin_dir"

    if [[ "$MARK_SET" -eq 1 ]]; then
        log "Writing host mark to ${conf_dir}/mark"
        if [[ "$DRY_RUN" -eq 1 ]]; then
            printf '[dry-run] write "%s" to %s/mark\n' "$MARK_VALUE" "$conf_dir"
        else
            printf '%s\n' "$MARK_VALUE" > "${conf_dir}/mark"
        fi
    fi

    if [[ "$KEEP_MOTD" -eq 0 ]]; then
        if [[ ! -e "${HOME}/.hushlogin" && ! -L "${HOME}/.hushlogin" ]]; then
            log "Creating ${HOME}/.hushlogin to silence default system MOTD"
            run_cmd touch "${HOME}/.hushlogin"
            local empty_sha=""
            empty_sha="$(string_sha256 "" || true)"
            state_record_once "created_file" "${HOME}/.hushlogin" "$empty_sha"
        fi
    fi
}

install_configs_system() {
    local etc_zshrc="/etc/zsh/zshrc"
    local etc_starship="/etc/starship.toml"
    local etc_onerose_dir="/etc/onerose"
    local etc_gitconfig="/etc/gitconfig"
    local include_path="${etc_onerose_dir}/gitconfig"

    log "Installing system-wide configs into /etc and /usr/local/bin..."
    ensure_state_file
    run_root install -d -m 0755 /etc/zsh "$etc_onerose_dir" /usr/local/bin /etc/skel
    install_banner /usr/local/bin
    migrate_mark /etc/monorose-mark /etc/onerose-mark

    record_file_origin "$etc_zshrc" "etc-zsh-zshrc"
    if [[ -f "$etc_zshrc" ]] && ! files_equal "${SOURCE_DIR}/config/zshrc" "$etc_zshrc"; then
        backup_file "$etc_zshrc"
    fi
    run_root install -m 0644 "${SOURCE_DIR}/config/zshrc" "$etc_zshrc"

    record_file_origin "$etc_starship" "etc-starship.toml"
    if [[ -f "$etc_starship" ]] && ! files_equal "${SOURCE_DIR}/config/starship.toml" "$etc_starship"; then
        backup_file "$etc_starship"
    fi
    run_root install -m 0644 "${SOURCE_DIR}/config/starship.toml" "$etc_starship"

    run_root install -m 0644 "${SOURCE_DIR}/config/gitconfig" "$include_path"
    install_gitconfig "$etc_gitconfig" "$include_path" /usr/local/bin

    ensure_zsh_home root /etc/skel

    if [[ "$MARK_SET" -eq 1 ]]; then
        log "Writing host mark to /etc/onerose-mark"
        if [[ "$DRY_RUN" -eq 1 ]]; then
            printf '[dry-run] write "%s" to /etc/onerose-mark\n' "$MARK_VALUE"
        else
            local tmp_mark
            tmp_mark="$(mktemp)"
            printf '%s\n' "$MARK_VALUE" > "$tmp_mark"
            run_root install -m 0644 "$tmp_mark" /etc/onerose-mark
            rm -f "$tmp_mark"
        fi
    fi
}

ensure_zsh_home() {
    local user="$1" home="$2"
    if [[ -f "$home/.zshrc" && ( "$KEEP_MOTD" -eq 1 || -f "$home/.hushlogin" ) ]]; then
        return 0
    fi
    if [[ "$DRY_RUN" -eq 1 ]]; then
        if [[ ! -e "$home/.zshrc" && ! -L "$home/.zshrc" ]]; then
            printf '[dry-run] create %s/.zshrc as %s\n' "$home" "$user"
        fi
        if [[ "$KEEP_MOTD" -eq 0 && ! -e "$home/.hushlogin" && ! -L "$home/.hushlogin" ]]; then
            printf '[dry-run] create %s/.hushlogin as %s\n' "$home" "$user"
        fi
        return 0
    fi

    # Never write as root inside a user's home. Preserve personal files and symlinks.
    local as_user=()
    if [[ "$user" != root ]]; then
        as_user=(runuser -u "$user" --)
    fi
    local created_out=""
    created_out="$(run_root "${as_user[@]}" /bin/sh -euC -c '
        umask 022
        cd "$1"
        if [ ! -e .zshrc ] && [ ! -L .zshrc ]; then
            printf "%s\n" "$3" > .zshrc
            printf "zshrc\n"
        fi
        if [ "$2" = 0 ] && [ ! -e .hushlogin ] && [ ! -L .hushlogin ]; then
            : > .hushlogin
            printf "hushlogin\n"
        fi
    ' sh "$home" "$KEEP_MOTD" "$STARTER_ZSHRC_LINE")" || return $?

    local item="" starter_sha="" empty_sha=""
    while IFS= read -r item; do
        case "$item" in
            zshrc)
                starter_sha="$(string_sha256 "${STARTER_ZSHRC_LINE}"$'\n' || true)"
                state_record_once "created_file" "${home}/.zshrc" "$starter_sha"
                ;;
            hushlogin)
                empty_sha="$(string_sha256 "" || true)"
                state_record_once "created_file" "${home}/.hushlogin" "$empty_sha"
                ;;
        esac
    done <<< "$created_out"
}

configure_system_users() {
    local zsh_path="$1" uid_min=1000 uid_max=60000 key value user uid home shell
    if [[ -r /etc/login.defs ]]; then
        while read -r key value _; do
            case "$key" in
                UID_MIN) uid_min="$value" ;;
                UID_MAX) uid_max="$value" ;;
            esac
        done < /etc/login.defs
    fi

    # Local accounts only. Leave service accounts and alternative shells alone.
    while IFS=: read -r user _ uid _ _ home shell; do
        if [[ "$user" != root && ( "$uid" -lt "$uid_min" || "$uid" -gt "$uid_max" ) ]]; then
            continue
        fi
        case "${shell##*/}" in
            bash|sh|dash|zsh) ;;
            *) continue ;;
        esac
        [[ "$home" == /* && "$home" != / && -d "$home" ]] || continue
        if ! ensure_zsh_home "$user" "$home"; then
            warn "could not prepare ${home} for ${user}; leaving login shell unchanged"
            continue
        fi
        if [[ -n "$zsh_path" && "$shell" != */zsh ]]; then
            log "Setting login shell for ${user} to ${zsh_path}"
            if run_root chsh -s "$zsh_path" "$user"; then
                state_record_once "user_shell" "$user" "$shell"
            else
                warn "failed to change shell for ${user}"
            fi
        fi
    done < /etc/passwd
}

read_adduser_dshell() {
    awk '
        /^[[:space:]]*DSHELL[[:space:]]*=/ {
            val = $0
            sub(/^[[:space:]]*DSHELL[[:space:]]*=[[:space:]]*/, "", val)
            sub(/[[:space:]]*$/, "", val)
            print val
            found = 1
            exit
        }
        END { if (!found) print "__ABSENT__" }
    ' "$1"
}

configure_new_users() {
    local zsh_path="$1"
    if command -v useradd >/dev/null 2>&1; then
        local old_useradd_shell=""
        old_useradd_shell="$(useradd -D | sed -n 's/^SHELL=//p' | head -n 1 || true)"
        if [[ "$old_useradd_shell" != "$zsh_path" ]]; then
            backup_file /etc/default/useradd
            log "Setting the useradd default shell to ${zsh_path}"
            run_root useradd -D -s "$zsh_path"
            if [[ -n "$old_useradd_shell" ]]; then
                state_record_once "useradd_shell" "default" "$old_useradd_shell"
            fi
        fi
    fi

    # Debian and Ubuntu adduser supply their own shell, overriding useradd.
    if [[ -f /etc/adduser.conf ]]; then
        local old_dshell=""
        old_dshell="$(read_adduser_dshell /etc/adduser.conf)"
        awk -v shell="$zsh_path" '
            /^[[:space:]]*DSHELL[[:space:]]*=/ {
                if (!found++) print "DSHELL=" shell
                next
            }
            { print }
            END { if (!found) print "DSHELL=" shell }
        ' /etc/adduser.conf > "$TMP_DIR/adduser.conf"
        if ! files_equal /etc/adduser.conf "$TMP_DIR/adduser.conf"; then
            state_record_once "adduser_dshell" "default" "$old_dshell"
            update_config /etc/adduser.conf "$TMP_DIR/adduser.conf"
        fi
    fi
}

configure_shells() {
    local zsh_path=""
    if [[ "$MODE" == system ]]; then
        # A regular user's PATH can omit useradd or point to a private Zsh.
        local PATH=/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/usr/local/sbin
    fi
    if [[ "$NO_CHSH" -eq 0 && "$OS_UNAME" == Linux ]]; then
        zsh_path="$(command -v zsh 2>/dev/null || true)"
        if [[ -z "$zsh_path" && "$MODE" == system && "$DRY_RUN" -eq 1 && "$NO_PACKAGES" -eq 0 ]]; then
            zsh_path=/usr/bin/zsh
        fi
    fi

    if [[ -n "$zsh_path" && -r /etc/shells ]] && ! grep -Fxq "$zsh_path" /etc/shells; then
        if [[ "$MODE" == "system" ]]; then
            log "Registering ${zsh_path} in /etc/shells"
            if [[ "$DRY_RUN" -eq 1 ]]; then
                printf '[dry-run] append %s to /etc/shells\n' "$zsh_path"
            else
                printf '%s\n' "$zsh_path" | run_root tee -a /etc/shells >/dev/null
                state_record_once "etc_shells_added" "$zsh_path"
            fi
        else
            warn "${zsh_path} is not listed in /etc/shells; skipping chsh"
            return 0
        fi
    fi

    if [[ "$MODE" == "system" ]]; then
        configure_system_users "$zsh_path"
        if [[ -n "$zsh_path" ]]; then
            configure_new_users "$zsh_path"
        fi
    elif [[ -n "$zsh_path" ]]; then
        local cur_sh=""
        cur_sh="$(getent passwd "$(id -un)" 2>/dev/null | cut -d: -f7 || echo "${SHELL:-}")"
        if [[ "$cur_sh" != "$zsh_path" ]]; then
            if [[ -t 0 ]]; then
                log "Changing login shell to ${zsh_path}"
                if run_cmd chsh -s "$zsh_path"; then
                    if [[ -n "$cur_sh" ]]; then
                        state_record_once "user_shell" "$(id -un)" "$cur_sh"
                    fi
                else
                    warn "run 'chsh -s ${zsh_path}' manually to set zsh as your login shell"
                fi
            else
                log "To make zsh your default shell, run: chsh -s ${zsh_path}"
            fi
        fi
    fi
}

strip_zshrc() {
    local hook='[ -r "${XDG_CONFIG_HOME:-$HOME/.config}/onerose/zshrc" ] && source "${XDG_CONFIG_HOME:-$HOME/.config}/onerose/zshrc"'
    awk -v hook="$hook" '
        { lines[++n] = $0 }
        END {
            i = 1
            m = 0
            while (i <= n) {
                if (lines[i] ~ /^# >>> (monorose|onerose) >>>$/) {
                    name = lines[i]
                    sub(/^# >>> /, "", name)
                    sub(/ >>>$/, "", name)
                    expected = hook
                    gsub(/onerose/, name, expected)
                    if (i + 2 > n || lines[i + 1] != expected || lines[i + 2] != "# <<< " name " <<<") {
                        exit 1
                    }
                    next_i = i + 3
                    if (m > 0 && out[m] ~ /^[[:space:]]*$/ && (next_i > n || lines[next_i] ~ /^[[:space:]]*$/)) {
                        m--
                    }
                    i = next_i
                    continue
                }
                if (lines[i] ~ /^# <<< (monorose|onerose) <<<$/) {
                    exit 1
                }
                out[++m] = lines[i]
                i++
            }
            for (k = 1; k <= m; k++) print out[k]
        }
    ' "$1"
}

strip_gitconfig() {
    INCLUDE_PATH="$2" awk '
        function expanded(path) {
            if (substr(path, 1, 2) == "~/") return ENVIRON["HOME"] substr(path, 2)
            return path
        }
        function extract_path(line,    p) {
            p = line
            sub(/^[[:space:]]*path[[:space:]]*=[[:space:]]*/, "", p)
            sub(/[[:space:]]*$/, "", p)
            return p
        }
        function is_our_path(p,    ep) {
            ep = expanded(p)
            return (ep == old || ep == current || p ~ /\/(mono|one)rose\/gitconfig$/)
        }
        BEGIN {
            dest = ENVIRON["INCLUDE_PATH"]
            current = expanded(dest)
            old = current
            sub(/\/onerose\/gitconfig$/, "/monorose/gitconfig", old)
        }
        { lines[++n] = $0 }
        END {
            i = 1
            m = 0
            while (i <= n) {
                if (lines[i] ~ /^# >>> (monorose|onerose) >>>$/) {
                    name = lines[i]
                    sub(/^# >>> /, "", name)
                    sub(/ >>>$/, "", name)
                    if (i + 3 > n) exit 1
                    if (tolower(lines[i + 1]) !~ /^[[:space:]]*\[include\][[:space:]]*$/) exit 1
                    if (lines[i + 2] !~ /^[[:space:]]*path[[:space:]]*=/) exit 1
                    if (!is_our_path(extract_path(lines[i + 2]))) exit 1
                    if (lines[i + 3] != "# <<< " name " <<<") exit 1
                    next_i = i + 4
                    if (m > 0 && out[m] ~ /^[[:space:]]*$/ && (next_i > n || lines[next_i] ~ /^[[:space:]]*$/)) {
                        m--
                    }
                    i = next_i
                    continue
                }
                if (lines[i] ~ /^# <<< (monorose|onerose) <<<$/) {
                    exit 1
                }
                if (tolower(lines[i]) ~ /^[[:space:]]*\[include\][[:space:]]*$/) {
                    j = i + 1
                    has_ours = 0
                    has_other = 0
                    while (j <= n && lines[j] !~ /^[[:space:]]*\[/ && lines[j] !~ /^# >>> (monorose|onerose) >>>$/ && lines[j] !~ /^# <<< (monorose|onerose) <<<$/) {
                        if (lines[j] ~ /^[[:space:]]*path[[:space:]]*=/ && is_our_path(extract_path(lines[j]))) {
                            has_ours = 1
                        } else if (lines[j] !~ /^[[:space:]]*$/) {
                            has_other = 1
                        }
                        j++
                    }
                    if (!has_ours) {
                        for (k = i; k < j; k++) out[++m] = lines[k]
                    } else if (!has_other) {
                        if (m > 0 && out[m] ~ /^[[:space:]]*$/ && (j > n || lines[j] ~ /^[[:space:]]*$/)) {
                            m--
                        }
                    } else {
                        out[++m] = lines[i]
                        for (k = i + 1; k < j; k++) {
                            if (lines[k] ~ /^[[:space:]]*path[[:space:]]*=/ && is_our_path(extract_path(lines[k]))) {
                                continue
                            }
                            out[++m] = lines[k]
                        }
                    }
                    i = j
                    continue
                }
                out[++m] = lines[i]
                i++
            }
            for (k = 1; k <= m; k++) print out[k]
        }
    ' "$1"
}

apply_stripped_config() {
    local target="$1" stripped_tmp="$2" remove_if_empty="$3"
    [[ -f "$target" ]] || return 0
    if files_equal "$target" "$stripped_tmp"; then
        return 0
    fi
    if ! grep -q '[^[:space:]]' "$stripped_tmp" && [[ "$remove_if_empty" -eq 1 ]]; then
        log "Removing empty ${target} (created by onerose)"
        run_install rm -f "$target"
    else
        log "Removing onerose block from ${target}"
        if [[ "$DRY_RUN" -eq 1 ]]; then
            printf '[dry-run] update %s\n' "$target"
        else
            run_install cp "$stripped_tmp" "$target"
        fi
    fi
}

has_legacy_backup() {
    local target="$1" f=""
    for f in "${target}".onerose.bak.*; do
        if [[ -f "$f" ]]; then
            return 0
        fi
    done
    return 1
}

earliest_legacy_backup() {
    local target="$1" f=""
    for f in "${target}".onerose.bak.*; do
        if [[ -f "$f" ]]; then
            printf '%s' "$f"
            return 0
        fi
    done
    return 1
}

remove_dir_if_empty() {
    local dir="$1"
    [[ -d "$dir" ]] || return 0
    if [[ "$DRY_RUN" -eq 1 ]]; then
        printf '[dry-run] rmdir %s (if empty)\n' "$dir"
        return 0
    fi
    run_install rmdir "$dir" 2>/dev/null || true
}

remove_created_file_if_unchanged() {
    local target="$1" recorded_sha="$2" quiet_if_modified="${3:-0}" cur_sha=""
    if [[ "$MODE" == "system" && "$IS_ROOT" -ne 1 && "$DRY_RUN" -eq 0 ]]; then
        if ! run_root test -e "$target" && ! run_root test -L "$target"; then
            return 0
        fi
        if run_root test -L "$target" || ! run_root test -f "$target"; then
            if [[ "$quiet_if_modified" -eq 0 ]]; then
                warn "Preserving non-regular path: ${target}"
            fi
            return 0
        fi
        cur_sha="$(run_root sha256sum "$target" 2>/dev/null | awk '{print $1}' || true)"
    else
        if [[ ! -e "$target" && ! -L "$target" ]]; then
            return 0
        fi
        if [[ -L "$target" || ! -f "$target" ]]; then
            if [[ "$quiet_if_modified" -eq 0 ]]; then
                warn "Preserving non-regular path: ${target}"
            fi
            return 0
        fi
        if [[ ! -r "$target" && "$DRY_RUN" -eq 1 ]]; then
            printf '[dry-run] remove %s if unchanged\n' "$target"
            return 0
        fi
        cur_sha="$(file_sha256 "$target" || true)"
    fi
    if [[ -n "$recorded_sha" && "$cur_sha" == "$recorded_sha" ]]; then
        log "Removing unchanged file ${target}"
        run_install rm -f "$target"
    elif [[ "$quiet_if_modified" -eq 0 ]]; then
        warn "Preserving modified file (changed since install): ${target}"
    fi
}

restore_tracked_file() {
    local target="$1" backup_name=""
    if backup_name="$(state_get_value "file_orig" "$target" 2>/dev/null)"; then
        if [[ -f "${BACKUP_DIR}/${backup_name}" ]]; then
            log "Restoring original ${target}"
            run_install cp -p "${BACKUP_DIR}/${backup_name}" "$target"
        else
            warn "Original backup missing for ${target} (${BACKUP_DIR}/${backup_name}); leaving file unchanged"
        fi
    elif state_has_entry "file_absent" "$target"; then
        if [[ -f "$target" || -L "$target" ]]; then
            log "Removing ${target} (absent before onerose install)"
            run_install rm -f "$target"
        fi
    fi
}

restore_adduser_dshell() {
    local old_dshell="$1"
    [[ -f /etc/adduser.conf ]] || return 0
    local cur_dshell=""
    cur_dshell="$(read_adduser_dshell /etc/adduser.conf)"
    case "$cur_dshell" in
        */zsh) ;;
        *) return 0 ;;
    esac
    if [[ "$old_dshell" == "__ABSENT__" ]]; then
        awk '!/^[[:space:]]*DSHELL[[:space:]]*=/' /etc/adduser.conf > "$TMP_DIR/adduser.conf"
    else
        awk -v shell="$old_dshell" '
            /^[[:space:]]*DSHELL[[:space:]]*=/ {
                if (!found++) print "DSHELL=" shell
                next
            }
            { print }
        ' /etc/adduser.conf > "$TMP_DIR/adduser.conf"
    fi
    if ! files_equal /etc/adduser.conf "$TMP_DIR/adduser.conf"; then
        log "Restoring DSHELL in /etc/adduser.conf (${old_dshell})"
        if [[ "$DRY_RUN" -eq 1 ]]; then
            printf '[dry-run] update /etc/adduser.conf\n'
        else
            run_root cp "$TMP_DIR/adduser.conf" /etc/adduser.conf
        fi
    fi
}

remove_etc_shells_entry() {
    local zsh_path="$1"
    [[ -f /etc/shells ]] || return 0
    grep -Fxq "$zsh_path" /etc/shells || return 0
    if awk -F: -v sh="$zsh_path" '$7 == sh { found = 1; exit } END { exit !found }' /etc/passwd 2>/dev/null; then
        warn "Keeping ${zsh_path} in /etc/shells because at least one account still uses it"
        return 0
    fi
    awk -v sh="$zsh_path" '$0 != sh' /etc/shells > "$TMP_DIR/etc-shells"
    if ! files_equal /etc/shells "$TMP_DIR/etc-shells"; then
        log "Removing ${zsh_path} from /etc/shells"
        if [[ "$DRY_RUN" -eq 1 ]]; then
            printf '[dry-run] update /etc/shells\n'
        else
            run_root cp "$TMP_DIR/etc-shells" /etc/shells
        fi
    fi
}

restore_system_shells_from_state() {
    if [[ "$NO_CHSH" -eq 1 ]]; then
        log "Skipping shell restoration (--no-chsh)"
        return 0
    fi
    local PATH=/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/usr/local/sbin
    local user="" old_shell="" cur_shell=""

    while IFS=$'\t' read -r user old_shell; do
        [[ -n "$user" && -n "$old_shell" ]] || continue
        cur_shell="$(awk -F: -v u="$user" '$1 == u { print $7; exit }' /etc/passwd 2>/dev/null || true)"
        [[ -n "$cur_shell" ]] || continue
        if [[ "$cur_shell" != */zsh ]]; then
            log "Leaving login shell for ${user} unchanged (${cur_shell})"
            continue
        fi
        if [[ ! -x "$old_shell" ]]; then
            warn "Previous shell ${old_shell} for ${user} is not executable; leaving ${cur_shell}"
            continue
        fi
        log "Restoring login shell for ${user} to ${old_shell}"
        run_root chsh -s "$old_shell" "$user" || warn "failed to restore shell for ${user}"
    done < <(state_iter_type "user_shell")

    local old_useradd="" cur_useradd=""
    if old_useradd="$(state_get_value "useradd_shell" "default" 2>/dev/null)" && command -v useradd >/dev/null 2>&1; then
        cur_useradd="$(useradd -D | sed -n 's/^SHELL=//p' | head -n 1 || true)"
        if [[ "$cur_useradd" == */zsh ]]; then
            if [[ -x "$old_useradd" ]]; then
                log "Restoring useradd default shell to ${old_useradd}"
                run_root useradd -D -s "$old_useradd"
            else
                warn "Previous useradd shell ${old_useradd} is not executable; leaving ${cur_useradd}"
            fi
        fi
    fi

    local old_dshell=""
    if old_dshell="$(state_get_value "adduser_dshell" "default" 2>/dev/null)"; then
        restore_adduser_dshell "$old_dshell"
    fi

    local added_shell=""
    while IFS=$'\t' read -r added_shell _; do
        [[ -n "$added_shell" ]] || continue
        remove_etc_shells_entry "$added_shell"
    done < <(state_iter_type "etc_shells_added")
}

restore_system_shells_fallback() {
    local target_shell="$1"
    if [[ "$NO_CHSH" -eq 1 ]]; then
        log "Skipping shell restoration (--no-chsh)"
        return 0
    fi
    local PATH=/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/usr/local/sbin
    local uid_min=1000 uid_max=60000 key="" value="" user="" uid="" home="" shell=""
    if [[ -r /etc/login.defs ]]; then
        while read -r key value _; do
            case "$key" in
                UID_MIN) uid_min="$value" ;;
                UID_MAX) uid_max="$value" ;;
            esac
        done < /etc/login.defs
    fi

    while IFS=: read -r user _ uid _ _ home shell; do
        if [[ "$user" != root && ( "$uid" -lt "$uid_min" || "$uid" -gt "$uid_max" ) ]]; then
            continue
        fi
        if [[ "$shell" == */zsh ]]; then
            log "Restoring login shell for ${user} to ${target_shell}"
            run_root chsh -s "$target_shell" "$user" || warn "failed to restore shell for ${user}"
        fi
    done < /etc/passwd

    if command -v useradd >/dev/null 2>&1; then
        local cur_useradd=""
        cur_useradd="$(useradd -D | sed -n 's/^SHELL=//p' | head -n 1 || true)"
        if [[ "$cur_useradd" == */zsh ]]; then
            log "Restoring useradd default shell to ${target_shell}"
            run_root useradd -D -s "$target_shell"
        fi
    fi

    restore_adduser_dshell "$target_shell"
}

cleanup_fallback_starter_zshrcs() {
    local starter_sha=""
    starter_sha="$(string_sha256 "${STARTER_ZSHRC_LINE}"$'\n' || true)"
    [[ -n "$starter_sha" ]] || return 0

    if [[ -f /etc/skel/.zshrc ]]; then
        remove_created_file_if_unchanged /etc/skel/.zshrc "$starter_sha" 1
    fi

    local uid_min=1000 uid_max=60000 key="" value="" user="" uid="" home=""
    if [[ -r /etc/login.defs ]]; then
        while read -r key value _; do
            case "$key" in
                UID_MIN) uid_min="$value" ;;
                UID_MAX) uid_max="$value" ;;
            esac
        done < /etc/login.defs
    fi

    while IFS=: read -r user _ uid _ _ home _; do
        if [[ "$user" != root && ( "$uid" -lt "$uid_min" || "$uid" -gt "$uid_max" ) ]]; then
            continue
        fi
        [[ "$home" == /* && "$home" != / && -d "$home" ]] || continue
        remove_created_file_if_unchanged "${home}/.zshrc" "$starter_sha" 1
    done < /etc/passwd
}

purge_installed_bins_from_state() {
    local bin_path=""
    while IFS=$'\t' read -r bin_path _; do
        [[ -n "$bin_path" ]] || continue
        if [[ -f "$bin_path" || -L "$bin_path" ]]; then
            log "Removing downloaded binary ${bin_path} (--purge)"
            run_install rm -f "$bin_path"
        fi
    done < <(state_iter_type "installed_bin")
}

uninstall_user() {
    local config="${XDG_CONFIG_HOME:-$HOME/.config}"
    local conf_dir="${config}/onerose"
    local bin_dir="${HOME}/.local/bin"
    local include_path="${conf_dir}/gitconfig"
    if [[ -z "${XDG_CONFIG_HOME:-}" ]]; then
        # shellcheck disable=SC2088
        include_path="~/.config/onerose/gitconfig"
    fi
    local has_state=0
    [[ -r "$STATE_FILE" ]] && has_state=1

    if [[ "$has_state" -eq 1 ]]; then
        log "Uninstalling user-level onerose using state manifest ${STATE_FILE}..."
    else
        log "No state manifest found at ${STATE_FILE}; running fallback user uninstall..."
    fi

    if [[ -f "$HOME/.zshrc" ]]; then
        if strip_zshrc "$HOME/.zshrc" > "$TMP_DIR/zshrc.stripped"; then
            local rm_zshrc=0
            if [[ "$has_state" -eq 1 ]]; then
                state_has_entry "file_absent" "$HOME/.zshrc" && rm_zshrc=1
            elif ! has_legacy_backup "$HOME/.zshrc"; then
                rm_zshrc=1
            fi
            apply_stripped_config "$HOME/.zshrc" "$TMP_DIR/zshrc.stripped" "$rm_zshrc"
        else
            warn "Edited or incomplete theme block in ${HOME}/.zshrc; leaving it unchanged"
        fi
    fi

    if [[ -f "$HOME/.gitconfig" ]]; then
        if strip_gitconfig "$HOME/.gitconfig" "$include_path" > "$TMP_DIR/gitconfig.stripped"; then
            local rm_gitconfig=0
            if [[ "$has_state" -eq 1 ]]; then
                state_has_entry "file_absent" "$HOME/.gitconfig" && rm_gitconfig=1
            elif ! has_legacy_backup "$HOME/.gitconfig"; then
                rm_gitconfig=1
            fi
            apply_stripped_config "$HOME/.gitconfig" "$TMP_DIR/gitconfig.stripped" "$rm_gitconfig"
        else
            warn "Edited or incomplete theme block in ${HOME}/.gitconfig; leaving it unchanged"
        fi
    fi

    if [[ "$has_state" -eq 1 ]]; then
        local created_path="" created_sha=""
        while IFS=$'\t' read -r created_path created_sha; do
            [[ -n "$created_path" ]] || continue
            remove_created_file_if_unchanged "$created_path" "$created_sha"
        done < <(state_iter_type "created_file")

        local sym_path="" sym_target=""
        while IFS=$'\t' read -r sym_path sym_target; do
            [[ -n "$sym_path" ]] || continue
            if [[ -L "$sym_path" && "$(readlink "$sym_path" 2>/dev/null || true)" == "$sym_target" ]]; then
                log "Removing compatibility symlink ${sym_path}"
                run_cmd rm -f "$sym_path"
                restore_tracked_file "$sym_path"
            fi
        done < <(state_iter_type "created_symlink")
    else
        local old_banner="${bin_dir}/monorose-banner"
        if [[ -L "$old_banner" && "$(readlink "$old_banner" 2>/dev/null || true)" == "onerose-banner" ]]; then
            log "Removing compatibility symlink ${old_banner}"
            run_cmd rm -f "$old_banner"
            local bak=""
            if bak="$(earliest_legacy_backup "$old_banner")"; then
                log "Restoring ${old_banner} from ${bak}"
                run_cmd cp -p "$bak" "$old_banner"
            fi
        fi
        if [[ -f "${HOME}/.hushlogin" ]]; then
            log "Leaving ${HOME}/.hushlogin untouched (no state manifest to confirm ownership)"
        fi
    fi

    if [[ -f "${bin_dir}/onerose-banner" || -L "${bin_dir}/onerose-banner" ]]; then
        log "Removing ${bin_dir}/onerose-banner"
        run_cmd rm -f "${bin_dir}/onerose-banner"
    fi

    local cfg_file=""
    for cfg_file in zshrc starship.toml gitconfig; do
        if [[ -f "${conf_dir}/${cfg_file}" ]]; then
            log "Removing ${conf_dir}/${cfg_file}"
            run_cmd rm -f "${conf_dir}/${cfg_file}"
        fi
    done

    if [[ "$PURGE" -eq 1 ]]; then
        if [[ -f "${conf_dir}/mark" ]]; then
            log "Removing ${conf_dir}/mark (--purge)"
            run_cmd rm -f "${conf_dir}/mark"
        fi
        if [[ "$has_state" -eq 1 ]]; then
            purge_installed_bins_from_state
        fi
    elif [[ -f "${conf_dir}/mark" ]]; then
        log "Preserving ${conf_dir}/mark (pass --purge to remove it)"
    fi
    remove_dir_if_empty "$conf_dir"

    if [[ "$NO_CHSH" -eq 0 && "$OS_UNAME" == "Linux" ]]; then
        local me="" cur_sh="" target_sh=""
        me="$(id -un)"
        cur_sh="$(getent passwd "$me" 2>/dev/null | cut -d: -f7 || echo "${SHELL:-}")"
        if [[ "$has_state" -eq 1 ]]; then
            if [[ -n "$RESTORE_SHELL" ]]; then
                log "Using recorded shell from ${STATE_FILE} (ignoring --restore-shell)"
            fi
            target_sh="$(state_get_value "user_shell" "$me" 2>/dev/null || true)"
        elif [[ -n "$RESTORE_SHELL" ]]; then
            target_sh="$RESTORE_SHELL"
        elif [[ "$cur_sh" == */zsh ]]; then
            log "No state manifest found; login shell left as ${cur_sh}. Pass --restore-shell /bin/bash to switch it back."
        fi
        if [[ -n "$target_sh" && "$cur_sh" == */zsh && "$cur_sh" != "$target_sh" ]]; then
            if [[ ! -x "$target_sh" && "$DRY_RUN" -eq 0 ]]; then
                warn "Target shell ${target_sh} is not executable; leaving ${cur_sh}"
            elif [[ -t 0 ]]; then
                log "Restoring login shell to ${target_sh}"
                run_cmd chsh -s "$target_sh" || warn "run 'chsh -s ${target_sh}' manually to restore your login shell"
            else
                log "To restore your login shell, run: chsh -s ${target_sh}"
            fi
        fi
    fi

    if [[ "$has_state" -eq 1 ]]; then
        log "Removing state directory ${STATE_DIR}"
        run_cmd rm -rf "$STATE_DIR"
    fi
}

uninstall_system() {
    local etc_zshrc="/etc/zsh/zshrc"
    local etc_starship="/etc/starship.toml"
    local etc_onerose_dir="/etc/onerose"
    local etc_gitconfig="/etc/gitconfig"
    local include_path="${etc_onerose_dir}/gitconfig"
    local has_state=0
    [[ -r "$STATE_FILE" ]] && has_state=1

    if [[ "$has_state" -eq 1 ]]; then
        log "Uninstalling system-wide onerose using state manifest ${STATE_FILE}..."
    else
        log "No state manifest found at ${STATE_FILE}; running fallback system uninstall..."
    fi

    if [[ "$has_state" -eq 1 ]]; then
        restore_tracked_file "$etc_zshrc"
        restore_tracked_file "$etc_starship"
    else
        local bak=""
        if [[ -f "$etc_zshrc" ]] && grep -Fq '# Cross-platform Zsh configuration for ' "$etc_zshrc"; then
            if bak="$(earliest_legacy_backup "$etc_zshrc")"; then
                log "Restoring ${etc_zshrc} from ${bak}"
                run_root cp -p "$bak" "$etc_zshrc"
            else
                warn "No backup found for ${etc_zshrc}; removing onerose config"
                run_root rm -f "$etc_zshrc"
            fi
        fi

        if [[ -f "$etc_starship" ]] && grep -Fq 'Warm monochrome + pastel rose' "$etc_starship"; then
            if bak="$(earliest_legacy_backup "$etc_starship")"; then
                log "Restoring ${etc_starship} from ${bak}"
                run_root cp -p "$bak" "$etc_starship"
            else
                log "Removing ${etc_starship}"
                run_root rm -f "$etc_starship"
            fi
        fi
    fi

    if [[ -f "$etc_gitconfig" ]]; then
        if strip_gitconfig "$etc_gitconfig" "$include_path" > "$TMP_DIR/gitconfig.stripped"; then
            local rm_etc_git=0
            if [[ "$has_state" -eq 1 ]]; then
                state_has_entry "file_absent" "$etc_gitconfig" && rm_etc_git=1
            elif ! has_legacy_backup "$etc_gitconfig"; then
                rm_etc_git=1
            fi
            apply_stripped_config "$etc_gitconfig" "$TMP_DIR/gitconfig.stripped" "$rm_etc_git"
        else
            warn "Edited or incomplete theme block in ${etc_gitconfig}; leaving it unchanged"
        fi
    fi

    if [[ -f "${etc_onerose_dir}/gitconfig" ]]; then
        log "Removing ${etc_onerose_dir}/gitconfig"
        run_root rm -f "${etc_onerose_dir}/gitconfig"
    fi
    remove_dir_if_empty "$etc_onerose_dir"

    if [[ -f /usr/local/bin/onerose-banner || -L /usr/local/bin/onerose-banner ]]; then
        log "Removing /usr/local/bin/onerose-banner"
        run_root rm -f /usr/local/bin/onerose-banner
    fi

    if [[ "$has_state" -eq 1 ]]; then
        local sym_path="" sym_target=""
        while IFS=$'\t' read -r sym_path sym_target; do
            [[ -n "$sym_path" ]] || continue
            if [[ -L "$sym_path" && "$(readlink "$sym_path" 2>/dev/null || true)" == "$sym_target" ]]; then
                log "Removing compatibility symlink ${sym_path}"
                run_root rm -f "$sym_path"
                restore_tracked_file "$sym_path"
            fi
        done < <(state_iter_type "created_symlink")

        local created_path="" created_sha=""
        while IFS=$'\t' read -r created_path created_sha; do
            [[ -n "$created_path" ]] || continue
            remove_created_file_if_unchanged "$created_path" "$created_sha"
        done < <(state_iter_type "created_file")

        if [[ -n "$RESTORE_SHELL" ]]; then
            log "Using recorded shells from ${STATE_FILE} (ignoring --restore-shell)"
        fi
        restore_system_shells_from_state
    else
        local old_banner="/usr/local/bin/monorose-banner"
        if [[ -L "$old_banner" && "$(readlink "$old_banner" 2>/dev/null || true)" == "onerose-banner" ]]; then
            log "Removing compatibility symlink ${old_banner}"
            run_root rm -f "$old_banner"
            local bbak=""
            if bbak="$(earliest_legacy_backup "$old_banner")"; then
                log "Restoring ${old_banner} from ${bbak}"
                run_root cp -p "$bbak" "$old_banner"
            fi
        fi

        cleanup_fallback_starter_zshrcs
        log "Leaving .hushlogin files untouched (no state manifest to confirm ownership)"

        if [[ -n "$RESTORE_SHELL" ]]; then
            restore_system_shells_fallback "$RESTORE_SHELL"
        else
            log "No state manifest found; login shells were left unchanged. Pass --restore-shell /bin/bash to switch Zsh accounts and defaults back."
        fi
    fi

    if [[ "$PURGE" -eq 1 ]]; then
        if [[ -f /etc/onerose-mark ]]; then
            log "Removing /etc/onerose-mark (--purge)"
            run_root rm -f /etc/onerose-mark
        fi
        if [[ "$has_state" -eq 1 ]]; then
            purge_installed_bins_from_state
        else
            log "No state manifest found; skipping downloaded binary removal in /usr/local/bin"
        fi
    elif [[ -f /etc/onerose-mark ]]; then
        log "Preserving /etc/onerose-mark (pass --purge to remove it)"
    fi

    if [[ "$has_state" -eq 1 ]]; then
        log "Removing state directory ${STATE_DIR}"
        run_root rm -rf "$STATE_DIR"
    fi
}

main() {
    log "Detected OS: ${OS_UNAME}, install mode: ${MODE}"
    init_state_paths
    if [[ "$UNINSTALL" -eq 1 ]]; then
        [[ -n "$TMP_DIR" ]] || TMP_DIR="$(mktemp -d)"
        if [[ "$MODE" == "system" ]]; then
            uninstall_system
        else
            uninstall_user
        fi
        log "Uninstall complete. Start a new login session to apply shell changes."
        return 0
    fi
    resolve_source_dir
    if [[ "$DRY_RUN" -eq 0 && ! -f "$SOURCE_DIR/config/bin/onerose-banner" ]]; then
        die "Expected onerose sources; check --source or ONEROSE_REF"
    fi
    [[ -n "$TMP_DIR" ]] || TMP_DIR="$(mktemp -d)"
    if [[ "$MODE" == user ]]; then
        local input=/dev/null
        [[ -f "$HOME/.zshrc" ]] && input="$HOME/.zshrc"
        render_zshrc "$input" > "$TMP_DIR/zshrc" || die "Check the edited or incomplete theme block in $HOME/.zshrc before upgrading"
        if [[ -f "$HOME/.gitconfig" ]]; then
            local check_include="${XDG_CONFIG_HOME:-$HOME/.config}/onerose/gitconfig"
            if [[ -z "${XDG_CONFIG_HOME:-}" ]]; then
                # shellcheck disable=SC2088
                check_include="~/.config/onerose/gitconfig"
            fi
            render_gitconfig "$HOME/.gitconfig" "$check_include" > /dev/null \
                || die "Check the edited or incomplete theme block in $HOME/.gitconfig before upgrading"
        fi
    elif [[ -f /etc/gitconfig ]]; then
        render_gitconfig /etc/gitconfig "/etc/onerose/gitconfig" > /dev/null \
            || die "Check the edited or incomplete theme block in /etc/gitconfig before upgrading"
    fi
    install_packages
    if [[ "$MODE" == "system" ]]; then
        install_configs_system
    else
        install_configs_user
    fi
    configure_shells
    log "Done. Start a new zsh session (or run 'exec zsh') to activate onerose."
}

main

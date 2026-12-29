#!/usr/bin/env bash
set -euo pipefail

# Automated test suite for onerose install.sh:
# - Local macOS / host isolated HOME tests (--user, --offline, --dry-run, --keep-motd, idempotency)
# - Docker matrix across Debian 12-13, Ubuntu 22.04-26.04, and Arch Linux

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS_COUNT=0

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '[PASS] %s\n' "$*"
}

fail() {
    printf '[FAIL] %s\n' "$*" >&2
    exit 1
}

assert_eq() {
    local actual="$1" expected="$2" msg="$3"
    if [[ "$actual" != "$expected" ]]; then
        fail "${msg}: expected '${expected}', got '${actual}'"
    fi
}

test_user_upgrade() {
    local home="$1" config="$1/custom config" bin="$1/.local/bin"
    local install=(env HOME="$home" XDG_CONFIG_HOME="$config" bash "$REPO_ROOT/install.sh" --user --offline)
    mkdir -p "$config/monorose" "$bin"
    printf 'server\n' > "$config/monorose/mark"
    printf '# monorose-banner · Cross-platform (macOS & Linux) compact status banner\n' > "$bin/monorose-banner"
    cat > "$home/.zshrc" <<'EOF'
export EXISTING_VAR=1
# >>> monorose >>>
[ -r "${XDG_CONFIG_HOME:-$HOME/.config}/monorose/zshrc" ] && source "${XDG_CONFIG_HOME:-$HOME/.config}/monorose/zshrc"
# <<< monorose <<<
export AFTER_HOOK=1
EOF
    printf '[include]\n    path = %s/monorose/gitconfig\n[user]\n    name = Test User\n' "$config" > "$home/.gitconfig"
    cp "$home/.zshrc" "$home/original-zshrc"
    cp "$home/.gitconfig" "$home/original-gitconfig"
    "${install[@]}" --dry-run >/dev/null
    git diff --no-index --quiet "$home/original-zshrc" "$home/.zshrc"
    git diff --no-index --quiet "$home/original-gitconfig" "$home/.gitconfig"
    [[ ! -e "$config/onerose" && ! -L "$bin/monorose-banner" ]] || fail "dry-run changed old install"

    "${install[@]}" >/dev/null
    "${install[@]}" >/dev/null
    git diff --no-index --quiet "$home/original-zshrc" "$home"/.zshrc.onerose.bak.*
    git diff --no-index --quiet "$home/original-gitconfig" "$home"/.gitconfig.onerose.bak.*
    assert_eq "$(grep -Fc 'source ' "$home/.zshrc")" 1 "single source after upgrade"
    assert_eq "$(git config --file "$home/.gitconfig" --get-all include.path)" "$config/onerose/gitconfig" "upgraded include"
    assert_eq "$(git config --file "$home/.gitconfig" user.name)" "Test User" "preserved Git identity"
    assert_eq "$(cat "$config/onerose/mark")" server "migrated host mark"
    [[ -L "$bin/monorose-banner" ]] || fail "missing compatibility link"
    HOME="$home" ZDOTDIR="$home" XDG_CONFIG_HOME="$config" MONOROSE_MARK=legacy \
        STARSHIP_CONFIG="$config/monorose/starship.toml" zsh -i +o zle -c '
        [[ $EXISTING_VAR == 1 && $AFTER_HOOK == 1 && $STARSHIP_CONFIG == "$XDG_CONFIG_HOME/onerose/starship.toml" ]] || exit 1
        [[ $ONEROSE_BADGE == legacy && $(ff --badge) == legacy ]] || exit 1
        export ONEROSE_MARK=preferred
        _onerose_sync_badge
        [[ $MONOROSE_BADGE == preferred && $(monorose-banner --badge) == preferred ]] || exit 1
        unset ONEROSE_MARK MONOROSE_MARK
        _onerose_sync_badge
        [[ $ONEROSE_BADGE == server && $(ff --badge) == server ]]
    '
    "${install[@]}" --mark replacement >/dev/null
    "${install[@]}" >/dev/null
    assert_eq "$(cat "$config/onerose/mark")" replacement "new mark wins on reinstall"
    pass "monorose upgrade preserves settings, backups, banner command and legacy overrides"

    printf '# >>> monorose >>>\nexport CUSTOM=1\n# <<< monorose <<<\n' > "$home/.zshrc"
    if "${install[@]}" --mark changed >/dev/null 2>&1; then fail "accepted an edited Zsh hook"; fi
    grep -Fxq 'export CUSTOM=1' "$home/.zshrc" || fail "edited hook was overwritten"
    assert_eq "$(cat "$config/onerose/mark")" replacement "refused upgrade changed mark"
    pass "edited theme blocks stop the upgrade before writing"
}

run_local_user_tests() {
    printf '\n=== Local isolated HOME tests (%s) ===\n' "$(uname -s)"
    bash -n "${REPO_ROOT}/install.sh"
    pass "install.sh syntax valid under bash"

    local tmp_home
    tmp_home="$(mktemp -d)"
    trap 'rm -rf "${tmp_home:-}"' RETURN

    # Seed pre-existing user files to verify backup + non-destructive append
    printf 'export EXISTING_VAR=1\n' > "${tmp_home}/.zshrc"
    printf '[user]\n    name = Test User\n' > "${tmp_home}/.gitconfig"

    # 1. --dry-run makes no modifications
    HOME="$tmp_home" XDG_CONFIG_HOME="" bash "${REPO_ROOT}/install.sh" --user --offline --dry-run --mark testmark >/dev/null
    [[ ! -d "${tmp_home}/.config/onerose" ]] || fail "dry-run should not create ~/.config/onerose"
    [[ ! -e "${tmp_home}/.hushlogin" ]] || fail "dry-run should not create ~/.hushlogin"
    pass "dry-run makes no filesystem changes"

    # 2. First --user --offline install with --mark
    HOME="$tmp_home" XDG_CONFIG_HOME="" bash "${REPO_ROOT}/install.sh" --user --offline --mark local-dev >/dev/null
    [[ -f "${tmp_home}/.config/onerose/zshrc" ]] || fail "missing user zshrc"
    [[ -f "${tmp_home}/.config/onerose/starship.toml" ]] || fail "missing user starship.toml"
    [[ -f "${tmp_home}/.config/onerose/gitconfig" ]] || fail "missing user gitconfig"
    [[ -x "${tmp_home}/.local/bin/onerose-banner" ]] || fail "missing executable onerose-banner"
    [[ -f "${tmp_home}/.hushlogin" ]] || fail "missing ~/.hushlogin"
    assert_eq "$(cat "${tmp_home}/.config/onerose/mark")" "local-dev" "mark file content"
    grep -Fq 'export EXISTING_VAR=1' "${tmp_home}/.zshrc" || fail "existing .zshrc content lost"
    grep -Fq 'name = Test User' "${tmp_home}/.gitconfig" || fail "existing .gitconfig content lost"
    ls "${tmp_home}"/.zshrc.onerose.bak.* >/dev/null 2>&1 || fail "missing .zshrc backup"
    ls "${tmp_home}"/.gitconfig.onerose.bak.* >/dev/null 2>&1 || fail "missing .gitconfig backup"
    pass "user offline install preserves existing files, creates backups, mark, and .hushlogin"

    # 3. Idempotency on second run
    local bak_before bak_after hook_cnt inc_cnt
    bak_before="$(ls -1 "${tmp_home}"/.*.onerose.bak.* | wc -l | tr -d ' ')"
    HOME="$tmp_home" XDG_CONFIG_HOME="" bash "${REPO_ROOT}/install.sh" --user --offline --mark local-dev >/dev/null
    bak_after="$(ls -1 "${tmp_home}"/.*.onerose.bak.* | wc -l | tr -d ' ')"
    hook_cnt="$(grep -Fc '# >>> onerose >>>' "${tmp_home}/.zshrc")"
    # shellcheck disable=SC2088
    inc_cnt="$(grep -Fc '~/.config/onerose/gitconfig' "${tmp_home}/.gitconfig")"
    assert_eq "$bak_after" "$bak_before" "no extra backups on rerun"
    assert_eq "$hook_cnt" "1" "single onerose hook in .zshrc"
    assert_eq "$inc_cnt" "1" "single include in .gitconfig"
    pass "user install is idempotent on repeat run"

    # 4. This shell has no interactive terminal for line editing.
    local badge_out
    badge_out="$(HOME="$tmp_home" ZDOTDIR="$tmp_home" XDG_CONFIG_HOME="" zsh -i +o zle -c 'print -rn -- "$ONEROSE_BADGE"')"
    assert_eq "$badge_out" "local-dev" "zsh loaded custom mark from user config"
    pass "isolated zsh loads user-installed onerose config cleanly"
    test_user_upgrade "$tmp_home/upgrade"

    # Explicit XDG_CONFIG_HOME and the implicit default can point to the same directory.
    printf '[include]\n    path = ~/.config/monorose/gitconfig\n' > "$tmp_home/.gitconfig"
    HOME="$tmp_home" XDG_CONFIG_HOME="$tmp_home/.config" bash "$REPO_ROOT/install.sh" --user --offline >/dev/null
    assert_eq "$(git config --file "$tmp_home/.gitconfig" --get-all include.path)" \
        "$tmp_home/.config/onerose/gitconfig" "single Git include with explicit XDG_CONFIG_HOME"
    pass "upgrades the default Git include when XDG_CONFIG_HOME becomes explicit"

    # 5. --keep-motd skips .hushlogin
    local tmp_home2
    tmp_home2="$(mktemp -d)"
    HOME="$tmp_home2" XDG_CONFIG_HOME="" bash "${REPO_ROOT}/install.sh" --user --offline --keep-motd >/dev/null
    [[ ! -e "${tmp_home2}/.hushlogin" ]] || fail "--keep-motd should not create .hushlogin"
    rm -rf "$tmp_home2"
    pass "--keep-motd skips .hushlogin"

    # 6. Banner detects narrow vs wide PTY width even when COLUMNS is unset
    if command -v python3 >/dev/null 2>&1; then
        python3 - "${REPO_ROOT}/config/bin/onerose-banner" <<'PY'
import fcntl, os, pty, struct, subprocess, sys, termios

banner = sys.argv[1]

def run_in_pty(cols):
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, cols, 0, 0))
    env = {k: v for k, v in os.environ.items() if k != "COLUMNS"}
    proc = subprocess.Popen([banner], stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True)
    os.close(slave)
    chunks = []
    while True:
        try:
            data = os.read(master, 4096)
            if not data:
                break
            chunks.append(data)
        except OSError:
            break
    os.close(master)
    rc = proc.wait()
    assert rc == 0, f"banner exited with {rc}"
    return b"".join(chunks).decode("utf-8", errors="replace")

narrow = run_in_pty(71)
assert "⡠⢲⠇" not in narrow and "│" in narrow, f"expected compact banner at 71 cols, got:\n{narrow}"

wide = run_in_pty(120)
assert "⡠⢲⠇" in wide and "│" not in wide, f"expected wide rose banner at 120 cols, got:\n{wide}"
PY
        pass "onerose-banner switches between compact (<100) and wide (>=100) layouts by PTY width"
    fi

    # 7. macOS rejects --system
    if [[ "$(uname -s)" == "Darwin" ]]; then
        if HOME="$tmp_home" bash "${REPO_ROOT}/install.sh" --system --offline >/dev/null 2>&1; then
            fail "macOS should reject --system"
        fi
        pass "macOS rejects --system with clear error"
    fi

    rm -rf "$tmp_home"
    trap - RETURN
}

run_docker_distro_test() {
    local name="$1" image="$2" expected_hex="$3" extra_platform="${4:-}"
    printf '\n=== Docker test: %s (%s) ===\n' "$name" "$image"

    local docker_args=(run --rm)
    if [[ -n "$extra_platform" ]]; then
        docker_args+=(--platform "$extra_platform")
    fi
    docker_args+=(-v "${REPO_ROOT}:/src:ro" -e "EXPECTED_HEX=${expected_hex}" -e "DISTRO_NAME=${name}" "$image")

    docker "${docker_args[@]}" bash -euo pipefail -c '
        login_shell() { getent passwd "$1" | cut -d: -f7; }
        check_zsh_login() {
            [[ "$(login_shell "$1")" -ef "$zsh_path" ]] || { echo "$1 still uses $(login_shell "$1")"; exit 1; }
            [[ -f /home/$1/.zshrc && "$(stat -c %U "/home/$1/.zshrc")" == "$1" ]] || { echo "$1 missing own .zshrc"; exit 1; }
            su - "$1" -c '\''test -n "$ZSH_VERSION"'\'' || { echo "$1 did not log in with zsh"; exit 1; }
        }

        # A direct root install must cover accounts created before /etc/skel was populated.
        unset SUDO_USER
        useradd -m -s /bin/bash beforeuser
        useradd -m -s /bin/sh customuser
        echo "export KEEP_ME=yes" > /home/customuser/.zshrc
        useradd -r -m -s /bin/bash serviceuser
        nologin="$(command -v nologin)"
        useradd -m -s "$nologin" blockeduser
        useradd -m -s /bin/false otheruser
        rm -f /home/{beforeuser,serviceuser,blockeduser,otheruser}/.zshrc

        # 1. System-wide online install (also verifies starship SHA-256 on Ubuntu 24.04)
        /src/install.sh --system --source /src
        zsh_path="$(command -v zsh)"
        check_zsh_login beforeuser
        [[ "$(login_shell root)" -ef "$zsh_path" && -f /root/.zshrc ]]
        [[ "$(stat -c %U /home/beforeuser/.hushlogin)" == beforeuser ]]
        [[ "$(login_shell customuser)" -ef "$zsh_path" && "$(cat /home/customuser/.zshrc)" == "export KEEP_ME=yes" ]]
        [[ "$(login_shell serviceuser)" == /bin/bash && "$(login_shell blockeduser)" == "$nologin" ]]
        [[ "$(login_shell otheruser)" == /bin/false ]]
        for u in serviceuser blockeduser otheruser; do
            [[ ! -e /home/$u/.zshrc && ! -e /home/$u/.hushlogin ]] || { echo "unexpected changes for $u"; exit 1; }
        done

        # 2. Repeat shell setup too: no duplicate defaults, gitconfig includes or extra backups.
        bak_before=$(find /etc -maxdepth 2 -name "*.onerose.bak.*" 2>/dev/null | wc -l | tr -d " ")
        /src/install.sh --system --no-packages --source /src
        bak_after=$(find /etc -maxdepth 2 -name "*.onerose.bak.*" 2>/dev/null | wc -l | tr -d " ")
        [[ "$bak_after" == "$bak_before" ]] || { echo "unexpected backup created on repeat --system run ($bak_before -> $bak_after)"; exit 1; }
        inc_cnt=$(grep -Fc "/etc/onerose/gitconfig" /etc/gitconfig)
        [[ "$inc_cnt" -eq 1 ]] || { echo "duplicate /etc/gitconfig include: $inc_cnt"; exit 1; }
        [[ -f /etc/skel/.zshrc ]] || { echo "missing /etc/skel/.zshrc"; exit 1; }
        [[ -f /etc/skel/.hushlogin ]] || { echo "missing /etc/skel/.hushlogin"; exit 1; }
        [[ -f /root/.hushlogin ]] || { echo "missing /root/.hushlogin"; exit 1; }

        # 3. Verify core binaries actually execute (catches glibc mismatches) and delta gitconfig
        for cmd in zsh starship eza rg fzf zoxide delta duf btop onerose-banner; do
            command -v "$cmd" >/dev/null 2>&1 || { echo "missing binary: $cmd"; exit 1; }
        done
        starship --version >/dev/null
        eza --version >/dev/null
        delta --version >/dev/null
        if ! command -v bat >/dev/null 2>&1 && ! command -v batcat >/dev/null 2>&1; then
            echo "missing bat/batcat"; exit 1
        fi
        if ! command -v fd >/dev/null 2>&1 && ! command -v fdfind >/dev/null 2>&1; then
            echo "missing fd/fdfind"; exit 1
        fi
        [[ "$(git config --system core.pager || git config core.pager)" == "delta" ]] \
            || { echo "git pager is not delta"; exit 1; }

        # 4. Verify root zsh, OS icon hex, starship prompt, and banner
        root_hex=$(zsh -i +o zle -c '\''printf "%s" "$ONEROSE_BADGE"'\'' | od -An -tx1 | tr -d " \n")
        [[ "$root_hex" == "$EXPECTED_HEX" ]] || { echo "root badge hex mismatch: got $root_hex, want $EXPECTED_HEX"; exit 1; }
        zsh -i +o zle -c '\''starship prompt --status=0 --cmd-duration=0 >/dev/null'\''
        /usr/local/bin/onerose-banner

        # 5. Create new regular user and verify inherited system setup + user-level offline override
        useradd -m testuser
        check_zsh_login testuser
        [[ -f /home/testuser/.hushlogin ]] || { echo "new user missing .hushlogin from /etc/skel"; exit 1; }
        if [[ -f /etc/adduser.conf ]] && command -v adduser >/dev/null; then
            comment=--gecos
            if adduser --help | grep -q -- "--comment"; then comment=--comment; fi
            adduser --quiet --disabled-password "$comment" "" addeduser
            check_zsh_login addeduser
        fi
        user_hex=$(su - testuser -c '\''zsh -i +o zle -c "printf \"%s\" \"\$ONEROSE_BADGE\""'\'' | od -An -tx1 | tr -d " \n")
        [[ "$user_hex" == "$EXPECTED_HEX" ]] || { echo "user badge hex mismatch: got $user_hex, want $EXPECTED_HEX"; exit 1; }

        # 5b. Preview and opt-outs must leave login shells and new-user defaults alone.
        useradd -m -s /bin/bash existinguser
        rm -f /home/existinguser/.zshrc /home/existinguser/.hushlogin
        useradd -D -s /bin/sh
        /src/install.sh --system --no-packages --dry-run >/dev/null
        [[ ! -e /home/existinguser/.zshrc && "$(login_shell existinguser)" == /bin/bash ]]
        useradd -D | grep -Fxq "SHELL=/bin/sh"
        /src/install.sh --system --no-packages --no-chsh --keep-motd
        [[ -f /home/existinguser/.zshrc && ! -e /home/existinguser/.hushlogin ]]
        [[ "$(login_shell existinguser)" == /bin/bash ]]
        rm /home/existinguser/.zshrc
        SUDO_USER=existinguser /src/install.sh --system --offline --source /src
        [[ "$(login_shell existinguser)" == /bin/bash ]]
        useradd -D | grep -Fxq "SHELL=/bin/sh"
        [[ -f /home/existinguser/.zshrc ]] || { echo "SUDO_USER missing .zshrc"; exit 1; }
        [[ -f /home/existinguser/.hushlogin ]] || { echo "SUDO_USER missing .hushlogin"; exit 1; }
        [[ "$(stat -c %U /home/existinguser/.zshrc)" == "existinguser" ]] || { echo "wrong owner on SUDO_USER .zshrc"; exit 1; }

        # A caller without sbin on PATH must still get the useradd default.
        rm /home/beforeuser/.zshrc
        PATH=/usr/bin:/bin /src/install.sh --system --no-packages
        check_zsh_login beforeuser
        check_zsh_login existinguser
        [[ "$(useradd -D | sed -n "s/^SHELL=//p")" -ef "$zsh_path" ]]

        # 6. Run --user --offline --mark inside regular user + repeat run for idempotency
        su - testuser -c '\''/src/install.sh --user --offline --source /src --mark custom-u'\''
        su - testuser -c '\''/src/install.sh --user --offline --source /src --mark custom-u'\''
        hook_cnt=$(grep -Fc "# >>> onerose >>>" /home/testuser/.zshrc)
        [[ "$hook_cnt" -eq 1 ]] || { echo "duplicate user hook: $hook_cnt"; exit 1; }
        custom_badge=$(su - testuser -c '\''zsh -i +o zle -c "print -rn -- \$ONEROSE_BADGE"'\'')
        [[ "$custom_badge" == "custom-u" ]] || { echo "user mark mismatch: $custom_badge"; exit 1; }

        # 7. Upgrade the previous system layout, including the original banner command.
        printf "[include]\n    path = /etc/monorose/gitconfig\n" > /etc/gitconfig
        printf "old-host\n" > /etc/monorose-mark
        printf "# monorose-banner · Cross-platform (macOS & Linux) compact status banner\n" > /usr/local/bin/monorose-banner
        /src/install.sh --system --offline
        /src/install.sh --system --offline
        [[ "$(git config --system --get-all include.path)" == /etc/onerose/gitconfig ]]
        [[ "$(cat /etc/onerose-mark)" == old-host && "$(monorose-banner --badge)" == old-host ]]
        [[ "$(MONOROSE_MARK=legacy onerose-banner --badge)" == legacy ]]
        [[ "$(su - testuser -c "onerose-banner --badge")" == custom-u ]]
        echo "OK: ${DISTRO_NAME} passed all checks"
    '
    pass "Docker test passed for ${name}"
}

arch_image() {
    if [[ "$(uname -m)" == "arm64" || "$(uname -m)" == "aarch64" ]]; then
        printf '%s' "menci/archlinuxarm:latest"
    else
        printf '%s' "archlinux:latest"
    fi
}

main() {
    unset ONEROSE_MARK MONOROSE_MARK STARSHIP_CONFIG
    export TERM=xterm-256color
    local target="${1:-all}"
    case "$target" in
        local)
            run_local_user_tests
            ;;
        debian12)
            run_docker_distro_test "debian-12" "debian:12-slim" "f3b0a39a"
            ;;
        debian13|debian)
            run_docker_distro_test "debian-13" "debian:trixie-slim" "f3b0a39a"
            ;;
        ubuntu22)
            run_docker_distro_test "ubuntu-22.04" "ubuntu:22.04" "f3b09588"
            ;;
        ubuntu24|ubuntu)
            run_docker_distro_test "ubuntu-24.04" "ubuntu:24.04" "f3b09588"
            ;;
        ubuntu26)
            run_docker_distro_test "ubuntu-26.04" "ubuntu:26.04" "f3b09588"
            ;;
        arch)
            run_docker_distro_test "arch" "$(arch_image)" "f3b0a387"
            ;;
        all)
            run_local_user_tests
            run_docker_distro_test "debian-12" "debian:12-slim" "f3b0a39a"
            run_docker_distro_test "debian-13" "debian:trixie-slim" "f3b0a39a"
            run_docker_distro_test "ubuntu-22.04" "ubuntu:22.04" "f3b09588"
            run_docker_distro_test "ubuntu-24.04" "ubuntu:24.04" "f3b09588"
            run_docker_distro_test "ubuntu-26.04" "ubuntu:26.04" "f3b09588"
            run_docker_distro_test "arch" "$(arch_image)" "f3b0a387"
            ;;
        *)
            printf 'Usage: %s [all|local|debian12|debian13|ubuntu22|ubuntu24|ubuntu26|arch]\n' "$0" >&2
            exit 1
            ;;
    esac
    printf '\nAll %d checks passed.\n' "$PASS_COUNT"
}

main "$@"

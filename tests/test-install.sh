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
    local install=(env HOME="$home" XDG_CONFIG_HOME="$config" XDG_STATE_HOME="" bash "$REPO_ROOT/install.sh" --user --offline)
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
    grep -Fq '# >>> onerose >>>' "$home/.gitconfig" || fail "missing gitconfig start marker after upgrade"
    grep -Fq '# <<< onerose <<<' "$home/.gitconfig" || fail "missing gitconfig end marker after upgrade"
    local state_file="$home/.local/state/onerose/state"
    [[ -f "$state_file" ]] || fail "missing user state file after upgrade"
    grep -Fxq "$(printf 'file_orig\t%s\tlegacy-monorose-banner' "$bin/monorose-banner")" "$state_file" \
        || fail "missing legacy-monorose-banner origin in state"
    [[ -f "$home/.local/state/onerose/backups/legacy-monorose-banner" ]] \
        || fail "missing legacy-monorose-banner backup file"
    grep -Fxq "$(printf 'created_symlink\t%s\tonerose-banner' "$bin/monorose-banner")" "$state_file" \
        || fail "missing monorose-banner symlink entry in state"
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

    # Edited gitconfig theme block must also stop the upgrade before writing.
    cp "$home/original-zshrc" "$home/.zshrc"
    printf '# >>> onerose >>>\n[include]\n    path = ~/custom.gitconfig\n# <<< onerose <<<\n' > "$home/.gitconfig"
    if "${install[@]}" --mark changed2 >/dev/null 2>&1; then fail "accepted an edited gitconfig block"; fi
    grep -Fq 'path = ~/custom.gitconfig' "$home/.gitconfig" || fail "edited gitconfig block was overwritten"
    assert_eq "$(cat "$config/onerose/mark")" replacement "refused gitconfig upgrade changed mark"
    pass "edited gitconfig theme blocks stop the upgrade before writing"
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
    HOME="$tmp_home" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --offline --dry-run --mark testmark >/dev/null
    [[ ! -d "${tmp_home}/.config/onerose" ]] || fail "dry-run should not create ~/.config/onerose"
    [[ ! -d "${tmp_home}/.local/state/onerose" ]] || fail "dry-run should not create state dir"
    [[ ! -e "${tmp_home}/.hushlogin" ]] || fail "dry-run should not create ~/.hushlogin"
    pass "dry-run makes no filesystem changes"

    # 2. First --user --offline install with --mark
    HOME="$tmp_home" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --offline --mark local-dev >/dev/null
    [[ -f "${tmp_home}/.config/onerose/zshrc" ]] || fail "missing user zshrc"
    [[ -f "${tmp_home}/.config/onerose/starship.toml" ]] || fail "missing user starship.toml"
    [[ -f "${tmp_home}/.config/onerose/gitconfig" ]] || fail "missing user gitconfig"
    [[ -x "${tmp_home}/.local/bin/onerose-banner" ]] || fail "missing executable onerose-banner"
    [[ -f "${tmp_home}/.hushlogin" ]] || fail "missing ~/.hushlogin"
    assert_eq "$(cat "${tmp_home}/.config/onerose/mark")" "local-dev" "mark file content"
    grep -Fq 'export EXISTING_VAR=1' "${tmp_home}/.zshrc" || fail "existing .zshrc content lost"
    grep -Fq 'name = Test User' "${tmp_home}/.gitconfig" || fail "existing .gitconfig content lost"
    grep -Fq '# >>> onerose >>>' "${tmp_home}/.gitconfig" || fail "missing gitconfig start marker"
    grep -Fq '# <<< onerose <<<' "${tmp_home}/.gitconfig" || fail "missing gitconfig end marker"
    ls "${tmp_home}"/.zshrc.onerose.bak.* >/dev/null 2>&1 || fail "missing .zshrc backup"
    ls "${tmp_home}"/.gitconfig.onerose.bak.* >/dev/null 2>&1 || fail "missing .gitconfig backup"
    local user_state="${tmp_home}/.local/state/onerose/state"
    [[ -f "$user_state" ]] || fail "missing user state manifest"
    grep -Fxq "$(printf 'version\t1')" "$user_state" || fail "missing state version"
    grep -Fxq "$(printf 'mode\tuser')" "$user_state" || fail "missing state mode"
    grep -Fxq "$(printf 'file_present\t%s' "${tmp_home}/.zshrc")" "$user_state" || fail "missing .zshrc presence in state"
    grep -Fxq "$(printf 'file_present\t%s' "${tmp_home}/.gitconfig")" "$user_state" || fail "missing .gitconfig presence in state"
    grep -Fq "$(printf 'created_file\t%s\t' "${tmp_home}/.hushlogin")" "$user_state" || fail "missing .hushlogin in state"
    pass "user offline install preserves existing files, creates backups, markers, state, and .hushlogin"

    # 3. Idempotency on second run
    local bak_before bak_after hook_cnt inc_cnt state_snap="${tmp_home}/state.snap"
    cp "$user_state" "$state_snap"
    bak_before="$(ls -1 "${tmp_home}"/.*.onerose.bak.* | wc -l | tr -d ' ')"
    HOME="$tmp_home" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --offline --mark local-dev >/dev/null
    bak_after="$(ls -1 "${tmp_home}"/.*.onerose.bak.* | wc -l | tr -d ' ')"
    hook_cnt="$(grep -Fc '# >>> onerose >>>' "${tmp_home}/.zshrc")"
    # shellcheck disable=SC2088
    inc_cnt="$(grep -Fc '~/.config/onerose/gitconfig' "${tmp_home}/.gitconfig")"
    assert_eq "$bak_after" "$bak_before" "no extra backups on rerun"
    assert_eq "$hook_cnt" "1" "single onerose hook in .zshrc"
    assert_eq "$inc_cnt" "1" "single include in .gitconfig"
    cmp -s "$state_snap" "$user_state" || fail "state manifest changed on repeat install"
    pass "user install and state manifest are idempotent on repeat run"

    # 4. This shell has no interactive terminal for line editing.
    local badge_out
    badge_out="$(HOME="$tmp_home" ZDOTDIR="$tmp_home" XDG_CONFIG_HOME="" zsh -i +o zle -c 'print -rn -- "$ONEROSE_BADGE"')"
    assert_eq "$badge_out" "local-dev" "zsh loaded custom mark from user config"
    pass "isolated zsh loads user-installed onerose config cleanly"
    test_user_upgrade "$tmp_home/upgrade"

    # Explicit XDG_CONFIG_HOME and the implicit default can point to the same directory.
    printf '[include]\n    path = ~/.config/monorose/gitconfig\n' > "$tmp_home/.gitconfig"
    HOME="$tmp_home" XDG_CONFIG_HOME="$tmp_home/.config" XDG_STATE_HOME="" bash "$REPO_ROOT/install.sh" --user --offline >/dev/null
    assert_eq "$(git config --file "$tmp_home/.gitconfig" --get-all include.path)" \
        "$tmp_home/.config/onerose/gitconfig" "single Git include with explicit XDG_CONFIG_HOME"
    pass "upgrades the default Git include when XDG_CONFIG_HOME becomes explicit"

    # Shared [include] section keeps unrelated paths while migrating legacy onerose/monorose include into a marked block.
    printf '[include]\n    path = ~/.gitconfig.local\n    path = ~/.config/monorose/gitconfig\n' > "$tmp_home/.gitconfig"
    HOME="$tmp_home" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "$REPO_ROOT/install.sh" --user --offline >/dev/null
    HOME="$tmp_home" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "$REPO_ROOT/install.sh" --user --offline >/dev/null
    local all_inc=""
    all_inc="$(git config --file "$tmp_home/.gitconfig" --get-all include.path | tr '\n' '|')"
    # shellcheck disable=SC2088
    assert_eq "$all_inc" '~/.gitconfig.local|~/.config/onerose/gitconfig|' "shared include preserves other paths"
    assert_eq "$(grep -Fc '# >>> onerose >>>' "$tmp_home/.gitconfig")" "1" "single marked block in shared gitconfig"
    pass "shared [include] section preserves other paths and isolates marked onerose block"

    # 5. --keep-motd skips .hushlogin and fresh HOME records file_absent
    local tmp_home2
    tmp_home2="$(mktemp -d)"
    HOME="$tmp_home2" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --offline --keep-motd >/dev/null
    [[ ! -e "${tmp_home2}/.hushlogin" ]] || fail "--keep-motd should not create .hushlogin"
    grep -Fxq "$(printf 'file_absent\t%s' "${tmp_home2}/.zshrc")" "${tmp_home2}/.local/state/onerose/state" \
        || fail "fresh HOME should record file_absent for .zshrc"
    grep -Fxq "$(printf 'file_absent\t%s' "${tmp_home2}/.gitconfig")" "${tmp_home2}/.local/state/onerose/state" \
        || fail "fresh HOME should record file_absent for .gitconfig"
    rm -rf "$tmp_home2"
    pass "--keep-motd skips .hushlogin and fresh HOME records file_absent in state"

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

    test_user_uninstall "$tmp_home/uninstall"

    rm -rf "$tmp_home"
    trap - RETURN
}

test_user_uninstall() {
    local root="$1"
    mkdir -p "$root"

    # Invalid flag combinations fail cleanly
    if HOME="$root" bash "${REPO_ROOT}/install.sh" --user --purge >/dev/null 2>&1; then
        fail "--purge without --uninstall should fail"
    fi
    if HOME="$root" bash "${REPO_ROOT}/install.sh" --user --restore-shell /bin/bash >/dev/null 2>&1; then
        fail "--restore-shell without --uninstall should fail"
    fi
    if HOME="$root" bash "${REPO_ROOT}/install.sh" --user --uninstall --restore-shell bash >/dev/null 2>&1; then
        fail "relative --restore-shell should fail"
    fi
    pass "uninstall flag validation rejects invalid combinations"

    # 1. Existing user files -> install -> dry-run uninstall -> uninstall (keep mark) -> byte-for-byte restore
    local h1="$root/h1"
    mkdir -p "$h1"
    printf 'export EXISTING_VAR=1\n' > "$h1/.zshrc"
    printf '[user]\n    name = Test User\n' > "$h1/.gitconfig"
    cp "$h1/.zshrc" "$h1/orig.zshrc"
    cp "$h1/.gitconfig" "$h1/orig.gitconfig"

    HOME="$h1" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --offline --mark myhost >/dev/null
    HOME="$h1" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --uninstall --dry-run >/dev/null
    [[ -f "$h1/.config/onerose/zshrc" && -f "$h1/.local/state/onerose/state" && -f "$h1/.hushlogin" ]] \
        || fail "uninstall --dry-run modified user files"

    HOME="$h1" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --uninstall >/dev/null
    cmp -s "$h1/orig.zshrc" "$h1/.zshrc" || fail ".zshrc not restored byte-for-byte after uninstall"
    cmp -s "$h1/orig.gitconfig" "$h1/.gitconfig" || fail ".gitconfig not restored byte-for-byte after uninstall"
    [[ ! -e "$h1/.hushlogin" && ! -e "$h1/.local/bin/onerose-banner" && ! -e "$h1/.config/onerose/zshrc" && ! -d "$h1/.local/state/onerose" ]] \
        || fail "leftover user files after uninstall"
    [[ -f "$h1/.config/onerose/mark" && "$(cat "$h1/.config/onerose/mark")" == "myhost" ]] \
        || fail "host mark should be preserved without --purge"
    # Repeat uninstall is idempotent
    HOME="$h1" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --uninstall >/dev/null
    pass "user uninstall restores original configs byte-for-byte, preserves mark, and is idempotent"

    # 2. Fresh HOME (file_absent) + --purge + downloaded bin removal + user-modified .hushlogin preserved
    local h2="$root/h2"
    mkdir -p "$h2/.local/bin"
    HOME="$h2" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --offline --mark purgehost >/dev/null
    printf 'keep me\n' > "$h2/.hushlogin"
    printf '#!/bin/sh\necho fake\n' > "$h2/.local/bin/starship"
    printf 'installed_bin\t%s\n' "$h2/.local/bin/starship" >> "$h2/.local/state/onerose/state"
    HOME="$h2" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --uninstall --purge >/dev/null
    [[ ! -e "$h2/.zshrc" && ! -e "$h2/.gitconfig" && ! -d "$h2/.config/onerose" && ! -e "$h2/.local/bin/starship" ]] \
        || fail "user --uninstall --purge did not clean fresh install and downloaded binaries"
    [[ -f "$h2/.hushlogin" && "$(cat "$h2/.hushlogin")" == "keep me" ]] \
        || fail "modified .hushlogin should be preserved"
    pass "user --uninstall --purge removes fresh files, mark, and downloaded binaries while preserving modified files"

    # 3. Fallback user uninstall without state manifest (legacy shared include + monorose-banner symlink)
    local h3="$root/h3"
    mkdir -p "$h3/.local/bin"
    printf 'export KEEP=1\n' > "$h3/.zshrc"
    printf '[include]\n    path = ~/.gitconfig.local\n    path = ~/.config/monorose/gitconfig\n' > "$h3/.gitconfig"
    printf '# monorose-banner · Cross-platform (macOS & Linux) compact status banner\n' > "$h3/.local/bin/monorose-banner"
    HOME="$h3" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --offline --mark fbhost >/dev/null
    rm -rf "$h3/.local/state/onerose"
    HOME="$h3" XDG_CONFIG_HOME="" XDG_STATE_HOME="" bash "${REPO_ROOT}/install.sh" --user --uninstall --purge >/dev/null
    grep -Fxq 'export KEEP=1' "$h3/.zshrc" && ! grep -Fq 'onerose' "$h3/.zshrc" \
        || fail "fallback user uninstall failed to clean .zshrc"
    grep -Fq 'path = ~/.gitconfig.local' "$h3/.gitconfig" && ! grep -Fq 'onerose' "$h3/.gitconfig" \
        || fail "fallback user uninstall failed to preserve shared gitconfig include"
    [[ -f "$h3/.local/bin/monorose-banner" && ! -L "$h3/.local/bin/monorose-banner" ]] \
        || fail "fallback user uninstall failed to restore monorose-banner"
    [[ ! -d "$h3/.config/onerose" && -f "$h3/.hushlogin" ]] \
        || fail "fallback user uninstall should clean config dir and preserve unowned .hushlogin"
    pass "fallback user uninstall cleans legacy install without state manifest"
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
        orig_root_shell="$(login_shell root)"
        orig_useradd_shell="$(useradd -D | sed -n "s/^SHELL=//p" | head -n 1)"
        orig_adduser_dshell=""
        if [[ -f /etc/adduser.conf ]]; then
            orig_adduser_dshell="$(awk "/^[[:space:]]*DSHELL[[:space:]]*=/{sub(/^[[:space:]]*DSHELL[[:space:]]*=[[:space:]]*/,\"\"); print; exit}" /etc/adduser.conf)"
        fi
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

        # 1b. Verify system state manifest and primary backups
        state_file=/var/lib/onerose/state
        [[ -f "$state_file" ]] || { echo "missing /var/lib/onerose/state"; exit 1; }
        grep -Fxq "$(printf "version\t1")" "$state_file" || { echo "missing state version"; exit 1; }
        grep -Fxq "$(printf "mode\tsystem")" "$state_file" || { echo "missing state mode"; exit 1; }
        grep -Fq "# >>> onerose >>>" /etc/gitconfig || { echo "missing /etc/gitconfig start marker"; exit 1; }
        grep -Fq "# <<< onerose <<<" /etc/gitconfig || { echo "missing /etc/gitconfig end marker"; exit 1; }
        grep -Fxq "$(printf "file_absent\t/etc/starship.toml")" "$state_file" || { echo "missing file_absent for /etc/starship.toml"; exit 1; }
        if grep -Fxq "$(printf "file_orig\t/etc/zsh/zshrc\tetc-zsh-zshrc")" "$state_file"; then
            [[ -f /var/lib/onerose/backups/etc-zsh-zshrc ]] || { echo "missing primary backup for /etc/zsh/zshrc"; exit 1; }
            orig_etc_zshrc_sha="$(sha256sum /var/lib/onerose/backups/etc-zsh-zshrc | awk "{print \$1}")"
        else
            grep -Fxq "$(printf "file_absent\t/etc/zsh/zshrc")" "$state_file" || { echo "missing origin for /etc/zsh/zshrc"; exit 1; }
            orig_etc_zshrc_sha=""
        fi
        skel_zshrc_sha="$(sha256sum /etc/skel/.zshrc | awk "{print \$1}")"
        grep -Fxq "$(printf "created_file\t/etc/skel/.zshrc\t%s" "$skel_zshrc_sha")" "$state_file" \
            || { echo "missing or wrong sha for /etc/skel/.zshrc in state"; exit 1; }
        grep -Fxq "$(printf "created_file\t/home/beforeuser/.zshrc\t%s" "$skel_zshrc_sha")" "$state_file" \
            || { echo "missing /home/beforeuser/.zshrc in state"; exit 1; }
        if grep -Fq "/home/customuser/.zshrc" "$state_file"; then
            echo "pre-existing /home/customuser/.zshrc should not be marked created_file"; exit 1
        fi
        grep -Fxq "$(printf "user_shell\troot\t%s" "$orig_root_shell")" "$state_file" \
            || { echo "missing root original shell in state"; exit 1; }
        grep -Fxq "$(printf "user_shell\tbeforeuser\t/bin/bash")" "$state_file" \
            || { echo "missing beforeuser original shell in state"; exit 1; }
        grep -Fxq "$(printf "user_shell\tcustomuser\t/bin/sh")" "$state_file" \
            || { echo "missing customuser original shell in state"; exit 1; }
        if [[ -n "$orig_useradd_shell" && "$orig_useradd_shell" != "$zsh_path" ]]; then
            grep -Fxq "$(printf "useradd_shell\tdefault\t%s" "$orig_useradd_shell")" "$state_file" \
                || { echo "missing useradd_shell in state"; exit 1; }
        fi
        if [[ -f /etc/adduser.conf ]]; then
            grep -Fq "$(printf "adduser_dshell\tdefault\t")" "$state_file" \
                || { echo "missing adduser_dshell in state"; exit 1; }
        fi
        if [[ -x /usr/local/bin/starship ]]; then
            grep -Fxq "$(printf "installed_bin\t/usr/local/bin/starship")" "$state_file" \
                || { echo "missing installed_bin for downloaded starship"; exit 1; }
        fi

        # 2. Repeat shell setup too: no duplicate defaults, gitconfig includes, state mutations, or extra backups.
        cp "$state_file" /tmp/state.before
        bak_before=$(find /etc -maxdepth 2 -name "*.onerose.bak.*" 2>/dev/null | wc -l | tr -d " ")
        /src/install.sh --system --no-packages --source /src
        bak_after=$(find /etc -maxdepth 2 -name "*.onerose.bak.*" 2>/dev/null | wc -l | tr -d " ")
        [[ "$bak_after" == "$bak_before" ]] || { echo "unexpected backup created on repeat --system run ($bak_before -> $bak_after)"; exit 1; }
        [[ "$(sha256sum /tmp/state.before | awk "{print \$1}")" == "$(sha256sum "$state_file" | awk "{print \$1}")" ]] \
            || { echo "state file changed on repeat --system run"; exit 1; }
        if [[ -n "$orig_etc_zshrc_sha" ]]; then
            [[ "$(sha256sum /var/lib/onerose/backups/etc-zsh-zshrc | awk "{print \$1}")" == "$orig_etc_zshrc_sha" ]] \
                || { echo "primary backup for /etc/zsh/zshrc was overwritten"; exit 1; }
        fi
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

        # 8. Full rollback checks: user uninstall, state-based system uninstall, --purge, and fallback without state.
        su - testuser -c '\''/src/install.sh --user --uninstall --purge'\''
        [[ ! -d /home/testuser/.config/onerose && ! -e /home/testuser/.local/bin/onerose-banner && ! -d /home/testuser/.local/state/onerose ]] \
            || { echo "user uninstall --purge left files for testuser"; exit 1; }
        ! grep -Fq "onerose" /home/testuser/.zshrc || { echo "onerose hook remained in testuser .zshrc"; exit 1; }

        # Modify existinguser starter .zshrc and switch existinguser to /bin/sh to verify user changes are preserved.
        echo "export KEEP_AFTER_UNINSTALL=1" >> /home/existinguser/.zshrc
        chsh -s /bin/sh existinguser

        # 8a. System uninstall --dry-run makes no changes
        /src/install.sh --uninstall --system --dry-run >/dev/null
        [[ -f /var/lib/onerose/state && -x /usr/local/bin/onerose-banner && "$(login_shell beforeuser)" == */zsh ]] \
            || { echo "system uninstall --dry-run modified state"; exit 1; }

        # 8b. State-based system uninstall (without --purge): restores originals, preserves mark & user edits
        /src/install.sh --uninstall --system
        if [[ -n "$orig_etc_zshrc_sha" ]]; then
            [[ "$(sha256sum /etc/zsh/zshrc | awk "{print \$1}")" == "$orig_etc_zshrc_sha" ]] \
                || { echo "/etc/zsh/zshrc not restored to primary backup"; exit 1; }
        else
            [[ ! -e /etc/zsh/zshrc ]] || { echo "/etc/zsh/zshrc should be removed when absent originally"; exit 1; }
        fi
        [[ ! -e /etc/starship.toml && ! -e /etc/gitconfig && ! -d /etc/onerose && ! -e /usr/local/bin/onerose-banner ]] \
            || { echo "system uninstall left files behind"; exit 1; }
        [[ -f /usr/local/bin/monorose-banner && ! -L /usr/local/bin/monorose-banner ]] \
            || { echo "legacy monorose-banner was not restored"; exit 1; }
        [[ ! -e /etc/skel/.zshrc && ! -e /etc/skel/.hushlogin && ! -e /home/beforeuser/.zshrc && ! -e /home/beforeuser/.hushlogin ]] \
            || { echo "unchanged starter files were not removed"; exit 1; }
        [[ -f /home/customuser/.zshrc && "$(cat /home/customuser/.zshrc)" == "export KEEP_ME=yes" ]] \
            || { echo "pre-existing customuser .zshrc was altered"; exit 1; }
        [[ -f /home/existinguser/.zshrc ]] && grep -Fq "export KEEP_AFTER_UNINSTALL=1" /home/existinguser/.zshrc \
            || { echo "user-edited existinguser .zshrc was deleted"; exit 1; }
        [[ "$(login_shell root)" == "$orig_root_shell" ]] || { echo "root shell not restored"; exit 1; }
        [[ "$(login_shell beforeuser)" == "/bin/bash" ]] || { echo "beforeuser shell not restored"; exit 1; }
        [[ "$(login_shell customuser)" == "/bin/sh" ]] || { echo "customuser shell not restored"; exit 1; }
        [[ "$(login_shell existinguser)" == "/bin/sh" ]] || { echo "existinguser custom shell was overwritten"; exit 1; }
        if [[ -n "$orig_useradd_shell" ]]; then
            [[ "$(useradd -D | sed -n "s/^SHELL=//p" | head -n 1)" == "$orig_useradd_shell" ]] \
                || { echo "useradd -D shell not restored"; exit 1; }
        fi
        if [[ -f /etc/adduser.conf ]]; then
            if [[ -n "$orig_adduser_dshell" ]]; then
                grep -Fxq "DSHELL=$orig_adduser_dshell" /etc/adduser.conf || { echo "adduser DSHELL not restored"; exit 1; }
            else
                ! grep -Eq "^[[:space:]]*DSHELL[[:space:]]*=" /etc/adduser.conf || { echo "added adduser DSHELL not removed"; exit 1; }
            fi
        fi
        [[ -f /etc/onerose-mark && "$(cat /etc/onerose-mark)" == "old-host" ]] \
            || { echo "/etc/onerose-mark should be preserved without --purge"; exit 1; }
        [[ ! -d /var/lib/onerose ]] || { echo "/var/lib/onerose was not removed"; exit 1; }

        # 8c. --purge removes mark and downloaded binaries recorded in state
        rm -f /usr/local/bin/monorose-banner
        /src/install.sh --system --no-packages --source /src --mark purge-test
        printf "#!/bin/sh\necho fake\n" > /usr/local/bin/onerose-test-bin
        chmod +x /usr/local/bin/onerose-test-bin
        printf "installed_bin\t/usr/local/bin/onerose-test-bin\n" >> /var/lib/onerose/state
        /src/install.sh --uninstall --system --purge
        [[ ! -e /etc/onerose-mark && ! -e /usr/local/bin/onerose-test-bin && ! -d /var/lib/onerose ]] \
            || { echo "--purge did not remove mark, downloaded bin, and state"; exit 1; }

        # 8d. Fallback rollback without state manifest (v1.1.1 installs): safe default + --restore-shell
        rm -f /etc/*.onerose.bak.* /etc/zsh/*.onerose.bak.*
        /src/install.sh --system --no-packages --source /src --mark fb-test
        rm -rf /var/lib/onerose
        /src/install.sh --uninstall --system --dry-run >/dev/null
        [[ -x /usr/local/bin/onerose-banner && "$(login_shell beforeuser)" == */zsh ]] \
            || { echo "fallback --dry-run modified state"; exit 1; }
        /src/install.sh --uninstall --system --purge
        [[ ! -e /etc/starship.toml && ! -e /etc/gitconfig && ! -d /etc/onerose && ! -e /usr/local/bin/onerose-banner && ! -e /etc/onerose-mark ]] \
            || { echo "fallback uninstall left files behind"; exit 1; }
        [[ ! -e /etc/skel/.zshrc && ! -e /home/beforeuser/.zshrc ]] \
            || { echo "fallback uninstall did not clean unchanged starter .zshrc"; exit 1; }
        [[ -f /home/beforeuser/.hushlogin ]] \
            || { echo "fallback uninstall should preserve unowned .hushlogin"; exit 1; }
        [[ "$(login_shell root)" == */zsh && "$(login_shell beforeuser)" == */zsh ]] \
            || { echo "fallback uninstall changed login shells without --restore-shell"; exit 1; }
        if [[ -f /etc/zsh/zshrc ]]; then
            echo "# post-uninstall note" >> /etc/zsh/zshrc
        fi
        /src/install.sh --uninstall --system --restore-shell /bin/bash
        if [[ -f /etc/zsh/zshrc ]]; then
            grep -Fq "# post-uninstall note" /etc/zsh/zshrc \
                || { echo "second fallback run overwrote post-uninstall /etc/zsh/zshrc edit"; exit 1; }
        fi
        [[ "$(login_shell root)" == "/bin/bash" && "$(login_shell beforeuser)" == "/bin/bash" && "$(login_shell customuser)" == "/bin/bash" ]] \
            || { echo "fallback --restore-shell did not switch Zsh accounts back to /bin/bash"; exit 1; }
        [[ "$(useradd -D | sed -n "s/^SHELL=//p" | head -n 1)" == "/bin/bash" ]] \
            || { echo "fallback --restore-shell did not restore useradd -D"; exit 1; }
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
    unset ONEROSE_MARK MONOROSE_MARK STARSHIP_CONFIG XDG_STATE_HOME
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

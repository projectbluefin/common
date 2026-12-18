#!/usr/bin/env bats

setup() {
    command -v zsh >/dev/null 2>&1 || skip "zsh is not installed"
    ZSH_BIN="$(command -v zsh)"
    CONFIG_DIR="$BATS_TEST_DIRNAME/../system_files/bluefin/etc"
    TEST_HOME="$BATS_TEST_TMPDIR/home with spaces"
    mkdir -p "$TEST_HOME"
}

run_zsh() {
    # Keep the runner's dotfiles, XDG paths, and shell state out of the test.
    # TERM=dumb stands in for the terminal every real login has: Fedora's
    # /etc/zlogout runs `clear`, which prints "TERM environment variable not
    # set." when TERM is missing and nothing for a dumb terminal.
    run env -i HOME="$TEST_HOME" PATH="/usr/bin:/bin" LANG=C.UTF-8 TERM=dumb \
        "$ZSH_BIN" "$@"
}

assert_quiet() {
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "zsh: all shipped startup files have valid syntax" {
    local file
    for file in zshenv zshrc zlogin zsh/zprofile; do
        run_zsh -fn "$CONFIG_DIR/$file"
        assert_quiet
    done
}

@test "zshrc: a missing user script directory is silent" {
    run_zsh -fc 'source "$1"' zsh "$CONFIG_DIR/zshrc"
    assert_quiet
}

@test "zshrc: an empty user script directory is silent" {
    mkdir -p "$TEST_HOME/.zsh"
    run_zsh -fc 'source "$1"' zsh "$CONFIG_DIR/zshrc"
    assert_quiet
}

@test "zshrc: nested user scripts are sourced" {
    mkdir -p "$TEST_HOME/.zsh/a/b"
    printf 'export BLUEFIN_ZSH_TEST=nested\n' > "$TEST_HOME/.zsh/a/b/config.zsh"
    run_zsh -fc 'source "$1"; print -r -- "$BLUEFIN_ZSH_TEST"' zsh "$CONFIG_DIR/zshrc"
    [ "$status" -eq 0 ]
    [ "$output" = nested ]
}

@test "zshrc: creates the completion cache when it is missing" {
    run_zsh -fc 'source "$1"' zsh "$CONFIG_DIR/zshrc"
    assert_quiet
    [ -s "$TEST_HOME/.cache/prezto/zcompdump" ]
}

@test "zshrc: links Homebrew completions before compinit" {
    local prefix="$BATS_TEST_TMPDIR/linuxbrew"
    local site_functions="$prefix/share/zsh/site-functions"
    mkdir -p "$prefix/bin" "$site_functions"
    cat > "$prefix/bin/brew" <<'EOF'
#!/bin/sh
case "$1" in
  shellenv)
    printf 'export PATH="%s/bin:$PATH"\n' "$FAKE_BREW_PREFIX"
    printf 'fpath[1,0]="%s/share/zsh/site-functions"\n' "$FAKE_BREW_PREFIX"
    ;;
  --prefix)
    printf '%s\n' "$FAKE_BREW_PREFIX"
    ;;
  completions)
    mkdir -p "$FAKE_BREW_PREFIX/share/zsh/site-functions"
    printf '#compdef brew\n_brew() { : }\n' > "$FAKE_BREW_PREFIX/share/zsh/site-functions/_brew"
    ;;
esac
EOF
    chmod +x "$prefix/bin/brew"
    sed "s|/home/linuxbrew/.linuxbrew|$prefix|g" "$CONFIG_DIR/zshrc" > "$BATS_TEST_TMPDIR/zshrc"
    run env -i HOME="$TEST_HOME" PATH="/usr/bin:/bin" LANG=C.UTF-8 TERM=dumb \
        FAKE_BREW_PREFIX="$prefix" "$ZSH_BIN" -fic \
        'fpath=(${fpath:#*site-functions*}); source "$1"; (( $+functions[_brew] ))' \
        zsh "$BATS_TEST_TMPDIR/zshrc"
    assert_quiet
}

@test "zlogin: a missing user script directory is silent" {
    run_zsh -fc 'source "$1"' zsh "$CONFIG_DIR/zlogin"
    assert_quiet
}

@test "zlogin: an empty user script directory is silent" {
    mkdir -p "$TEST_HOME/.zsh"
    run_zsh -fc 'source "$1"' zsh "$CONFIG_DIR/zlogin"
    assert_quiet
}

@test "zlogin: nested user scripts are compiled" {
    mkdir -p "$TEST_HOME/.zsh/a/b"
    printf ': nested script\n' > "$TEST_HOME/.zsh/a/b/config.zsh"
    # Bats captures the background subshell's output too, waiting for its pipe
    # to close before run returns. A status-only check would miss its errors.
    run_zsh -fc 'source "$1"' zsh "$CONFIG_DIR/zlogin"
    assert_quiet
    [ -s "$TEST_HOME/.zsh/a/b/config.zsh.zwc" ]
}

@test "zlogin: compiles the completion cache used by zshrc" {
    mkdir -p "$TEST_HOME/.cache/prezto"
    printf ': zcompdump\n' > "$TEST_HOME/.cache/prezto/zcompdump"
    run_zsh -fc 'source "$1"' zsh "$CONFIG_DIR/zlogin"
    assert_quiet
    [ -s "$TEST_HOME/.cache/prezto/zcompdump.zwc" ]
}

@test "zlogin: compiles the completion cache under XDG_CACHE_HOME" {
    local xdg_cache="$BATS_TEST_TMPDIR/xdg-cache"
    mkdir -p "$xdg_cache/prezto"
    printf ': zcompdump\n' > "$xdg_cache/prezto/zcompdump"
    run env -i HOME="$TEST_HOME" XDG_CACHE_HOME="$xdg_cache" PATH="/usr/bin:/bin" \
        LANG=C.UTF-8 TERM=dumb "$ZSH_BIN" -fc 'source "$1"' zsh "$CONFIG_DIR/zlogin"
    assert_quiet
    [ -s "$xdg_cache/prezto/zcompdump.zwc" ]
}

@test "zshenv: user bin precedes local bin and user dot-bin comes last" {
    run_zsh -fc 'PATH=/usr/bin:/bin; source "$1"; print -r -- "$PATH"' zsh "$CONFIG_DIR/zshenv"
    [ "$status" -eq 0 ]
    [ "$output" = "$TEST_HOME/bin:/usr/local/bin:/usr/bin:/bin:$TEST_HOME/.bin" ]
}

@test "zshenv: nested shells do not duplicate PATH entries" {
    run_zsh -fc 'PATH=/usr/bin:/bin; source "$1"; source "$1"; print -r -- "$PATH"' zsh "$CONFIG_DIR/zshenv"
    [ "$status" -eq 0 ]
    [ "$output" = "$TEST_HOME/bin:/usr/local/bin:/usr/bin:/bin:$TEST_HOME/.bin" ]
}

@test "zshenv: later global startup files remain enabled" {
    run_zsh -fc 'setopt rcs globalrcs; source "$1"; [[ -o globalrcs ]]' zsh "$CONFIG_DIR/zshenv"
    assert_quiet
}

require_installed_config() {
    [ "${ZSH_TEST_INSTALLED:-0}" = 1 ] || skip "run in the Fedora CI container with the overlay installed"
    # Fail, rather than skip, if the container did not install this checkout.
    local file
    for file in zshenv zshrc zlogin; do
        cmp "$CONFIG_DIR/$file" "/etc/$file"
    done
}

@test "Fedora zsh: interactive startup discovers the installed environment and user scripts" {
    require_installed_config
    mkdir -p "$TEST_HOME/.zsh/a/b"
    printf 'export BLUEFIN_ZSH_TEST=nested\n' > "$TEST_HOME/.zsh/a/b/config.zsh"
    # No source command or ZDOTDIR redirection: zsh must find /etc/zsh* itself.
    run_zsh -ic 'print -r -- "$SYSTEM:$ZSHCONFIG:$BLUEFIN_ZSH_TEST"; print -r -- "$PATH"'
    [ "$status" -eq 0 ]
    [ "$output" = "Linux:$TEST_HOME/.zsh:nested
$TEST_HOME/bin:/usr/local/bin:/usr/bin:/bin:$TEST_HOME/.bin" ]
}

@test "Fedora zsh: login startup discovers the installed rc and compiler" {
    require_installed_config
    mkdir -p "$TEST_HOME/.zsh/a/b"
    printf 'export BLUEFIN_ZSH_TEST=login\n' > "$TEST_HOME/.zsh/a/b/config.zsh"
    run_zsh -lic 'print -r -- "$BLUEFIN_ZSH_TEST"'
    [ "$status" -eq 0 ]
    [ "$output" = login ]
    [ -s "$TEST_HOME/.zsh/a/b/config.zsh.zwc" ]
}

@test "Fedora zsh: profile.d runs once in non-login and login shells" {
    require_installed_config
    printf 'export BLUEFIN_PROFILE_D=$((${BLUEFIN_PROFILE_D:-0} + 1))\n' > /etc/profile.d/zz-bluefin-test.sh
    run_zsh -ic 'print -r -- "$BLUEFIN_PROFILE_D"'
    local nonlogin_status=$status nonlogin_output=$output
    run_zsh -lic 'print -r -- "$BLUEFIN_PROFILE_D"'
    rm -f /etc/profile.d/zz-bluefin-test.sh
    [ "$nonlogin_status" -eq 0 ]
    [ "$nonlogin_output" = 1 ]
    [ "$status" -eq 0 ]
    [ "$output" = 1 ]
}

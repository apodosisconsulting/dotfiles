#!/usr/bin/env bash
# What ./bootstrap.sh builds on a new Debian or Ubuntu server, checked on one.
#
# Not a test-*.sh suite, so tests/run.sh, the hooks and `make test` never run
# it. It installs packages and a Neovim, generates a locale, changes a login
# shell and, with --as-user, creates an account, which is only acceptable on a
# machine that is thrown away afterwards: it refuses to start anywhere but a
# container. It needs the network: apt's archive, and GitHub for Neovim, the
# tree-sitter CLI, every plugin and every parser's source. CI runs
# it in one per release and account (.github/workflows/ci.yml). By hand, from
# the repo root, with any docker:
#
#   tar -cf - . | docker run -i --rm debian:13 bash -c \
#     'mkdir /src && tar -xf - -C /src && bash /src/tests/linux-server.sh'
#
# Two accounts, because those are the two a cloud image hands you:
#
#   --as-root  root, with no sudo installed, as on a stock Debian image. The
#              default.
#   --as-user  a new user who has passwordless sudo and no password
#
# Each starts from the untouched image, so the packages, the locale and the
# login shell are all still to do when bootstrap.sh runs.

case "${OSTYPE:-}" in
  linux*) : ;;
  *)
    echo "tests/linux-server.sh: for a Linux container; this is ${OSTYPE:-an unknown system}" >&2
    exit 1
    ;;
esac
if [ ! -f /.dockerenv ] && [ ! -f /run/.containerenv ] && [ "${DOTFILES_THROWAWAY_MACHINE:-}" != 1 ]; then
  echo "tests/linux-server.sh: REFUSING TO RUN outside a container. It installs packages and" >&2
  echo "changes a login shell. On a VM you will delete, set DOTFILES_THROWAWAY_MACHINE=1." >&2
  exit 1
fi

case "${1:---as-root}" in
  --as-root) : ;;
  --as-user)
    # Still root here: make the account, hand it a copy of the repo where the
    # README's one command would have cloned it, and start again as that user.
    # env -i, so nothing of root's environment comes along.
    src="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq && apt-get install -y -qq sudo >/dev/null || exit 1
    useradd --create-home --shell /bin/bash dev || exit 1
    echo 'dev ALL=(ALL) NOPASSWD:ALL' >/etc/sudoers.d/dev
    cp -R "$src" /home/dev/dotfiles && chown -R dev: /home/dev/dotfiles || exit 1
    exec runuser -u dev -- env -i HOME=/home/dev USER=dev LOGNAME=dev \
      PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
      bash /home/dev/dotfiles/tests/linux-server.sh
    ;;
  *)
    echo "usage: tests/linux-server.sh [--as-root | --as-user]" >&2
    exit 2
    ;;
esac

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

me="$(id -un)"
repo="$HOME/dotfiles"
log="$TEST_TMP/bootstrap.log"

# Follows no link, so a dangling one still counts as there.
exists() { [ -e "$1" ] || [ -L "$1" ]; }

if exists "$HOME/.zshrc"; then
  echo "tests/linux-server.sh: $HOME/.zshrc already exists, so this is not a fresh machine" >&2
  exit 1
fi

# Ubuntu's container image tells dpkg to leave out /usr/share/doc; its server
# image does not. apt's fzf keeps its zsh scripts there and .zshrc sources
# them, so the rule goes before anything is installed.
if [ -f /etc/dpkg/dpkg.cfg.d/excludes ]; then
  if [ "$EUID" -eq 0 ]; then rm /etc/dpkg/dpkg.cfg.d/excludes; else sudo rm /etc/dpkg/dpkg.cfg.d/excludes; fi
fi

# Where the README's one command clones it.
if [ "$REPO_ROOT" != "$repo" ]; then
  cp -R "$REPO_ROOT" "$repo" || exit 1
fi

# nvim's config directory is linked whole, so lazy.nvim writes its lock file
# straight into the repo. A copy is taken now: it is what the plugins are
# held to, and what the file itself is held to at the end.
lock="$repo/nvim/.config/nvim/lazy-lock.json"
lock_before="$TEST_TMP/lazy-lock.json"
cp "$lock" "$lock_before" || exit 1

echo "== bootstrap.sh on a fresh machine, as $me =="
"$repo/bootstrap.sh" >"$log" 2>&1
rc=$?

# A release whose git is too old for the stowed git config is refused, which
# is the right outcome there and the whole of what there is to check: that it
# really is too old, and that the refusal left nothing half done.
if [ "$rc" -ne 0 ] && grep -q 'needs 2.35 or newer' "$log"; then
  echo "  (refused: $(grep -m1 'needs 2.35 or newer' "$log"))"
  # sort -C -V succeeds when the two are in version order, 2.35 first.
  here="$(git version | cut -d' ' -f3)"
  if printf '%s\n' 2.35 "$here" | sort -C -V; then too_old=no; else too_old=yes; fi
  assert "git $here really is older than 2.35" [ "$too_old" = yes ]
  refute "nothing was linked: no ~/.zshrc" exists "$HOME/.zshrc"
  refute "and no git config" exists "$HOME/.config/git"
  refute "the login shell was left alone" \
    [ "$(getent passwd "$me" | cut -d: -f7)" = "$(command -v zsh)" ]
  finish
  exit
fi

[ "$rc" -eq 0 ] || tail -n 40 "$log"
assert "bootstrap.sh exits 0" [ "$rc" -eq 0 ]
# Every warning it has is something left undone: a download that failed, a
# plugin not installed, a parser not built.
grep '^WARN:' "$log" | sed 's/^/    /'
refute "and warns about nothing" grep -q '^WARN:' "$log"

echo
echo "== what it linked =="
assert "$HOME/.zshrc is a link into the repo" \
  [ "$(readlink -f "$HOME/.zshrc")" = "$repo/zsh/.zshrc" ]
assert "so is tmux.conf" \
  [ "$(readlink -f "$HOME/.config/tmux/tmux.conf")" = "$repo/tmux/.config/tmux/tmux.conf" ]
assert "and git's config" \
  [ "$(readlink -f "$HOME/.config/git/config")" = "$repo/git/.config/git/config" ]
assert "the tmux helper scripts are in ~/.local/bin" [ -x "$HOME/.local/bin/tmux-sessionizer" ]
refute "$HOME/.local is not one link into the repo" [ -L "$HOME/.local" ]
refute "nor is $HOME/.config" [ -L "$HOME/.config" ]
assert "and nvim's config directory" \
  [ "$(readlink -f "$HOME/.config/nvim")" = "$repo/nvim/.config/nvim" ]
refute "the wezterm package is not stowed" exists "$HOME/.config/wezterm"
assert "zsh is $me's login shell" \
  [ "$(getent passwd "$me" | cut -d: -f7)" = "$(command -v zsh)" ]

echo
echo "== an interactive zsh =="
# As sshd starts one: next to nothing in the environment but a terminal type
# and SSH_CONNECTION, and a terminal, which script(1) supplies. Without one zsh
# cannot switch its line editor on, and fzf's scripts, which switch it off and
# on around themselves, draw a complaint that no login ever sees. $1 is a file
# of zsh to run once .zshrc has, $2... are extra variables.
in_zsh() {
  local file="$1"
  shift
  env -i HOME="$HOME" USER="$me" LOGNAME="$me" TERM=xterm-256color \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin "$@" \
    script -qec "zsh -i $file" /dev/null </dev/null | tr -d '\r'
}
ssh_conn="SSH_CONNECTION=192.0.2.1 50000 192.0.2.2 22"
# "started" is printed first, so anything above it is something .zshrc wrote
# on its way up; the terminal carries stdout and stderr alike.
cat >"$TEST_TMP/probe.zsh" <<'PROBE'
print -r -- "started"
print -r -- "autosuggest=${+functions[_zsh_autosuggest_start]}"
print -r -- "highlight=${+functions[_zsh_highlight]}"
print -r -- "ctrl_r=$(bindkey "^R")"
print -r -- "tab=$(bindkey "^I")"
print -r -- "editor=$EDITOR visual=$VISUAL git=$(git var GIT_EDITOR)"
print -r -- "vim_alias=${+aliases[vim]}"
print -r -- "prompt=[$PROMPT]"
print -r -- "locale_errors=$(locale 2>&1 | grep -c "Cannot set")"
PROBE
out="$(in_zsh "$TEST_TMP/probe.zsh" "$ssh_conn")"
[ "$(printf '%s\n' "$out" | head -n 1)" = started ] || printf '%s\n' "$out" | sed 's/^/    /'
assert "it starts without printing anything, error or otherwise" \
  [ "$(printf '%s\n' "$out" | head -n 1)" = started ]
assert "zsh-autosuggestions is loaded" contains "$out" "autosuggest=1"
assert "zsh-syntax-highlighting is loaded" contains "$out" "highlight=1"
assert "Ctrl-R is fzf's history search" \
  contains "$(printf '%s\n' "$out" | grep '^ctrl_r=')" fzf-history-widget
assert "Tab goes through fzf's completion" \
  contains "$(printf '%s\n' "$out" | grep '^tab=')" fzf-completion
assert "EDITOR and VISUAL are nvim, and git follows them" \
  contains "$out" "editor=nvim visual=nvim git=nvim"
assert "vim is an alias for it" contains "$out" "vim_alias=1"
assert "over ssh the prompt names the user and the host" contains "$out" "prompt=[%n@%m %1~ %# ]"
assert "the locale .zshrc sets exists, so nothing warns about it" contains "$out" "locale_errors=0"
assert "without ssh the prompt is the directory alone" \
  contains "$(in_zsh "$TEST_TMP/probe.zsh")" "prompt=[%1~ %# ]"

echo
echo "== tmux =="
TMUX_SOCK="$(tmux_test_socket linux)"
require_private_socket
trap cleanup_tmux_suite EXIT
# A server started with a PATH of its own, then the stowed config sourced from
# a client: that way tmux reports every line it rejects, inside a block or not,
# on every release (a config read at start is reported only in the first pane,
# and not by every release).
server_path=/usr/local/bin:/usr/bin:/bin:/dotfiles-test-marker
env PATH="$server_path" tmux -L "$TMUX_SOCK" -f /dev/null new-session -d -x 80 -y 24
said="$(t source-file "$HOME/.config/tmux/tmux.conf" 2>&1)"
rc=$?
[ -n "$said" ] && printf '%s\n' "$said" | sed 's/^/    /'
# A function, because `assert "..." [ a ] && [ b ]` asserts only the first.
loaded_quietly() { [ "$rc" -eq 0 ] && [ -z "$said" ]; }
assert "tmux $(tmux -V | cut -d' ' -f2) loads tmux.conf without a complaint" loaded_quietly
assert "the config took effect (the prefix is C-a)" [ "$(t show -gv prefix)" = C-a ]
assert "no copy-command, there being no pbcopy to pipe to" [ -z "$(t show -sv copy-command)" ]
paste="$(t list-keys -T prefix | grep -E '[[:space:]]\][[:space:]]')"
assert "prefix ] pastes tmux's own buffer" contains "$paste" "paste-buffer -p"
refute "and never calls pbpaste" contains "$paste" pbpaste
assert "copies still go out by OSC 52 (set-clipboard on)" [ "$(t show -sv set-clipboard)" = on ]
assert "the server's PATH is left as it was started with" \
  [ "$(t show-environment -g PATH)" = "PATH=$server_path" ]
# The tpm line runs in the background; give it time to have complained.
sleep 2
refute "starting tmux fetched no plugin manager" exists "$HOME/.config/tmux/plugins/tpm"
assert "and put no error in the first window" [ "$(t display-message -p '#{pane_in_mode}')" = 0 ]

echo
echo "== git =="
g="$TEST_TMP/repo"
git init -q "$g"
assert "git reads the stowed config (a new repo starts on main)" \
  [ "$(git -C "$g" symbolic-ref --short HEAD 2>/dev/null)" = main ]
refute "the stowed config names no editor" git config --get core.editor
commit() { (cd "$g" && echo "$1" >f && git add f && git commit -q -m "$1") >/dev/null 2>&1; }
switch() { (cd "$g" && git checkout -q "$@") >/dev/null 2>&1; }
assert "a commit goes through with the stowed identity" commit one
# Checkout and merge are where a git too old for the stowed
# merge.conflictstyle dies, so both are run, and on the same file from two
# branches so the merge has a conflict to show in that style.
assert "git $(git version | cut -d' ' -f3) can make a branch and switch to it" switch -b side
commit two
assert "and switch back" switch main
commit three
merged="$(cd "$g" && git merge side 2>&1)"
assert "a merge runs as far as its conflict" contains "$merged" CONFLICT
assert "which shows the common ancestor, as the config asks" \
  contains "$(cat "$g/f")" "|||||||"

echo
echo "== Neovim =="
# Never without a limit: an nvim that stops to ask for a key would hold a
# headless run, and CI with it, until the job's own timeout.
nvh() { timeout 120 nvim --headless "$@" 2>&1; }
data="$HOME/.local/share/nvim"
nvim_pin="$(sed -n 's/^  local nvim_version=\([0-9.]*\) .*/\1/p' "$repo/bootstrap.sh")"
assert "nvim is the release bootstrap.sh names ($nvim_pin)" \
  [ "$(nvim --version | awk 'NR == 1 { print $2 }')" = "v$nvim_pin" ]
assert "its files are root's, not the uid that built the release" \
  [ "$(stat -c %U:%G /opt/nvim/bin/nvim)" = root:root ]
# The newest CLI needs a newer glibc than Debian 12 has, and bootstrap.sh
# picks an older one there. Whichever it picked has to start.
assert "the tree-sitter CLI runs on this release's $(getconf GNU_LIBC_VERSION)" quietly tree-sitter --version

# Every plugin lazy runs on this machine, at the commit the lock file pinned
# for it before bootstrap.sh ran: what the Mac runs. The copy, because an nvim
# that moved the plugins on would have rewritten the file to match. Asked of
# lazy, because the lock file also pins the language-server plugins, which
# lsp.lua keeps off a server. A plugin the lock file does not know is adrift
# too.
adrift=""
running=0
while read -r tag name dir; do
  [ "$tag" = PLUGIN ] || continue
  running=$((running + 1))
  commit="$(sed -n "s/^  \"$name\": {.*\"commit\": \"\([0-9a-f]*\)\".*/\1/p" "$lock_before")"
  [ -n "$commit" ] && [ "$(git -C "$dir" rev-parse HEAD 2>/dev/null)" = "$commit" ] || adrift="$adrift $name"
done < <(nvh -c 'lua for _, p in ipairs(require("lazy").plugins()) do io.stdout:write("PLUGIN " .. p.name .. " " .. p.dir .. "\n") end' -c 'qa!')
[ -z "$adrift" ] || echo "    not at its commit:$adrift"
assert "lazy has plugins to look at" [ "$running" -gt 0 ]
assert "all $running are installed, each at the commit lazy-lock.json pins" [ -z "$adrift" ]

# The parsers treesitter.lua lists: built here, not the handful Neovim ships
# with, and loadable, which is the question on Debian 12, where they are built
# by an older CLI than nvim-treesitter asks for. Asked with a file open,
# because that is what loads nvim-treesitter, and only then is its parser
# directory somewhere nvim looks.
printf 'services:\n  web:\n    image: nginx\n' >"$TEST_TMP/compose.yaml"
parsers="$(sed -n '/^local parsers = {$/,/^}$/p' "$repo/nvim/.config/nvim/lua/rich/plugins/treesitter.lua" |
  grep -vE '^[[:space:]]*--' | grep -oE '"[a-z_]+"' | tr -d '"')"
unbuilt=""
for name in $parsers; do
  [ -e "$data/site/parser/$name.so" ] || unbuilt="$unbuilt $name"
done
[ -z "$unbuilt" ] || echo "    not built:$unbuilt"
assert "treesitter.lua lists parsers to look for" [ -n "$parsers" ]
assert "every one of them was built on this machine" [ -z "$unbuilt" ]
out="$(PARSERS="$(printf '%s' "$parsers" | paste -sd, -)" nvh "$TEST_TMP/compose.yaml" \
  -c 'lua local bad = {} for l in vim.gsplit(vim.env.PARSERS, ",") do local ok, added = pcall(vim.treesitter.language.add, l) if not (ok and added) then bad[#bad + 1] = l end end io.stdout:write("UNLOADABLE=[" .. table.concat(bad, ",") .. "]\n")' \
  -c 'qa!')"
assert "and nvim loads every one" contains "$out" "UNLOADABLE=[]"

assert "ripgrep, which telescope lists and searches files with, is installed" quietly command -v rg
out="$(nvh -c 'lua require("lazy").load({ plugins = { "telescope.nvim" } }) io.stdout:write("FZF=" .. tostring(require("telescope").extensions.fzf ~= nil) .. "\n")' -c 'qa!')"
[ "$out" = "FZF=true" ] || printf '%s\n' "$out" | sed 's/^/    /'
assert "telescope loads, with the fzf sorter that was compiled here" [ "$out" = "FZF=true" ]

# No language servers on a server: lsp.lua keeps that plugin, and Mason with
# it, out of a machine with no npm. Without that, opening this file is a
# complaint about yaml-language-server; the last section of this file shows it.
lsp_state='lua local p = require("lazy.core.config").plugins["nvim-lspconfig"] io.stdout:write("LSP=" .. ((p and p._.loaded) and "loaded" or "out") .. "\n")'
out="$(nvh "$TEST_TMP/compose.yaml" -c "$lsp_state" -c 'qa!')"
[ "$out" = "LSP=out" ] || printf '%s\n' "$out" | sed 's/^/    /'
assert "opening a YAML file loads no language-server plugin, and says nothing" [ "$out" = "LSP=out" ]

# And as it is used: in a tmux pane, with a terminal. An error there is a
# press-ENTER prompt, at which the probe never runs and so never writes. Three
# seconds in, so that whatever complains about opening a file has.
cat >"$TEST_TMP/probe.lua" <<'PROBE'
vim.defer_fn(function()
  local buf = vim.api.nvim_get_current_buf()
  vim.cmd("normal! yy")
  local said = vim.api.nvim_exec2("messages", { output = true }).output
  vim.fn.writefile({
    "messages=[" .. said:gsub("\n", " | ") .. "]",
    "highlighter=" .. tostring(vim.treesitter.highlighter.active[buf] ~= nil),
    "clients=" .. #vim.lsp.get_clients(),
  }, vim.env.PROBE_OUT)
  vim.cmd("qa!")
end, 3000)
PROBE
t new-window "PROBE_OUT=$TEST_TMP/probe.out nvim -S $TEST_TMP/probe.lua $TEST_TMP/compose.yaml"
if ! wait_until 30 test -s "$TEST_TMP/probe.out"; then
  echo "    the pane, 30 seconds in:"
  t capture-pane -p | grep -v '^~*$' | cut -c1-150 | sed 's/^/      /'
fi
probe="$(cat "$TEST_TMP/probe.out" 2>/dev/null)"
assert "in a tmux pane nvim opens the file and stops at no prompt" [ -n "$probe" ]
assert "with nothing in :messages" contains "$probe" "messages=[]"
assert "the file is highlighted by its treesitter parser" contains "$probe" "highlighter=true"
assert "no language server is running" contains "$probe" "clients=0"
# clipboard=unnamedplus, and inside tmux nvim's clipboard is tmux: a yank is
# handed to load-buffer -w. With a client attached tmux then writes it to the
# terminal as OSC 52, which was watched once on Debian 12 and 13 and is not
# repeated here: no client is attached, and the stock images have no python
# to attach one with.
yanked() { [ "$(t show-buffer 2>/dev/null)" = "services:" ]; }
assert "a yank in nvim reaches tmux's buffer" wait_until 5 yanked
cmp -s "$lock" "$lock_before" || diff "$lock_before" "$lock" | head -n 12 | sed 's/^/    /'
assert "none of this changed lazy-lock.json" cmp -s "$lock" "$lock_before"

# And outside tmux, as a plain ssh login has it. There is no tmux to hand a
# yank to, so options.lua names a provider of its own: OSC 52 out, the unnamed
# register back. script(1) is the terminal, and what nvim writes to it is kept.
# The same nvim without SSH_TTY is the control: nothing is written then, so
# what is found in the first run is that provider's doing.
#
# The yank and the paste are two commands, not one. Inside a single command
# nvim holds the clipboard call back until the command ends and pastes what
# it has, so a yy and p written together never ask the provider to paste at
# all: with Neovim's own OSC 52 paste swapped in, which waits ten seconds on
# the terminal, that version of this probe still passed.
cat >"$TEST_TMP/yank.lua" <<'PROBE'
vim.defer_fn(function()
  vim.cmd("normal! ggyy")
  vim.cmd("normal! Gp")
  local said = vim.api.nvim_exec2("messages", { output = true }).output
  vim.fn.writefile({
    "lines=[" .. table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "|") .. "]",
    "messages=[" .. said:gsub("\n", " | ") .. "]",
  }, vim.env.PROBE_OUT)
  vim.cmd("qa!")
end, 1000)
PROBE
in_nvim() { # $1 = where to keep what the terminal was sent, $2... = extra variables
  local terminal="$1"
  shift
  rm -f "$TEST_TMP/yank.out"
  env -i HOME="$HOME" USER="$me" LOGNAME="$me" TERM=xterm-256color PROBE_OUT="$TEST_TMP/yank.out" \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin "$@" \
    timeout 60 script -qec "nvim -S $TEST_TMP/yank.lua $TEST_TMP/compose.yaml" /dev/null </dev/null >"$terminal" 2>&1
  cat "$TEST_TMP/yank.out" 2>/dev/null
}
# The whole sequence: ESC ] 52 ; c ; the yanked line in base64.
osc52="$(printf '\033]52;c;%s' "$(printf 'services:\n' | base64)")"
out="$(in_nvim "$TEST_TMP/terminal.ssh" SSH_TTY=/dev/pts/0 "$ssh_conn")"
assert "over ssh with no tmux, a yank is written to the terminal as OSC 52" \
  grep -qaF "$osc52" "$TEST_TMP/terminal.ssh"
assert "p pastes that yank" contains "$out" "lines=[services:|  web:|    image: nginx|services:]"
refute "without asking the terminal for its clipboard, which would be OSC 52 with a ?" \
  grep -qaF "$(printf '\033]52;c;?')" "$TEST_TMP/terminal.ssh"
refute "and nothing is said about a clipboard, missing or slow to answer" contains "$out" "clipboard"
out="$(in_nvim "$TEST_TMP/terminal.console")"
assert "the control ran: the same yank and paste, not over ssh" \
  contains "$out" "lines=[services:|  web:|    image: nginx|services:]"
refute "and wrote no OSC 52" grep -qaF "$osc52" "$TEST_TMP/terminal.console"

echo
echo "== a download is checked before it is used =="
# bootstrap.sh's functions, in a subshell with its set -e.
boot() { (. "$repo/bootstrap.sh" && "$@"); }
printf 'the release\n' >"$TEST_TMP/file"
assert "sha256_is accepts a file under its own sha256" \
  boot sha256_is "$TEST_TMP/file" "$(sha256sum "$TEST_TMP/file" | cut -d' ' -f1)"
refute "and under no other" boot sha256_is "$TEST_TMP/file" "$(printf 'another\n' | sha256sum | cut -d' ' -f1)"
# curl is replaced by a function that writes a file where -o says, and says it
# ran: the network, delivering something that is not the release.
fetch_with_fake_curl() { # $1 = version to ask for
  (
    . "$repo/bootstrap.sh"
    curl() {
      : >"$TEST_TMP/curl-ran"
      while [ $# -gt 1 ]; do
        if [ "$1" = -o ]; then echo "not the release" >"$2"; fi
        shift
      done
    }
    fetch_release neovim/neovim "$1" nvim-linux-x86_64.tar.gz "$TEST_TMP/fetched"
  )
}
said="$(fetch_with_fake_curl 0.0.1 2>&1)"
rc=$?
assert "fetch_release refuses a release it has no sha256 for" [ "$rc" -ne 0 ]
refute "without downloading it" exists "$TEST_TMP/curl-ran"
said="$(fetch_with_fake_curl "$nvim_pin" 2>&1)"
rc=$?
assert "it downloads one it has a sha256 for" exists "$TEST_TMP/curl-ran"
assert "refuses the file when its sha256 is another" [ "$rc" -ne 0 ]
assert "says that is why" contains "$said" "sha256 differs"
refute "and deletes it" exists "$TEST_TMP/fetched"

echo
echo "== a second run =="
links() { find "$HOME" -maxdepth 4 -type l -not -path "$repo/*" -printf '%p -> %l\n' | sort; }
before="$(links)"
"$repo/bootstrap.sh" >"$log.2" 2>&1
rc=$?
[ "$rc" -eq 0 ] || tail -n 40 "$log.2"
assert "it exits 0" [ "$rc" -eq 0 ]
assert "the first run left links to compare" [ -n "$before" ]
assert "and the second leaves exactly those" [ "$before" = "$(links)" ]
refute "it does not generate the locale again" grep -q 'Generating the' "$log.2"
refute "nor change the login shell again" grep -q 'Making zsh the login shell' "$log.2"
refute "nor download Neovim again" grep -q 'Installing Neovim [0-9]' "$log.2"
refute "nor the tree-sitter CLI" grep -q 'Installing the tree-sitter CLI' "$log.2"
refute "and it warns about nothing" grep -q '^WARN:' "$log.2"

echo
echo "== with an npm, the language-server plugin is back =="
# Last, because it changes the machine: an npm on PATH is all lsp.lua's
# condition asks, so lazy installs the plugin and loads it. Then the complaint
# is made that the Neovim section found absent: so the condition is what kept
# that run quiet, and that run could have heard it.
mkdir "$TEST_TMP/npm-bin"
printf '#!/bin/sh\nexit 1\n' >"$TEST_TMP/npm-bin/npm"
chmod +x "$TEST_TMP/npm-bin/npm"
out="$(PATH="$TEST_TMP/npm-bin:$PATH" nvh "$TEST_TMP/compose.yaml" -c "$lsp_state" -c 'qa!')"
assert "the plugin loads" contains "$out" "LSP=loaded"
assert "and says yaml-language-server is not there to run" contains "$out" "yaml-language-server"
cmp -s "$lock" "$lock_before" || diff "$lock_before" "$lock" | head -n 12 | sed 's/^/    /'
assert "lazy-lock.json is as it was through that too" cmp -s "$lock" "$lock_before"

finish

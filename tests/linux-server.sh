#!/usr/bin/env bash
# What ./bootstrap.sh builds on a new Debian or Ubuntu server, checked on one.
#
# Not a test-*.sh suite, so tests/run.sh, the hooks and `make test` never run
# it. It installs packages, a Neovim, a Node, a Go and a Rust, generates a
# locale, changes a login shell and, with --as-user, creates an account, which
# is only acceptable on a machine that is thrown away afterwards: it refuses
# to start anywhere but a container. It needs the network: apt's archive;
# GitHub for Neovim, the tree-sitter CLI, every plugin and every parser's
# source; nodejs.org for Node; go.dev for Go; static.rust-lang.org for rustup
# and the toolchain it installs; and for each language server and formatter
# wherever Mason fetches it from, which is npm's registry, GitHub, PyPI or,
# for the two it builds with Go, Go's module proxy. CI runs it in one per
# release and account (.github/workflows/ci.yml). By hand, from the repo root,
# with any docker:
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

# Either account can: one is root, the other has sudo and no password to give.
as_root() {
  if [ "$EUID" -eq 0 ]; then "$@"; else sudo "$@"; fi
}

if exists "$HOME/.zshrc"; then
  echo "tests/linux-server.sh: $HOME/.zshrc already exists, so this is not a fresh machine" >&2
  exit 1
fi

# Ubuntu's container image tells dpkg to leave out /usr/share/doc; its server
# image does not. apt's fzf keeps its zsh scripts there and .zshrc sources
# them, so the rule goes before anything is installed.
if [ -f /etc/dpkg/dpkg.cfg.d/excludes ]; then
  as_root rm /etc/dpkg/dpkg.cfg.d/excludes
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
# parser not built, a language server Mason could not install.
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
# The home package: what prettier, stylua and clang-format are told. Each looks
# for its file from the one being formatted upwards, so ~ covers what is under it.
home_linked() {
  local f
  for f in .prettierrc .stylua.toml .clang-format; do
    [ "$(readlink -f "$HOME/$f")" = "$repo/home/$f" ] || return 1
  done
}
assert "and the formatters' settings, in ~" home_linked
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
print -r -- "toolchains=$(command -v go) $(command -v cargo) $(command -v rustfmt)"
print -r -- "path=$PATH"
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
# go is linked into /usr/local/bin. cargo and rustfmt are rustup's, in
# ~/.cargo/bin, which is on no PATH until .zshrc sources ~/.cargo/env.
assert "it finds go, and rustup's cargo and rustfmt" \
  contains "$out" "toolchains=/usr/local/bin/go $HOME/.cargo/bin/cargo $HOME/.cargo/bin/rustfmt"
# From here on the PATH is the one that zsh had. A login starts tmux and nvim
# from it, and conform.lua finds rustfmt through it and no other way. Only if
# one was read: without it everything below runs on the PATH this began with,
# and what needs ~/.cargo/bin says so.
login_path="$(printf '%s\n' "$out" | sed -n 's/^path=//p')"
case ":$login_path:" in *:/usr/local/bin:*) export PATH="$login_path" ;; esac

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
mason_packages="$data/mason/packages"
mason_bin="$data/mason/bin"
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
# lazy, because lsp.lua's cond is what decides whether the four
# language-server plugins are among them. A plugin the lock file does not know
# is adrift too.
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

# The language-server plugin is in: bootstrap.sh installed a Node, so lsp.lua's
# cond finds an npm. Opening a file is what loads it, and the whole of what
# nvim prints then is the answer asked for; the last section of this file
# takes the Node away and shows what the cond is for.
lsp_state='lua local p = require("lazy.core.config").plugins["nvim-lspconfig"] io.stdout:write("LSP=" .. ((p and p._.loaded) and "loaded" or "out") .. "\n")'
out="$(nvh "$TEST_TMP/compose.yaml" -c "$lsp_state" -c 'qa!')"
[ "$out" = "LSP=loaded" ] || printf '%s\n' "$out" | sed 's/^/    /'
assert "opening a YAML file loads the language-server plugin, and says nothing" [ "$out" = "LSP=loaded" ]

# And as it is used: in a tmux pane, with a terminal. An error there is a
# press-ENTER prompt, at which the probe never runs and so never writes. Not
# before three seconds, so that whatever complains about opening a file has;
# then as soon as the server named in PROBE_WANT has answered, where one is.
# With a terminal is also the only way Mason installs what lsp.lua's list
# says is missing, so a list that asked for a server Mason cannot install
# here would be a failure reported in :messages, at that prompt.
cat >"$TEST_TMP/probe.lua" <<'PROBE'
local want = vim.env.PROBE_WANT or ""
local polls, done = 0, false
local timer = vim.uv.new_timer()
timer:start(3000, 500, vim.schedule_wrap(function()
  local buf = vim.api.nvim_get_current_buf()
  local wanted = want ~= "" and vim.lsp.get_clients({ bufnr = buf, name = want })[1]
  polls = polls + 1
  if done or not (want == "" or (wanted and wanted.initialized) or polls > 40) then
    return
  end
  done = true
  timer:stop()
  vim.cmd("normal! yy")
  local said = vim.api.nvim_exec2("messages", { output = true }).output
  local names = {}
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    names[#names + 1] = client.name
  end
  table.sort(names)
  vim.fn.writefile({
    "messages=[" .. said:gsub("\n", " | ") .. "]",
    "highlighter=" .. tostring(vim.treesitter.highlighter.active[buf] ~= nil),
    "clients=[" .. table.concat(names, ",") .. "]",
  }, vim.env.PROBE_OUT)
  vim.cmd("qa!")
end))
PROBE
in_pane() { # $1 = file, $2 = the language server to wait for, if any. Prints what the probe wrote, as one line.
  rm -f "$TEST_TMP/probe.out"
  t new-window "PROBE_OUT=$TEST_TMP/probe.out PROBE_WANT=${2:-} nvim -S $TEST_TMP/probe.lua $1"
  if ! wait_until 40 test -s "$TEST_TMP/probe.out"; then
    {
      echo "    the pane, 40 seconds in:"
      t capture-pane -p | grep -v '^~*$' | cut -c1-150 | sed 's/^/      /'
    } >&2
    t kill-window
  fi
  paste -sd' ' "$TEST_TMP/probe.out" 2>/dev/null
}
probe="$(in_pane "$TEST_TMP/compose.yaml" yamlls)"
assert "in a tmux pane nvim opens the file and stops at no prompt" [ -n "$probe" ]
assert "with nothing in :messages" contains "$probe" "messages=[]"
assert "the file is highlighted by its treesitter parser" contains "$probe" "highlighter=true"
assert "and yaml-language-server is attached to it" contains "$probe" "clients=[yamlls]"
# clipboard=unnamedplus, and inside tmux nvim's clipboard is tmux: a yank is
# handed to load-buffer -w. With a client attached tmux then writes it to the
# terminal as OSC 52, which was watched once on Debian 12 and 13 and is not
# repeated here: no client is attached.
yanked() { [ "$(t show-buffer 2>/dev/null)" = "services:" ]; }
assert "a yank in nvim reaches tmux's buffer" wait_until 5 yanked

# A Lua file under ~ with no project around it. ~ has a .stylua.toml now, the
# home package's, which lspconfig counts as the mark of a project: lua_ls was
# given ~ for a root, refused it, and said so at a prompt. lsp.lua's root_dir
# for lua_ls is what leaves ~ out.
mkdir -p "$HOME/loose"
printf 'return 1\n' >"$HOME/loose/mod.lua"
probe="$(in_pane "$HOME/loose/mod.lua" lua_ls)"
assert "a Lua file under ~, in no project, opens at no prompt either" [ -n "$probe" ]
assert "with lua_ls attached and nothing said" contains "$probe" "messages=[] highlighter=true clients=[lua_ls]"

# Go and Rust, each with the toolchain bootstrap.sh installed. The Go file
# alone in a folder, since lsp.lua roots gopls at a loose file's own folder;
# the Rust file in a crate, rust-analyzer wanting a Cargo.toml above it. The
# last section of this file takes both toolchains away and opens these again.
# Each is a program that says "built", for go and cargo to build further on.
mkdir -p "$HOME/loose/go" "$HOME/loose/crate/src"
printf 'package main\n\nimport "fmt"\n\nfunc main() {\n\tfmt.Println("built")\n}\n' >"$HOME/loose/go/main.go"
printf '[package]\nname = "crate"\nversion = "0.1.0"\nedition = "2021"\n' >"$HOME/loose/crate/Cargo.toml"
printf 'fn main() {\n    println!("built");\n}\n' >"$HOME/loose/crate/src/main.rs"
probe="$(in_pane "$HOME/loose/go/main.go" gopls)"
assert "a Go file opens with gopls attached and nothing said" \
  contains "$probe" "messages=[] highlighter=true clients=[gopls]"
probe="$(in_pane "$HOME/loose/crate/src/main.rs" rust_analyzer)"
assert "and a Rust file with rust-analyzer" \
  contains "$probe" "messages=[] highlighter=true clients=[rust_analyzer]"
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
echo "== language servers and formatters =="
# The Node they run on is the editor's own, and nobody else's: in
# /opt/nvim-node, at the version bootstrap.sh names, and on no PATH but nvim's.
# A node in /usr/local/bin would be the one every service on the machine
# started.
node_pin="$(sed -n 's/^  local node_version=\([0-9.]*\) .*/\1/p' "$repo/bootstrap.sh")"
assert "Node is the release bootstrap.sh names ($node_pin)" \
  [ "$(/opt/nvim-node/bin/node --version 2>/dev/null)" = "v$node_pin" ]
assert "its files are root's too" [ "$(stat -c %U:%G /opt/nvim-node/bin/node)" = root:root ]
on_a_login_path() {
  env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin sh -c 'command -v node || command -v npm'
}
refute "and no login or service finds a node or an npm it did not have" quietly on_a_login_path
which_node='lua io.stdout:write("NODE=" .. vim.fn.exepath("node") .. " NPM=" .. vim.fn.exepath("npm") .. "\n")'
out="$(nvh -c "$which_node" -c 'qa!')"
assert "nvim finds both, in /opt/nvim-node" [ "$out" = "NODE=/opt/nvim-node/bin/node NPM=/opt/nvim-node/bin/npm" ]
# Last on nvim's PATH: a node the machine has of its own is the one used, as
# on the Mac, where language servers run on whatever node the shell has.
mkdir "$TEST_TMP/own-node"
printf '#!/bin/sh\n' >"$TEST_TMP/own-node/node"
chmod +x "$TEST_TMP/own-node/node"
out="$(PATH="$TEST_TMP/own-node:$PATH" nvh -c "$which_node" -c 'qa!')"
assert "but a node already on PATH comes first" contains "$out" "NODE=$TEST_TMP/own-node/node "

# Go is the release bootstrap.sh names, unpacked in /opt/go and linked into
# /usr/local/bin, so any shell finds it and so does an nvim however started.
go_pin="$(sed -n 's/^  local go_version=\([0-9.]*\) .*/\1/p' "$repo/bootstrap.sh")"
assert "Go is the release bootstrap.sh names ($go_pin)" \
  [ "$(go version 2>/dev/null | awk '{ print $3 }')" = "go$go_pin" ]
assert "its files are root's as well" [ "$(stat -c %U:%G /opt/go/bin/go)" = root:root ]
go_on_a_login_path() {
  env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin sh -c 'command -v go && command -v gofmt' | paste -sd' ' -
}
assert "and any login finds go and gofmt, in /usr/local/bin" \
  [ "$(go_on_a_login_path)" = "/usr/local/bin/go /usr/local/bin/gofmt" ]
assert "go builds and runs a program" [ "$(cd "$HOME/loose/go" && go run main.go 2>/dev/null)" = built ]

# Rust is rustup's, in the home of whoever ran bootstrap.sh: the rustup it
# names, the stable toolchain, and the four components the Mac has besides.
# Not rust-docs, which the default profile would have brought.
rustup_pin="$(sed -n 's/^  local rustup_version=\([0-9.]*\) .*/\1/p' "$repo/bootstrap.sh")"
cargo_bin="$HOME/.cargo/bin"
assert "rustup is the release bootstrap.sh names ($rustup_pin)" \
  [ "$("$cargo_bin/rustup" --version 2>/dev/null | awk 'NR == 1 { print $2 }')" = "$rustup_pin" ]
assert "it installed a toolchain: rustc and cargo run" \
  quietly sh -c "'$cargo_bin/rustc' --version && '$cargo_bin/cargo' --version"
assert "which is $me's own, in ~/.rustup" [ "$(stat -c %U "$HOME/.rustup/toolchains" 2>/dev/null)" = "$me" ]
rust_parts=" $("$cargo_bin/rustup" component list --installed 2>/dev/null | paste -sd' ' -) "
echo "    rustup has$rust_parts"
for component in clippy rustfmt rust-analyzer rust-src; do
  assert "the toolchain has $component" contains "$rust_parts" " $component"
done
refute "and not rust-docs" contains "$rust_parts" " rust-docs"
# cargo links with a C compiler, and the gcc installed for the parsers is it.
assert "cargo builds and runs a crate" \
  [ "$(cd "$HOME/loose/crate" && "$cargo_bin/cargo" run -q 2>/dev/null)" = built ]

# What lsp.lua asks Mason for on this machine, and whether Mason has each:
# asked of mason-lspconfig, which is handed the list, and of Mason's registry.
# gopls now, which Mason builds with the go above. Not clangd, of which Mason
# has no build for Linux on arm64, and not gopls where there is no go to
# build it with: Mason reports a failed install at a prompt, every time nvim
# starts.
mason_state='lua require("lazy").load({ plugins = { "nvim-lspconfig" } }) local reg = require("mason-registry") local of = require("mason-lspconfig").get_mappings().lspconfig_to_package local asked, absent = {}, {} for _, s in ipairs(require("mason-lspconfig.settings").current.ensure_installed) do asked[#asked + 1] = s if not (of[s] and reg.is_installed(of[s])) then absent[#absent + 1] = s end end io.stdout:write("ASKED=," .. table.concat(asked, ",") .. ",\nABSENT=[" .. table.concat(absent, ",") .. "]\n")'
out="$(nvh -c "$mason_state" -c 'qa!')"
asked="$(printf '%s\n' "$out" | sed -n 's/^ASKED=//p')"
echo "    lsp.lua asks Mason for ${asked:-nothing it could be read from}"
assert "lsp.lua asks Mason for language servers here" contains "$asked" ",ts_ls,"
assert "gopls among them, there being a go" contains "$asked" ",gopls,"
assert "and Mason has every one of them" contains "$out" "ABSENT=[]"
refute "it is not asked for clangd" contains "$asked" ",clangd,"
# The same question on a PATH with no go in it: nvim by its own path, and
# /usr/local/bin, where go is, left out.
out="$(PATH=/usr/sbin:/usr/bin:/sbin:/bin timeout 120 /opt/nvim/bin/nvim --headless -c "$mason_state" -c 'qa!' 2>&1)"
asked="$(printf '%s\n' "$out" | sed -n 's/^ASKED=//p')"
assert "where no go is on PATH it is still asked for the rest" contains "$asked" ",ts_ls,"
refute "and not for gopls" contains "$asked" ",gopls,"
refute "nor, still, for clangd" contains "$asked" ",clangd,"

# Installed is not working. Each server is asked for something only a running
# one can give, by the probe the Mac's suite uses for the web ones and by
# tests/helpers/diagnostics-probe.lua for the rest. Longer than nvh allows:
# each probe has a watchdog of its own.
lsp_probe() { # $1 = a file in tests/helpers
  timeout 660 nvim --headless -c "luafile $repo/tests/helpers/$1" 2>&1
}
out="$(lsp_probe web-lsp-probe.lua)"
contains "$out" "WEB_PROBE_DONE=true" || printf '%s\n' "$out" | cut -c1-300 | sed 's/^/    /'
assert "ts_ls attaches to a .js file" contains "$out" "WEB_JS_ATTACHED=true"
assert "...and finds the definition in the module it imports" contains "$out" "WEB_JS_DEFINITION=true"
assert "cssls attaches to a .css file" contains "$out" "WEB_CSS_ATTACHED=true"
assert "...and flags a misspelt property" contains "$out" "WEB_CSS_FLAGS_UNKNOWN_PROPERTY=true"
assert "html attaches to a .html file" contains "$out" "WEB_HTML_ATTACHED=true"
assert "...and completes an element name" contains "$out" "WEB_HTML_COMPLETES_ELEMENT=true"
assert "emmet_language_server attaches to a .html file" contains "$out" "WEB_EMMET_ATTACHED=true"
assert "...and offers ul>li.item*3 expanded, as a completion" contains "$out" "WEB_EMMET_EXPANDS=true"
out="$(lsp_probe diagnostics-probe.lua)"
contains "$out" "DIAG_PROBE_DONE=true" || printf '%s\n' "$out" | cut -c1-300 | sed 's/^/    /'
# A server that reported only once it was asked again, which passes, and
# what one that never reported had to show instead.
printf '%s\n' "$out" | grep -E '_ASKED_AGAIN=[1-9]|_SAW=' | cut -c1-300 | sed 's/^/    /'
assert "jsonls attaches to a .json file" contains "$out" "DIAG_JSON_ATTACHED=true"
assert "...and flags a trailing comma" contains "$out" "DIAG_JSON_FOUND=true"
assert "yamlls attaches to a .yaml file" contains "$out" "DIAG_YAML_ATTACHED=true"
assert "...and flags a list that is never closed" contains "$out" "DIAG_YAML_FOUND=true"
assert "bashls attaches to a .sh file" contains "$out" "DIAG_SH_ATTACHED=true"
assert "...and reports shellcheck's finding on an unquoted \$1" contains "$out" "DIAG_SH_FOUND=true"
assert "lua_ls attaches to a .lua file" contains "$out" "DIAG_LUA_ATTACHED=true"
assert "...and flags a global nothing defines" contains "$out" "DIAG_LUA_FOUND=true"
assert "pyright attaches to a .py file" contains "$out" "DIAG_PY_ATTACHED=true"
assert "...and flags a name nothing defines" contains "$out" "DIAG_PY_FOUND=true"
assert "clangd, which is apt's, attaches to a .c file" contains "$out" "DIAG_C_ATTACHED=true"
assert "...and flags an identifier nothing declares" contains "$out" "DIAG_C_FOUND=true"
assert "gopls, which Mason built here, attaches to a .go file" contains "$out" "DIAG_GO_ATTACHED=true"
assert "...and flags a function nothing defines" contains "$out" "DIAG_GO_FOUND=true"
assert "rust-analyzer, which is rustup's, attaches to a .rs file in a crate" contains "$out" "DIAG_RUST_ATTACHED=true"
assert "...and flags a string given to an i32" contains "$out" "DIAG_RUST_FOUND=true"
assert "and through all of that nvim said nothing" contains "$out" "DIAG_MESSAGES=[]"

# conform.lua names a formatter for each language, and where one is missing
# it has the language server format instead, which does not lay a file out
# the same way. So every formatter it names has to be here. Asked of conform
# itself: a formatter added to conform.lua for the Mac and not to
# bootstrap.sh's Linux half would be a name in this list.
out="$(nvh "$TEST_TMP/compose.yaml" \
  -c 'lua local c = require("conform") local seen, miss = {}, {} for _, list in pairs(c.formatters_by_ft) do for _, name in ipairs(list) do if not seen[name] then seen[name] = true if not c.get_formatter_info(name).available then miss[#miss + 1] = name end end end end table.sort(miss) io.stdout:write("UNAVAILABLE=[" .. table.concat(miss, ",") .. "]\n")' \
  -c 'qa!')"
[ "$out" = "UNAVAILABLE=[]" ] || printf '%s\n' "$out" | sed 's/^/    /'
assert "every formatter conform.lua names is here" [ "$out" = "UNAVAILABLE=[]" ]

# And a save, in a folder under ~, comes out as the Mac would leave it. Each
# text is one only that formatter, told what the home package tells it, makes:
#   js   prettier's layout, at ~/.prettierrc's four spaces and not its own two.
#        ts_ls, formatting in its place, leaves the function on one line.
#   lua  stylua's double quotes, at ~/.stylua.toml's four spaces and not its
#        own tab. lua_ls, in its place, leaves the quotes as they were.
#   sh   shfmt with conform.lua's flags: two spaces, case arms indented.
#   py   black's double quotes and spacing. Nothing else formats Python.
#   c    ~/.clang-format's four spaces and not LLVM's two.
#   go   goimports, which adds the import the file needs. gopls, in its
#        place, formats as gofmt does and leaves the imports alone.
#   rs   rustfmt's layout.
saves_as() { # $1 = extension, $2 = what is written, $3 = what a save has to leave
  local f="$HOME/loose/save.$1"
  printf '%s' "$2" >"$f"
  nvh "$f" -c 'lua vim.wait(1500)' -c 'silent write' -c 'qa!' >/dev/null
  [ "$(cat "$f")" = "$(printf '%s' "$3")" ] && return 0
  sed 's/^/      got | /' "$f"
  return 1
}
assert "a .js file is saved as prettier and ~/.prettierrc format it" saves_as js \
  'function f(){return {a:1}}
' 'function f() {
    return { a: 1 };
}
'
assert "a .lua file as stylua and ~/.stylua.toml do" saves_as lua \
  "local function f()
return 'a'
end
" 'local function f()
    return "a"
end
'
assert "a .sh file as shfmt does, with conform.lua's flags" saves_as sh \
  'if true; then
        echo hi
fi
case x in
a) echo a ;;
esac
' 'if true; then
  echo hi
fi
case x in
  a) echo a ;;
esac
'
assert "a .py file as black does" saves_as py \
  "x = {  'a':1 }
" 'x = {"a": 1}
'
assert "a .c file as ~/.clang-format has it" saves_as c \
  'int main(void){if(1){return 0;}return 1;}
' 'int main(void) {
    if (1) {
        return 0;
    }
    return 1;
}
'
assert "a .go file as goimports does, with the import it needed" saves_as go \
  'package main

func main() {
fmt.Println("hi")
}
' 'package main

import "fmt"

func main() {
	fmt.Println("hi")
}
'
assert "a .rs file as rustfmt lays it out" saves_as rs \
  'fn main(){let x=1;println!("{}",x);}
' 'fn main() {
    let x = 1;
    println!("{}", x);
}
'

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
# Mason writes a receipt into each package it installs, so their times say
# whether anything was installed again.
receipts() { find "$mason_packages" -maxdepth 2 -name mason-receipt.json -printf '%p %T@\n' | sort; }
before="$(links)"
installed="$(receipts)"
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
refute "nor Node" grep -q 'Installing Node' "$log.2"
refute "nor Go" grep -q 'Installing Go' "$log.2"
refute "nor Rust, nor any part of it" grep -qE 'Installing Rust|Adding to Rust' "$log.2"
assert "Mason had packages to install the first time" [ -n "$installed" ]
assert "and installs none of them again" [ "$installed" = "$(receipts)" ]
refute "and it warns about nothing" grep -q '^WARN:' "$log.2"

echo
echo "== where a download could not be made =="
# Last, because it changes the machine. bootstrap.sh is run with a curl that
# fails, which is a server that could not reach the site a release comes
# from. Each time the run has to end in an error that names what is missing,
# having set up the rest, and nvim has to open a file without what is missing
# and without a word. Then a run with the network back, which is the retry
# the error promises.
mkdir "$TEST_TMP/no-network"
printf '#!/bin/sh\nexit 6\n' >"$TEST_TMP/no-network/curl"
chmod +x "$TEST_TMP/no-network/curl"

# First Go and Rust, as a first run that could reach neither leaves a server:
# no go, so no gopls and no goimports from Mason either, and no ~/.cargo.
# Both servers are still in lsp.lua's enable list, each with a plain command
# for its cmd, and what is asked is that Neovim leaves a server whose command
# is not there unstarted and says nothing.
as_root mv /opt/go /opt/go.away
mv "$HOME/.cargo" "$HOME/.cargo.away"
mv "$HOME/.rustup" "$HOME/.rustup.away"
rm -rf "$mason_packages/gopls" "$mason_packages/goimports" "$mason_bin/gopls" "$mason_bin/goimports"

# A server that has a go or a Rust of its own keeps it and is given no other.
# Asked now, with bootstrap.sh's own gone and something else of that name
# first on PATH. With the network there, so that a download would succeed
# and show.
mkdir "$TEST_TMP/own"
printf '#!/bin/sh\n' >"$TEST_TMP/own/go"
printf '#!/bin/sh\n' >"$TEST_TMP/own/cargo"
chmod +x "$TEST_TMP/own/go" "$TEST_TMP/own/cargo"
said="$(PATH="$TEST_TMP/own:$PATH" boot install_go_linux 2>&1)"
assert "where there is a go already, bootstrap.sh says it is leaving that one" \
  contains "$said" "a go of its own, $TEST_TMP/own/go"
refute "and installs none in /opt/go" exists /opt/go
said="$(PATH="$TEST_TMP/own:$PATH" boot install_rust_linux 2>&1)"
assert "where there is a cargo already, it says the same of Rust" \
  contains "$said" "a Rust of its own, $TEST_TMP/own/cargo"
refute "and makes no ~/.cargo" exists "$HOME/.cargo"

PATH="$TEST_TMP/no-network:$PATH" "$repo/bootstrap.sh" >"$log.3" 2>&1
rc=$?
assert "with no Go and no Rust to download, bootstrap.sh ends in an error" [ "$rc" -ne 0 ]
assert "having said that Go could not be downloaded" grep -q '^WARN: Could not download go[0-9]' "$log.3"
assert "nor rustup" grep -q '^WARN: Could not download .*rustup-init' "$log.3"
grep '^ERROR:' "$log.3" | sed 's/^/    /'
assert "and that those two are what is missing, and nothing else" \
  grep -q '^ERROR: zsh, tmux, git and Neovim are set up, and not Go, nor Rust:' "$log.3"
probe="$(in_pane "$HOME/loose/go/main.go")"
assert "a Go file then opens with nothing said and no language server" \
  contains "$probe" "messages=[] highlighter=true clients=[]"
probe="$(in_pane "$HOME/loose/crate/src/main.rs")"
assert "and so does a Rust file" contains "$probe" "messages=[] highlighter=true clients=[]"

# Then Node as well: nvim has to start without language servers at all, which
# is what lsp.lua's cond is for.
as_root mv /opt/nvim-node /opt/nvim-node.away
PATH="$TEST_TMP/no-network:$PATH" "$repo/bootstrap.sh" >"$log.4" 2>&1
rc=$?
assert "with no Node either, it ends in an error again" [ "$rc" -ne 0 ]
assert "having said that Node could not be downloaded" grep -q '^WARN: Could not download node-' "$log.4"
grep '^ERROR:' "$log.4" | sed 's/^/    /'
assert "and that the language servers are missing with the other two" \
  grep -q "^ERROR: .*not all of Neovim's language servers and formatters, nor Go, nor Rust:" "$log.4"
out="$(nvh "$TEST_TMP/compose.yaml" -c "$lsp_state" -c 'qa!')"
[ "$out" = "LSP=out" ] || printf '%s\n' "$out" | sed 's/^/    /'
assert "nvim then opens a YAML file without the language-server plugin, and says nothing" [ "$out" = "LSP=out" ]

"$repo/bootstrap.sh" >"$log.5" 2>&1
rc=$?
[ "$rc" -eq 0 ] || tail -n 40 "$log.5"
assert "run again with the network back, it exits 0" [ "$rc" -eq 0 ]
out="$(nvh "$TEST_TMP/compose.yaml" -c "$lsp_state" -c 'qa!')"
assert "and the language-server plugin is back" [ "$out" = "LSP=loaded" ]
assert "Go is back, at the release bootstrap.sh names" \
  [ "$(go version 2>/dev/null | awk '{ print $3 }')" = "go$go_pin" ]
rust_parts=" $("$cargo_bin/rustup" component list --installed 2>/dev/null | paste -sd' ' -) "
assert "Rust is back, with rust-analyzer" contains "$rust_parts" " rust-analyzer"
out="$(nvh -c "$mason_state" -c 'qa!')"
assert "and Mason is asked for gopls again" contains "$(printf '%s\n' "$out" | sed -n 's/^ASKED=//p')" ",gopls,"
assert "and has it, with everything else it is asked for" contains "$out" "ABSENT=[]"
cmp -s "$lock" "$lock_before" || diff "$lock_before" "$lock" | head -n 12 | sed 's/^/    /'
assert "lazy-lock.json is as it was through that too" cmp -s "$lock" "$lock_before"

finish

#!/usr/bin/env bash
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export HOMEBREW_NO_ANALYTICS=1

log() { printf "\n==> %s\n" "$*"; }
warn() { printf "\nWARN: %s\n" "$*" >&2; }
die() {
  printf "\nERROR: %s\n" "$*" >&2
  exit 1
}

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing command: $1"; }

is_macos() { [[ "${OSTYPE:-}" == darwin* ]]; }

install_homebrew_macos() {
  if command -v brew >/dev/null 2>&1; then
    log "Homebrew already installed"
    return
  fi

  log "Installing Homebrew"
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

  # Ensure brew is on PATH for this script run (Apple Silicon default)
  local brew_path=""
  if [[ -x /opt/homebrew/bin/brew ]]; then
    brew_path="/opt/homebrew/bin/brew"
  elif [[ -x /usr/local/bin/brew ]]; then
    brew_path="/usr/local/bin/brew"
  else
    die "brew installed but not found in expected locations"
  fi

  # For the rest of this run only. Nothing is written to ~/.zprofile any more:
  # .zshrc sets Homebrew's environment itself in every interactive shell, and
  # tmux.conf sets PATH for run-shell. The eval this appended there ran brew
  # again in every login shell, and every tmux pane is one; its whole-line
  # check also missed an eval already there inside an if, and appended another.
  eval "$("$brew_path" shellenv)" || die "Failed to initialize Homebrew environment"
}

brew_install_pkgs() {
  local pkgs=(
    git
    git-lfs
    stow
    neovim
    # nvim-treesitter's main branch builds every parser with this CLI. The
    # tree-sitter formula is now the library alone, without the command.
    tree-sitter-cli
    tmux
    ripgrep
    fd
    node
    go
    docker
    starship
    fzf
    zsh-autosuggestions
    zsh-syntax-highlighting
    prettier
    stylua
    black
    shfmt
    shellcheck
    clang-format
  )

  log "Updating Homebrew"
  brew update

  log "Installing packages: ${pkgs[*]}"
  brew install "${pkgs[@]}"

  # WezTerm is a cask (GUI)
  log "Installing WezTerm (cask)"
  brew install --cask wezterm || warn "WezTerm cask install failed (rerun later)"

  # wezterm.lua asks for "JetBrainsMono Nerd Font" and starship/lualine are full
  # of glyphs. Without the font both fall back to Menlo and every icon renders
  # as tofu — which looks like a config bug rather than a missing font.
  log "Installing JetBrainsMono Nerd Font (cask)"
  brew install --cask font-jetbrains-mono-nerd-font || warn "Nerd Font install failed (rerun later)"
}

install_go_tools() {
  # conform.lua formats Go with goimports: gofmt, plus adding and removing
  # imports on save. It is no Homebrew formula; go install builds it into
  # GOBIN, or GOPATH/bin (~/go/bin by default), which .zshrc puts on PATH. So
  # this runs after brew_install_pkgs, which installs go. Warn rather than die:
  # without it format-on-save falls back to gopls, which leaves imports alone.
  if ! command -v go >/dev/null 2>&1; then
    warn "go is not installed, so neither is goimports (later: go install golang.org/x/tools/cmd/goimports@latest)"
    return 0
  fi
  log "Installing goimports (go install)"
  go install golang.org/x/tools/cmd/goimports@latest ||
    warn "Could not install goimports (later: go install golang.org/x/tools/cmd/goimports@latest)"
}

install_rust() {
  # Rust is rustup-managed (lsp.lua uses the rustup-provided rust-analyzer),
  # so install via rustup rather than brew. Guarded: no-op if already present.
  if command -v rustup >/dev/null 2>&1 || command -v cargo >/dev/null 2>&1; then
    log "Rust toolchain already present"
  else
    log "Installing Rust via rustup"
    curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs | sh -s -- -y --no-modify-path
    # shellcheck disable=SC1091
    [ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"
  fi

  # lsp.lua runs rust-analyzer from $CARGO_HOME/bin (~/.cargo/bin) by path,
  # not from PATH, where nvim finds Mason's first: this is the one it runs.
  if command -v rustup >/dev/null 2>&1; then
    log "Ensuring rust-analyzer component"
    rustup component add rust-analyzer >/dev/null 2>&1 ||
      warn "Could not add rust-analyzer (add later: rustup component add rust-analyzer)"
  fi
}

stow_packages() {
  log "Stowing dotfiles packages"
  cd "$DOTFILES_DIR"

  local packages=(nvim wezterm tmux zsh home starship)
  if [[ -d "$DOTFILES_DIR/gitconfig" ]]; then
    packages+=(gitconfig)
  elif [[ -d "$DOTFILES_DIR/git" ]]; then
    packages+=(git)
  else
    warn "No git/gitconfig package directory found; skipping git config stow"
  fi

  # Create the target directories BEFORE stowing. Stow folds a directory into a
  # single symlink when the target does not exist and exactly one package
  # supplies it. Only the tmux package supplies .local/, so on a fresh machine
  # ~/.local would become a symlink to ~/dotfiles/tmux/.local — and then nvim
  # would write its plugins, treesitter parsers and Mason binaries, and
  # tmux-resurrect its session saves, inside this git repo. `make unstow` would
  # then remove that symlink and strand the lot.
  #
  # (.config is supplied by five packages so stow already unfolds it, but make
  # it explicit rather than depend on that staying true.)
  #
  # Note: --no-folding would also prevent this, but it is the wrong cure — it
  # expands ~/.config/nvim into one symlink per file, so a newly added lua file
  # would not appear until the next restow.
  mkdir -p "$HOME/.local/bin" "$HOME/.config"

  # Dry run first
  log "Stow dry-run (no changes)"
  stow -n -t "$HOME" "${packages[@]}"

  log "Stow apply (restow to clean dead symlinks)"
  stow -R -t "$HOME" "${packages[@]}"
}

install_tmux_plugins() {
  # tmux.conf clones tpm on its first start, but tpm installs nothing by
  # itself: until someone presses prefix I, resurrect, continuum and the
  # navigator are absent, so prefix s runs a save.sh that is not there and
  # nothing is ever saved. So every `set -g @plugin` line in tmux.conf is
  # cloned here, read from the file itself so the list cannot drift from it,
  # into the directory tpm would use: the repo's basename. Plain git rather
  # than tpm's bin/install_plugins, which starts a tmux server on the default
  # socket to read one environment variable. CI runs this too.
  #
  # Already there is skipped, and a failed clone only warns: the network is the
  # likeliest thing to fail on a fresh machine, and prefix I can finish the job.
  local conf="$DOTFILES_DIR/tmux/.config/tmux/tmux.conf"
  local dir="$HOME/.config/tmux/plugins"
  local plugins p
  plugins="$(sed -n "s/^[[:space:]]*set -g @plugin '\([^']*\)'.*/\1/p" "$conf")"
  if [[ -z "$plugins" ]]; then
    warn "Read no @plugin lines out of $conf; no tmux plugins installed (prefix I in tmux later)"
    return 0
  fi
  mkdir -p "$dir"
  for p in $plugins; do
    [[ -d "$dir/${p##*/}" ]] && continue
    log "Installing tmux plugin $p"
    git clone -q --depth 1 "https://github.com/$p" "$dir/${p##*/}" ||
      warn "Could not clone $p (press prefix I in tmux later)"
  done
}

install_hooks() {
  # Local to this repo, not global: core.hooksPath in the stowed git config
  # would apply to every repo on this machine, none of which have a check.sh.
  log "Installing git hooks (check on commit, test-fast on push)"
  git -C "$DOTFILES_DIR" config core.hooksPath .githooks ||
    warn "Could not set core.hooksPath (run 'make hooks' later)"
}

# A fresh cloud server hands you root, or a user with sudo. Root needs nothing
# in front of a command, and a stock Debian image has no sudo for it to use.
as_root() {
  if [[ $EUID -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

# The sha256 of every release file the Linux half may fetch: the digest its
# project lists for it, and the one each file had when it was downloaded and
# run. A new release means a new line here. A file with no line is refused,
# not fetched unchecked, and so is one whose contents have changed.
release_sha256() { # $1 = project-version/file
  case "$1" in
    neovim-0.12.6/nvim-linux-x86_64.tar.gz) echo 474430d53e6264f6d6dd18db42d6dc9df3a1b56ca9e88a325bbf860e1a811d87 ;;
    neovim-0.12.6/nvim-linux-arm64.tar.gz) echo 8f1f64a0bdb97247034038c3823c6cbad5bdf9ecd5751b85494b71c3ee04c815 ;;
    tree-sitter-0.27.2/tree-sitter-linux-x64.gz) echo 7ed56d152c52437397b9fcaa43cf341f49933cecc1ca291843f0d347c6e2cb3a ;;
    tree-sitter-0.27.2/tree-sitter-linux-arm64.gz) echo 34fcc5c4fa7bdd2058a2a45a03b6eb9a49b03a93b6d52ec750f99b1516d98d33 ;;
    tree-sitter-0.25.10/tree-sitter-linux-x64.gz) echo 8283ddba69253c698f6e987ba0e2f9285e079c8db4d36ebe1394b5bb3a0ebdfd ;;
    tree-sitter-0.25.10/tree-sitter-linux-arm64.gz) echo 07fbff8ae0eeb0d3e496e14fc1a30dcc730cc2c97d70e601e5357f2e51958af5 ;;
    node-26.13.1/node-v26.13.1-linux-x64.tar.gz) echo 518674de2b621728a5e4486f5fb3b7d2900bb3cc4aa97969edaa463db99f9778 ;;
    node-26.13.1/node-v26.13.1-linux-arm64.tar.gz) echo 80a330b35415382878df18d41afbd106ea89bfb3be0087d6608e289a14c5cc7d ;;
    go-1.27.4/go1.27.4.linux-amd64.tar.gz) echo 7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840 ;;
    go-1.27.4/go1.27.4.linux-arm64.tar.gz) echo 3392582988a273a87ab5043ee1b2c9c17a2c3c00580bf9326c47a2e0aaaeac92 ;;
    rustup-1.29.3/x86_64-unknown-linux-gnu/rustup-init) echo b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55 ;;
    rustup-1.29.3/aarch64-unknown-linux-gnu/rustup-init) echo 9f608c142e0e38a78957d0661ba1dfaf0b6fb37184cfaa4b9a0aa57af6184282 ;;
    *) return 1 ;;
  esac
}

sha256_is() { # $1 = file, $2 = the sha256 it should have
  printf '%s  %s\n' "$2" "$1" | sha256sum -c --status -
}

# One file of a project's release, checked against release_sha256 before
# anything uses it. A file that does not match is deleted, so nothing
# unchecked is left where a later step could run it. From the project's GitHub
# release page, except Node, Go and rustup, which publish their builds on
# their own sites.
fetch_release() { # $1 = owner/project, $2 = version, $3 = file, $4 = where to put it
  local sum url
  if ! sum="$(release_sha256 "${1##*/}-$2/$3")"; then
    warn "bootstrap.sh records no sha256 for $3 of ${1##*/} $2, so it was not downloaded"
    return 1
  fi
  case "$1" in
    nodejs/node) url="https://nodejs.org/dist/v$2/$3" ;;
    golang/go) url="https://go.dev/dl/$3" ;;
    rust-lang/rustup) url="https://static.rust-lang.org/rustup/archive/$2/$3" ;;
    *) url="https://github.com/$1/releases/download/v$2/$3" ;;
  esac
  if ! curl --proto '=https' --tlsv1.2 -fsSL -o "$4" "$url"; then
    warn "Could not download $3 of ${1##*/} $2"
    return 1
  fi
  if ! sha256_is "$4" "$sum"; then
    rm -f "$4"
    warn "$3 of ${1##*/} $2 is not the file bootstrap.sh expects (its sha256 differs), so it was deleted"
    return 1
  fi
}

install_neovim_linux() {
  # The two things here that apt cannot supply. nvim-treesitter's main branch,
  # which treesitter.lua uses, needs Neovim 0.12 and a tree-sitter CLI of
  # 0.26.1 or later to build each parser with; the newest that any release
  # this runs on packages are 0.11 and 0.25, both Ubuntu 26.04's. So both come
  # from their own projects' release pages, at a version written here and
  # checked by fetch_release: Neovim unpacked whole into /opt/nvim, the CLI a
  # single file, each with its command in /usr/local/bin. Already there at
  # that version is left alone.
  #
  # Returns 1 when either could not be installed; install_linux carries on
  # without them, and says so at the end.
  local nvim_version=0.12.6 ts_version nvim_arch ts_arch glibc tmp
  case "$(uname -m)" in
    x86_64) nvim_arch=x86_64 ts_arch=x64 ;;
    aarch64) nvim_arch=arm64 ts_arch=arm64 ;;
    *)
      warn "Neovim publishes no Linux build for $(uname -m)"
      return 1
      ;;
  esac

  # The CLI's builds from 0.26.1 on need glibc 2.39, and Debian 12 has 2.36:
  # there the newest one does not start. 0.25.10 is the last that does.
  # It is older than nvim-treesitter asks for, and it builds every parser
  # treesitter.lua lists all the same; tests/linux-server.sh does that with it
  # on Debian 12 and checks they load. A parser for some other language,
  # built the first time a file of it is opened, has not been tried with it.
  # sort -C -V succeeds when the two are in version order, 2.39 first.
  glibc="$(getconf GNU_LIBC_VERSION | awk '{ print $2 }')"
  if printf '%s\n' 2.39 "$glibc" | sort -C -V; then
    ts_version=0.27.2
  else
    ts_version=0.25.10
  fi

  tmp="$(mktemp -d)" || return 1

  # --no-same-owner, or root unpacks every file as the uid that built the
  # release, which on this machine is nobody or, worse, somebody.
  if [[ "$(/opt/nvim/bin/nvim --version 2>/dev/null | awk 'NR == 1 { print $2 }')" != "v$nvim_version" ]]; then
    log "Installing Neovim $nvim_version"
    if ! {
      fetch_release neovim/neovim "$nvim_version" "nvim-linux-$nvim_arch.tar.gz" "$tmp/nvim.tar.gz" &&
        as_root rm -rf /opt/nvim &&
        as_root install -d -m 755 /opt/nvim &&
        as_root tar -xzf "$tmp/nvim.tar.gz" -C /opt/nvim --strip-components=1 --no-same-owner &&
        as_root ln -sf /opt/nvim/bin/nvim /usr/local/bin/nvim
    }; then
      rm -rf "$tmp"
      return 1
    fi
  fi

  if [[ "$(/usr/local/bin/tree-sitter --version 2>/dev/null | awk '{ print $2 }')" != "$ts_version" ]]; then
    log "Installing the tree-sitter CLI $ts_version"
    if ! {
      fetch_release tree-sitter/tree-sitter "$ts_version" "tree-sitter-linux-$ts_arch.gz" "$tmp/tree-sitter.gz" &&
        gunzip "$tmp/tree-sitter.gz" &&
        as_root install -m 755 "$tmp/tree-sitter" /usr/local/bin/tree-sitter
    }; then
      rm -rf "$tmp"
      return 1
    fi
  fi

  rm -rf "$tmp"
}

prime_neovim_linux() {
  # The first start of nvim clones every plugin and builds every parser, and
  # on the Mac that is what happens, in front of whoever started it. Here it
  # is done now, so the first nvim on the server opens a file instead of
  # spending a minute on that: the same headless restore CI primes its runner
  # with, which installs each plugin at the commit lazy-lock.json pins. The
  # parsers are built by nvim-treesitter's build step in treesitter.lua, with
  # the CLI and compiler installed above.
  #
  # Then what it left, because nvim exits 0 whatever happened: a download that
  # died halfway is a line in its output and a parser that is not there. The
  # parsers are what is looked for, read off treesitter.lua's own list so the
  # two cannot drift. Each is a source archive fetched from GitHub and then
  # compiled, so they are what a connection that drops leaves short. A restore
  # does not run the build again for a plugin already at its commit, so
  # missing parsers get one more build, which is also how a second run of this
  # script finishes what the first could not. Whatever is missing after that
  # is only warned about, because nvim builds a missing parser when it opens a
  # file. A plugin that failed to clone is not looked for at all: nvim
  # installs it when it next starts, in plain view.
  #
  # timeout and no stdin: lazy.lua asks for a key when it cannot clone lazy
  # itself, and nothing here could press one.
  local data="${XDG_DATA_HOME:-$HOME/.local/share}/nvim"
  local out parsers name missing
  out="$(mktemp)"
  parsers="$(sed -n '/^local parsers = {$/,/^}$/p' "$DOTFILES_DIR/nvim/.config/nvim/lua/rich/plugins/treesitter.lua" |
    grep -vE '^[[:space:]]*--' | grep -oE '"[a-z_]+"' | tr -d '"' || true)"
  missing_parsers() {
    for name in $parsers; do
      [[ -e "$data/site/parser/$name.so" ]] || printf '%s ' "$name"
    done
  }

  log "Installing Neovim's plugins and building its parsers"
  timeout 900 nvim --headless "+Lazy! restore" +qa </dev/null >"$out" 2>&1 || true
  if [[ -n "$(missing_parsers)" ]]; then
    timeout 900 nvim --headless "+Lazy! build nvim-treesitter" +qa </dev/null >>"$out" 2>&1 || true
  fi

  missing="$(missing_parsers)"
  if [[ -z "$parsers" ]]; then
    warn "Read no parsers out of treesitter.lua, so whether nvim built them was not checked"
  elif [[ -n "$missing" ]]; then
    warn "Neovim did not build these parsers: ${missing% }. It builds what is missing when it opens a file. What it said is in $out"
  else
    rm -f "$out"
  fi
}

install_node_linux() {
  # A Node for Neovim's language servers, most of which are npm packages that
  # run on it, as prettier is. Not apt's: that is Node 18 on Debian 12 and
  # Ubuntu 24.04 and Node 20 on Debian 13, both past the date Node's own
  # project supports them to, and apt's nodejs and npm came to 756 MB on
  # Debian 13. So the release named here, from nodejs.org, checked by
  # fetch_release like Neovim.
  #
  # Unpacked into /opt/nvim-node and linked nowhere. A node in /usr/local/bin
  # would come before apt's on the PATH of every service and shell on the
  # machine, and a site that runs on this server's own node would be on this
  # one after its next restart, for the sake of an editor. lsp.lua puts
  # /opt/nvim-node/bin last on nvim's PATH instead, so it is only what nvim
  # falls back to. The directory is named for whose it is, because this
  # replaces whatever is in it: a Node someone put in /opt/node is not
  # touched. Already there at that version is left alone.
  #
  # Returns 1 when it could not be installed; install_linux carries on, and
  # lsp.lua leaves the language servers out of an nvim that finds no npm.
  local node_version=26.13.1 arch tmp
  case "$(uname -m)" in
    x86_64) arch=x64 ;;
    aarch64) arch=arm64 ;;
    *)
      warn "bootstrap.sh names no Node build for $(uname -m)"
      return 1
      ;;
  esac
  [[ "$(/opt/nvim-node/bin/node --version 2>/dev/null)" != "v$node_version" ]] || return 0

  log "Installing Node $node_version for Neovim's language servers"
  tmp="$(mktemp -d)" || return 1
  if ! {
    fetch_release nodejs/node "$node_version" "node-v$node_version-linux-$arch.tar.gz" "$tmp/node.tar.gz" &&
      as_root rm -rf /opt/nvim-node &&
      as_root install -d -m 755 /opt/nvim-node &&
      as_root tar -xzf "$tmp/node.tar.gz" -C /opt/nvim-node --strip-components=1 --no-same-owner
  }; then
    rm -rf "$tmp"
    return 1
  fi
  rm -rf "$tmp"
}

install_go_linux() {
  # Go: what Mason builds gopls and goimports with, what gopls runs to load a
  # package, and the toolchain of whoever writes Go on the server. Not apt's,
  # which is the Go each release froze: 1.19 on Debian 12, 1.22 on Ubuntu
  # 24.04, and 1.24 on Debian 13, where building gopls first had it download a
  # newer Go than itself. So the release named here, from go.dev, checked by
  # fetch_release like Neovim and Node.
  #
  # Unpacked whole into /opt/go, with go and gofmt linked into /usr/local/bin,
  # as nvim is, so every shell finds them and so does an nvim however it was
  # started. Node is kept off that PATH because a site may run on the server's
  # own node; nothing runs on a go that was not there, and a server that has
  # a go of its own, apt's or anyone's, keeps it and is given no other: this
  # says so and returns. Already there at that version is left alone.
  #
  # Returns 1 when it could not be installed; install_linux carries on, and
  # lsp.lua does not ask Mason for gopls where there is no go.
  local go_version=1.27.4 arch tmp own
  case "$(uname -m)" in
    x86_64) arch=amd64 ;;
    aarch64) arch=arm64 ;;
    *)
      warn "bootstrap.sh names no Go build for $(uname -m)"
      return 1
      ;;
  esac
  [[ "$(/opt/go/bin/go version 2>/dev/null | awk '{ print $3 }')" != "go$go_version" ]] || return 0
  own="$(command -v go || true)"
  if [[ -n "$own" && "$(readlink -f "$own")" != /opt/go/bin/go ]]; then
    log "This server has a go of its own, $own, which is left as it is"
    return 0
  fi

  log "Installing Go $go_version"
  tmp="$(mktemp -d)" || return 1
  if ! {
    fetch_release golang/go "$go_version" "go$go_version.linux-$arch.tar.gz" "$tmp/go.tar.gz" &&
      as_root rm -rf /opt/go &&
      as_root install -d -m 755 /opt/go &&
      as_root tar -xzf "$tmp/go.tar.gz" -C /opt/go --strip-components=1 --no-same-owner &&
      as_root ln -sf /opt/go/bin/go /usr/local/bin/go &&
      as_root ln -sf /opt/go/bin/gofmt /usr/local/bin/gofmt
  }; then
    rm -rf "$tmp"
    return 1
  fi
  rm -rf "$tmp"
}

install_rust_linux() {
  # Rust, rustup's, as the Mac's install_rust has it: in ~/.cargo and
  # ~/.rustup of whoever runs this. lsp.lua runs rust-analyzer from
  # ~/.cargo/bin by path, and .zshrc sources ~/.cargo/env, which puts cargo
  # and rustfmt on a login's PATH. A server that already has a rustup or a
  # cargo keeps it.
  #
  # rustup-init is fetched as a release file with its sha256 here. The Mac's
  # half pipes https://sh.rustup.rs into a shell; that script only finds and
  # downloads this same program, and nothing checks either. The toolchain is
  # the stable one of the day, as on the Mac, which rustup checks against the
  # sha256 in the channel's manifest.
  #
  # The minimal profile and four components, which together are what the Mac
  # has: clippy, which lsp.lua has rust-analyzer check with on save; rustfmt,
  # which conform.lua formats with; rust-analyzer; and rust-src, the standard
  # library's source, which rust-analyzer reads. The default profile's other
  # part is rust-docs, pages for a browser a server does not have. Components
  # are asked for again on every run, and only the missing ones installed.
  #
  # Returns 1 when any of it could not be installed.
  local rustup_version=1.29.3 target tmp out have c
  local components=(clippy rustfmt rust-analyzer rust-src) missing=()
  local rustup="${CARGO_HOME:-$HOME/.cargo}/bin/rustup"
  case "$(uname -m)" in
    x86_64) target=x86_64-unknown-linux-gnu ;;
    aarch64) target=aarch64-unknown-linux-gnu ;;
    *)
      warn "bootstrap.sh names no rustup build for $(uname -m)"
      return 1
      ;;
  esac
  out="$(mktemp)"

  if [[ ! -x "$rustup" ]]; then
    if command -v rustup >/dev/null 2>&1 || command -v cargo >/dev/null 2>&1; then
      log "This server has a Rust of its own, $(command -v rustup || command -v cargo), which is left as it is"
      rm -f "$out"
      return 0
    fi
    log "Installing Rust (rustup $rustup_version and the stable toolchain)"
    tmp="$(mktemp -d)" || return 1
    if ! {
      fetch_release rust-lang/rustup "$rustup_version" "$target/rustup-init" "$tmp/rustup-init" &&
        chmod +x "$tmp/rustup-init" &&
        "$tmp/rustup-init" -y --no-modify-path --profile minimal --default-toolchain stable >"$out" 2>&1
    }; then
      rm -rf "$tmp"
      if [[ -s "$out" ]]; then
        warn "rustup-init did not install Rust. What it said is in $out"
      else
        rm -f "$out"
      fi
      return 1
    fi
    rm -rf "$tmp"
  fi

  have="$("$rustup" component list --installed 2>>"$out" || true)"
  for c in "${components[@]}"; do
    grep -q "^$c" <<<"$have" || missing+=("$c")
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    log "Adding to Rust: ${missing[*]}"
    if ! "$rustup" component add "${missing[@]}" >>"$out" 2>&1; then
      warn "rustup did not add ${missing[*]}. What it said is in $out"
      return 1
    fi
  fi
  rm -f "$out"
}

install_language_servers_linux() {
  # On the Mac the language servers arrive the first time nvim is started:
  # mason-lspconfig installs what lsp.lua's ensure_installed lists, and
  # Homebrew has already installed the formatters. Here both are done now,
  # through Mason, so the first nvim on the server has them. mason-lspconfig
  # installs nothing in an nvim with no terminal, so this asks it for the list
  # lsp.lua gave it, which is that file's list for this machine, turns each
  # name into Mason's name for the package, and hands what is missing to
  # :MasonInstall, which in an nvim with no terminal waits until all of it is
  # done.
  #
  # The second list is what lsp.lua does not name. conform.lua formats on
  # save with prettier, stylua, shfmt and black, and where one is missing it
  # falls back to the language server, which lays a file out differently: a
  # file saved on the server would no longer be formatted as the Mac formats
  # it. shellcheck is what bash-language-server reports findings with. Mason's
  # bin directory is on nvim's PATH and no shell's, so these are the editor's.
  # goimports, which conform.lua formats Go with, joins them where there is a
  # go: Mason builds it with one, as it builds gopls, and with none it could
  # only fail. Not here: clang-format, which is apt's, and rustfmt, which is
  # rustup's.
  #
  # Then what is still missing, because that is the only report worth having:
  # a second run installs only that.
  local tools="prettier stylua shfmt black shellcheck"
  local script out first left
  if command -v go >/dev/null 2>&1; then
    tools="$tools goimports"
  fi
  script="$(mktemp)"
  out="$(mktemp)"
  cat >"$script" <<'LUA'
require("lazy").load({ plugins = { "nvim-lspconfig" } })
local registry = require("mason-registry")
registry.refresh()
local package_of = require("mason-lspconfig").get_mappings().lspconfig_to_package
local missing = {}
local function want(name)
    if not registry.is_installed(name) then
        missing[#missing + 1] = name
    end
end
for _, server in ipairs(require("mason-lspconfig.settings").current.ensure_installed) do
    want(package_of[server] or server)
end
for name in vim.gsplit(vim.env.MASON_TOOLS, " ", { trimempty = true }) do
    want(name)
end
io.stdout:write("MISSING " .. table.concat(missing, " ") .. "\n")
if #missing > 0 and vim.env.MASON_INSTALL then
    vim.cmd("MasonInstall " .. table.concat(missing, " "))
end
LUA
  # Prints the packages Mason does not have, on one line; fails when nvim
  # could not say. timeout and no stdin, as in prime_neovim_linux.
  mason_missing() {
    local said
    said="$(MASON_TOOLS="$tools" timeout 300 nvim --headless -c "luafile $script" -c 'qa!' </dev/null 2>>"$out" |
      grep '^MISSING')" || return 1
    said="${said#MISSING}"
    printf '%s' "${said# }"
  }

  if ! first="$(mason_missing)"; then
    warn "Could not ask Mason which language servers are installed. What nvim said is in $out"
    rm -f "$script"
    return 1
  fi
  if [[ -n "$first" ]]; then
    log "Installing language servers and formatters: $first"
    MASON_TOOLS="$tools" MASON_INSTALL=1 timeout 1800 nvim --headless -c "luafile $script" -c 'qa!' \
      </dev/null >>"$out" 2>&1 || true
    if ! left="$(mason_missing)" || [[ -n "$left" ]]; then
      warn "Mason did not install: ${left:-(nvim could not say)}. What it said is in $out, and :MasonLog in nvim has more"
      rm -f "$script"
      return 1
    fi
  fi
  rm -f "$script" "$out"
}

install_linux() {
  # What a hosting server gets: zsh, tmux, git and Neovim, each set up as on
  # the Mac, Neovim with its language servers and formatters, and Go and Rust
  # for the two of those that need a toolchain and for writing either there.
  # apt supplies everything but Neovim, Node, Go, Rust and what Mason
  # installs; the functions above say where those come from and why. No tmux
  # plugins, and no git hooks. Debian and Ubuntu, because every package name
  # and path below is theirs.
  # tests/linux-server.sh runs this on a fresh one of each and checks what it
  # built; CI does that on every push.
  command -v apt-get >/dev/null 2>&1 ||
    die "On Linux this script supports Debian and Ubuntu only: there is no apt-get here."
  [[ $EUID -eq 0 ]] || need_cmd sudo

  # The two zsh plugins are the ones .zshrc sources from /usr/share, and
  # locales is what provides locale-gen. The second line is Neovim's: curl
  # fetches it and, with tar, every parser's source; gcc, libc6-dev and make
  # compile the parsers and telescope's fzf sorter on the machine, there being
  # no builds of either to download; ripgrep is what telescope lists and
  # searches files with. The third is the language servers': clangd is one,
  # from apt because Mason has no build of it for Linux on arm64, and
  # clang-format, which conform.lua formats C with, is the same library again;
  # unzip is what Mason unpacks stylua with, and python3-venv what it installs
  # black into, python3 coming with it where the image had none. The lock
  # timeout is for a server in its first minutes, when unattended-upgrades
  # holds dpkg's lock: apt-get then waits for it instead of failing at once.
  local pkgs=(
    zsh tmux git stow fzf locales zsh-autosuggestions zsh-syntax-highlighting
    curl ca-certificates gcc libc6-dev make ripgrep
    clangd clang-format unzip python3-venv
  )
  log "Installing packages: ${pkgs[*]}"
  as_root apt-get update
  as_root env DEBIAN_FRONTEND=noninteractive \
    apt-get -o DPkg::Lock::Timeout=300 install -y "${pkgs[@]}"

  # The stowed git config sets merge.conflictstyle to zdiff3, which arrived in
  # git 2.35. An older git does not ignore the value: it dies on it, in every
  # checkout and every merge, and a diff3 in ~/.gitconfig does not rescue it,
  # because git stops at the first file that says zdiff3 (tried, on Ubuntu
  # 22.04, whose git is 2.34). So a release that old is refused here, before
  # anything is linked, rather than left with a git that cannot switch branch.
  # sort -C -V succeeds when the two are in version order, 2.35 first.
  local git_version
  git_version="$(git version | awk '{ print $3 }')"
  printf '%s\n' 2.35 "$git_version" | sort -C -V ||
    die "git here is $git_version, and this repo's git config needs 2.35 or newer. The packages are installed; nothing was linked."

  # The locale .zshrc sets, read from it so the two cannot disagree. The base
  # images this is tested on have generated C.UTF-8 and nothing else, and the
  # Mac's ssh sends its LANG along as well, so without this perl warns that
  # setting the locale failed every time it runs, and it is not the only thing
  # that looks. The line is uncommented in /etc/locale.gen rather than built
  # with localedef, so the next locale-gen run keeps it.
  # `locale -a` spells it en_GB.utf8. grep reads to the end rather than
  # stopping at a match (no -q): with pipefail, a writer cut off mid-list
  # would turn "found" into a failed pipeline.
  local lang listed
  lang="$(sed -n 's/^export LANG="\(.*\)"$/\1/p' "$DOTFILES_DIR/zsh/.zshrc")"
  listed="${lang/UTF-8/utf8}"
  if [[ -z "$lang" ]]; then
    warn "Read no LANG out of zsh/.zshrc, so no locale was generated"
  elif ! locale -a | grep -ixF "$listed" >/dev/null; then
    log "Generating the $lang locale"
    as_root sed -i "s/^# *\($lang \)/\1/" /etc/locale.gen
    as_root locale-gen
    locale -a | grep -ixF "$listed" >/dev/null ||
      warn "Could not generate $lang (is it listed in /etc/locale.gen?)"
  fi

  # Not fatal where any of these fails. The rest is worth having without it,
  # .zshrc falls back to vi where there is no nvim, lsp.lua leaves the
  # language servers out where there is no npm and gopls where there is no go,
  # and a second run tries again; but the run then ends in an error, below,
  # naming what is missing, not in OK. Go before the language servers, two of
  # which Mason builds with it.
  local neovim=installed missing=()
  local servers="all of Neovim's language servers and formatters"
  install_neovim_linux || neovim=missing
  install_node_linux || missing+=("$servers")
  install_go_linux || missing+=(Go)
  install_rust_linux || missing+=(Rust)

  # Five packages, not the Mac's seven: wezterm and starship configure
  # programs that are not installed here. home is the formatters' settings,
  # ~/.prettierrc and ~/.stylua.toml among them, without which prettier and
  # stylua format to their own defaults and not to this repo's. The same mkdir
  # as stow_packages, for the same reason: without it stow folds the whole of
  # .local into one link into this repo.
  log "Stowing zsh, tmux, git, nvim and home"
  mkdir -p "$HOME/.local/bin" "$HOME/.config"
  cd "$DOTFILES_DIR"
  stow -R -t "$HOME" zsh tmux git nvim home

  # Node first, above: with an npm to find, lsp.lua lets the language-server
  # plugins in, and the restore in prime_neovim_linux installs them with the
  # rest.
  if [[ $neovim == installed ]]; then
    prime_neovim_linux
    [[ " ${missing[*]} " == *" $servers "* ]] || install_language_servers_linux || missing+=("$servers")
  fi

  # The login shell of whoever ran this. Through as_root, because chsh run by
  # root asks for no password and the first user of a cloud image often has
  # none to give.
  local zsh_path user
  zsh_path="$(command -v zsh)"
  user="$(id -un)"
  if [[ "$(getent passwd "$user" | cut -d: -f7)" != "$zsh_path" ]]; then
    log "Making zsh the login shell of $user"
    as_root chsh -s "$zsh_path" "$user"
  fi

  [[ $neovim == installed ]] ||
    die "zsh, tmux and git are set up, and Neovim is not: what failed is above. Run this again to retry it."
  if [[ ${#missing[@]} -gt 0 ]]; then
    local what="${missing[0]}" m
    for m in "${missing[@]:1}"; do
      what="$what, nor $m"
    done
    die "zsh, tmux, git and Neovim are set up, and not $what: what failed is above. Run this again to retry it."
  fi
  log "OK: zsh, tmux, git, Neovim, Go and Rust are set up. Log in again, or run: exec zsh -l"
}

post_checks() {
  log "Post-checks (fail fast)"

  need_cmd git
  need_cmd nvim
  need_cmd tmux
  need_cmd rg
  need_cmd fd
  need_cmd node
  need_cmd npm

  # Confirm key config paths exist (symlink or dir)
  [[ -e "$HOME/.config/nvim" ]] || die "$HOME/.config/nvim missing (stow failed?)"
  [[ -e "$HOME/.config/wezterm" ]] || warn "$HOME/.config/wezterm missing (if you skipped wezterm package, ignore)"
  [[ -e "$HOME/.config/tmux" ]] || warn "$HOME/.config/tmux missing (if you don't use tmux config, ignore)"

  log "Versions"
  nvim --version | head -n 2 || true
  tmux -V || true
  node -v || true
  npm -v || true

  log "OK: bootstrap complete"
}

main() {
  # Anything that is not a Mac gets the server setup and nothing below it.
  # Returned from here, rather than the Mac's steps nested in an else, so
  # every line under this one is still a step of the Mac's setup and
  # checks/repo.sh can go on reading main() as that list.
  if ! is_macos; then
    install_linux
    return
  fi

  install_homebrew_macos
  need_cmd brew

  brew_install_pkgs
  install_go_tools
  install_rust
  stow_packages
  install_tmux_plugins
  install_hooks
  post_checks
}

# Only run when executed, not when sourced. tests/test-fresh-machine.sh sources
# this file to call stow_packages() against a throwaway $HOME — the stow
# tree-folding bug only reproduces on a machine where ~/.local does not yet
# exist, so it cannot be caught any other way from a machine that already works.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi

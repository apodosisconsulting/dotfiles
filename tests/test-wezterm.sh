#!/usr/bin/env bash
# wezterm.lua's own key: Cmd-C.
#
# WezTerm's default Cmd-C writes whatever WezTerm has selected to the clipboard,
# and inside tmux that is nothing: tmux has the mouse, so what looks selected is
# tmux's selection or the program's, already copied. Cmd-C after it replaced the
# clipboard with an empty string. wezterm.lua gives the key a function that
# copies only where WezTerm has a selection, and this suite runs that function.
#
# Against a stand-in, not a WezTerm. Pressing a key in a real one means a second
# WezTerm window on the screen of whoever runs this and keystrokes sent to
# whichever window is in front, which is the live terminal as soon as anything
# takes focus; and the thing under test is the system clipboard, which a failing
# run would empty. So tests/helpers/wezterm-keys-probe.lua loads wezterm.lua
# with a module that has action_callback and a window answering as WezTerm's
# does, and calls what Cmd-C is bound to. What that cannot show is that WezTerm
# puts the function on the key: checks/machine.sh asks the installed WezTerm
# for its key table for that.

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v nvim >/dev/null 2>&1 ||
  skip_suite "nvim not found: it is the Lua interpreter this suite runs wezterm.lua with"

# From a scratch directory. A headless nvim can write into the one it starts in.
cd "$TEST_TMP" || exit 1
out="$(nvim --clean --headless -l "$REPO_ROOT/tests/helpers/wezterm-keys-probe.lua" \
  "$REPO_ROOT/wezterm/.config/wezterm/wezterm.lua" 2>&1)"

# One line of the probe's output, whole: these are compared for equality, since
# "[asked]" is also how a line listing more than that begins.
line() { printf '%s\n' "$out" | sed -n "s/^$1=//p"; }

echo "== Cmd-C in WezTerm copies only where WezTerm has something selected =="
assert "wezterm.lua loads against a stand-in for WezTerm's Lua module" \
  [ "$(line LOADED)" = "true" ]
assert "Cmd-C is bound to a function of wezterm.lua's own, not to a plain copy" \
  [ "$(line CMD_C)" = "callback" ]
assert "with nothing selected in WezTerm it asks for the selection and leaves the clipboard alone" \
  [ "$(line EMPTY)" = "[asked]" ]
assert "with something selected in WezTerm it copies that to the clipboard" \
  [ "$(line SELECTED)" = "[asked, CopyTo(Clipboard)]" ]
if [ "$fail" -gt 0 ]; then
  printf '  the probe said:\n'
  printf '%s\n' "$out" | sed 's/^/    /'
fi

finish

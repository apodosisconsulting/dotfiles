-- WezTerm terminal emulator configuration.
-- Launches directly into a tmux session (creates or reattaches to "main").
-- Rosé Pine Moon theme to match nvim and tmux.
local wezterm = require("wezterm")
return {
    font_size = 18.0,
    font = wezterm.font_with_fallback({
        "JetBrainsMono Nerd Font",
        "JetBrains Mono",
        "Menlo",
    }),

    -- Exact name of the bundled scheme: lowercase, hyphenated, no accent.
    -- "Rosé Pine Moon" matches nothing and WezTerm falls back to the default
    -- without warning, which is why this looked wrong next to nvim and tmux.
    color_scheme = "rose-pine-moon",
    enable_tab_bar = false, -- tmux handles windowing
    window_padding = {
        left = 4,
        right = 4,
        top = 4,
        bottom = 4,
    },

    -- No effect in this setup. The kitty keyboard protocol is switched on by
    -- the program reading the keys, and every pane is tmux (default_prog
    -- below), which never asks for it and does not pass a request from nvim
    -- or anything else inside it through. tmux uses xterm's modifyOtherKeys
    -- instead; see the extended-keys comment in tmux.conf.
    enable_kitty_keyboard = true,
    -- Little of this is ever filled. tmux switches WezTerm to the alternate
    -- screen when it attaches, which keeps no scrollback, so the scrollback
    -- that exists is tmux's own history-limit in tmux.conf.
    scrollback_lines = 10000,
    adjust_window_size_when_changing_font_size = false,

    -- Opt+Left/Right send ESC b / ESC f, which zsh's emacs keymap binds to
    -- backward-word / forward-word, and Opt+Backspace sends Ctrl-W,
    -- backward-kill-word. tmux passes all three to the pane unchanged.
    --
    -- Cmd-C copies WezTerm's own selection, and only where it has one.
    -- WezTerm's default for the key is CopyTo("Clipboard"), which writes what
    -- WezTerm has selected to the clipboard without asking whether that is
    -- anything. Here it almost never is. tmux has the mouse (mouse on, in
    -- tmux.conf), so a drag selects in tmux or in the program in the pane,
    -- and WezTerm's own selection stays empty. tmux has copied its selection
    -- by the time the button is up, and so has a program that copies what is
    -- selected in it, as Claude Code does. Cmd-C after either, out of habit,
    -- then replaced the clipboard with an empty string. A paste anywhere gave
    -- nothing, while tmux's buffers and nvim's registers still held text:
    -- three clipboards, where tmux.conf and options.lua set out to have one.
    -- Read off the system log: a pbcopy, WezTerm's key equivalent a second
    -- later, and after it a string of length 0 on the pasteboard.
    --
    -- With nothing selected in WezTerm the key now does nothing. A Shift-drag
    -- is still WezTerm's own selection, and Cmd-C copies that as it did.
    -- Ctrl-Shift-C and Copy in the Edit menu keep the default. A selection
    -- made with the keys in tmux's copy mode, or in nvim, still wants its own
    -- y: this key reaches neither.
    --
    -- tests/test-wezterm.sh presses the key against a stand-in for WezTerm,
    -- and checks/machine.sh asks the installed one what it has bound to it.
    keys = {
        { key = "LeftArrow", mods = "OPT", action = wezterm.action.SendString("\x1bb") },
        { key = "RightArrow", mods = "OPT", action = wezterm.action.SendString("\x1bf") },
        { key = "Backspace", mods = "OPT", action = wezterm.action.SendString("\x17") },
        {
            key = "c",
            mods = "CMD",
            action = wezterm.action_callback(function(window, pane)
                if window:get_selection_text_for_pane(pane) ~= "" then
                    window:perform_action(wezterm.action.CopyTo("Clipboard"), pane)
                end
            end),
        },
    },

    -- Auto-attach to tmux "main" session (or create it)
    default_prog = {
        "/opt/homebrew/bin/tmux",
        "new",
        "-A",
        "-s",
        "main",
    },
}

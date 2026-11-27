-- Editor options: appearance, indentation, search, splits, and persistence.

-- Appearance
vim.opt.termguicolors = true
vim.opt.background = "dark"
vim.opt.number = true
vim.opt.relativenumber = true
vim.opt.signcolumn = "yes" -- always show, avoids layout shift from diagnostics/gitsigns
vim.opt.cursorline = true
vim.opt.guicursor = "" -- block cursor in all modes
vim.opt.colorcolumn = "80"

-- Indentation (4 spaces, no tabs)
vim.opt.tabstop = 4
vim.opt.shiftwidth = 4
vim.opt.expandtab = true
vim.opt.smartindent = true

-- Line wrap, on deliberately.
--
-- Neovim's default for 'wrap' is ON, so `false` here was never a default being
-- kept -- it was the option being actively turned off. This file shipped `true`
-- and commit 0bdf224 ("Resolved LSP errors and hardened colorscheme.lua") left
-- it `false`, alongside three other silent value changes in the same diff
-- (tabstop, shiftwidth, updatetime). Nothing noticed: the file still parses,
-- nvim still starts, every check stayed green, and the only symptom is long
-- lines running off the right of the screen -- which reads as a preference
-- rather than a regression. So the polarity is
-- asserted now rather than assumed: checks/repo.sh reads this line on every
-- commit, and tests/test-nvim.sh reads the value back out of a running nvim.
vim.opt.wrap = true

-- Hard wrap at 80 columns, everywhere.
--
-- 'wrap' above is display-only: it folds a long line at the WINDOW edge, which
-- on a wide terminal is 156 columns, and a window edge is not a line length.
-- 'textwidth' is the one that actually keeps a line to 80, by putting a real
-- break in the file -- which is how the prose in this repo is already written.
--
-- Setting the option is NOT enough to get this everywhere, and the reason is
-- worth writing down because it is invisible until you look. 't' is the
-- formatoptions flag that breaks a line as you type; Neovim's own ftplugins
-- strip it for several filetypes, and gitcommit sets its own textwidth on top.
-- Measured on a stock nvim 0.11.6 with textwidth unset, which is the state
-- these ftplugins were written against:
--
--   lua jcroql   sh jcroql   yaml jcroql   json cqj   vim jcroql    -- no 't'
--   markdown jtcqln   text tcqj   python tcqj   rst jtcroql         -- 't' kept
--   gitcommit textwidth=72 (unconditional)
--   vim       textwidth=78 only when textwidth is still 0, so once the line
--             below runs it never fires -- gitcommit is the only real rival
--
-- ftplugins run on FileType, so a plain assignment here loses to them for lua
-- and sh -- the two languages this repo is mostly written in. The autocmd below
-- writes after they do. The bare assignment still earns its place: it covers a
-- buffer that never gets a filetype, for which FileType never fires.
vim.opt.textwidth = 80

-- One clipboard: the system's.
--
-- unnamedplus makes the unnamed register -- the one a plain y, d, c, x and p
-- use -- the + register, which on macOS is pbcopy and pbpaste. The provider
-- picks those on has('mac') alone, ahead of $TMUX and OSC 52 (see
-- runtime/autoload/provider/clipboard.vim), so it is the same clipboard inside
-- tmux as outside it, and the one Cmd-C and Cmd-V use.
--
-- The cost is that EVERY write to the unnamed register lands there: dd, x and
-- ciw replace the clipboard as surely as y does. keymaps.lua keeps the two maps
-- that go round that.
--
-- Set at startup, not inside vim.schedule the way kickstart.nvim does it. That
-- deferral is for Linux, where choosing a provider can mean running a clipboard
-- tool before the first screen draws; on macOS choosing one runs nothing, and
-- startup measured the same either way. Deferring would cost something real:
-- the option is still empty when `nvim --headless -c ...` runs its commands, so
-- tests/test-nvim.sh would be asserting a config that is not the one in use.
-- checks/repo.sh reads this line, and rejects a later write that changes it.
vim.opt.clipboard = "unnamedplus"

-- Over ssh and outside tmux, on a machine with no pbcopy, there is nothing for
-- that register to be. Inside tmux the provider is tmux, which passes a yank on
-- to the terminal; outside it Neovim finds no clipboard tool, and its own
-- OSC 52 provider stands down once 'clipboard' is set (:help clipboard-osc52).
-- So on a server the first yank of a session said "clipboard: No provider" and
-- stayed in this nvim. Named here, the provider copies by OSC 52, which sets
-- the clipboard of the terminal at the other end of the ssh, and pastes what
-- the unnamed register already holds: that is the last yank or delete, as
-- ever. Its own paste asks the terminal for its clipboard and waits ten
-- seconds for an answer many terminals never give, on every p. The terminal's
-- paste key still pastes the terminal's clipboard. tests/linux-server.sh
-- yanks and pastes in such an nvim.
if vim.env.SSH_TTY and not vim.env.TMUX and vim.fn.executable("pbcopy") == 0 then
    local osc52 = require("vim.ui.clipboard.osc52")
    local function unnamed()
        return { vim.fn.getreg("", 1, true), vim.fn.getregtype("") }
    end
    vim.g.clipboard = {
        name = "OSC 52 out, the unnamed register back",
        copy = { ["+"] = osc52.copy("+"), ["*"] = osc52.copy("*") },
        paste = { ["+"] = unnamed, ["*"] = unnamed },
    }
end

-- Scrolling: keep 12 lines visible above/below cursor
vim.opt.scrolloff = 12

-- Search: highlight matches but clear with <Esc> (see keymaps.lua)
vim.opt.hlsearch = true
vim.opt.incsearch = true

-- Search ignores case unless the pattern has a capital in it.
--
-- That is the rule Telescope's grep already follows (telescope.lua passes rg
-- --smart-case), so / and <leader>fg now agree on what a word matches. In a
-- buffer holding "Alpha alpha ALPHA" and "alpha", /alpha finds 4 where it found
-- 2, and /Alpha still finds only the 1. smartcase needs ignorecase: it acts
-- only while ignorecase is on, so neither line does the job alone.
--
-- The cost: * and # ignore case too, because smartcase never applies to them,
-- so * on that "alpha" finds 4 as well. <leader>s is unaffected: its :s ends in
-- the I flag, which keeps that substitution case-sensitive whatever these say.
-- checks/repo.sh reads both lines, and rejects a later write that changes one.
vim.opt.ignorecase = true
vim.opt.smartcase = true

-- Splits open to the right/below (feels more natural)
vim.opt.splitright = true
vim.opt.splitbelow = true

-- Faster UI updates (default 4000ms is too sluggish for gitsigns/lsp)
vim.opt.updatetime = 50

-- Persistence: no swap/backup, but persistent undo across sessions
vim.opt.swapfile = false
vim.opt.backup = false
vim.opt.undodir = vim.fn.stdpath("state") .. "/undo"
vim.opt.undofile = true

-- Ask about unsaved changes rather than refusing.
--
-- <leader>q (:bd) and <leader>Q (:qa) on a modified buffer stopped with E89 or
-- E37, "No write since last change", and did nothing. With confirm they ask
-- instead -- Save changes to "file"? [Y]es, (N)o, (C)ancel -- so the same key
-- saves and closes, and only (N)o throws the changes away. A command with a !
-- still discards without asking. A headless nvim has no UI to ask on and takes
-- the default answer, Yes, so a script that runs :bd or :qa on a modified
-- buffer now writes it; the test suites quit with qa!, which never asks.
-- checks/repo.sh reads this line, and rejects a later write that changes it.
vim.opt.confirm = true

-- Show absolute line numbers in insert mode (easier to reference specific lines)
-- and relative numbers in normal mode (easier for jump counts like 5j)
local augroup = vim.api.nvim_create_augroup("rich-options", { clear = true })

vim.api.nvim_create_autocmd("InsertEnter", {
    group = augroup,
    callback = function()
        vim.wo.relativenumber = false
    end,
})

vim.api.nvim_create_autocmd("InsertLeave", {
    group = augroup,
    callback = function()
        vim.wo.relativenumber = true
    end,
})

-- Hold textwidth=80 and auto-wrap against the ftplugins that would undo them.
-- See the textwidth comment above for the measured list of which filetypes
-- strip 't' and which set a textwidth of their own. This runs on FileType,
-- after the ftplugin for that filetype has had its turn, so it is the last
-- write and therefore the one that counts.
--
-- opt_local, not opt: these are buffer-local options and this fires per buffer.
--
-- Files only, which is what buftype "" means. A prompt buffer gets a FileType
-- too -- Telescope's is TelescopePrompt -- and textwidth 80 with 't' broke a
-- long query onto a new line as it was typed, so Telescope searched only for
-- the text after the break. tests/test-nvim.sh types one into find_files.
vim.api.nvim_create_autocmd("FileType", {
    group = augroup,
    callback = function(args)
        if vim.bo[args.buf].buftype ~= "" then
            return
        end
        vim.opt_local.textwidth = 80
        vim.opt_local.formatoptions:append("t")
    end,
})

-- Diagnostics
--
-- Neovim's own default is virtual_text = false, so a diagnostic shows up only as
-- a sign and an underline and you have to open a float to find out what it says.
-- Verified with :lua =vim.diagnostic.config() on a config that set nothing here.
--
-- severity_sort makes the worst problem on a line the one that gets displayed,
-- rather than whichever server reported first.
vim.diagnostic.config({
    severity_sort = true,
    virtual_text = { prefix = "●", spacing = 2 },
    signs = {
        text = {
            [vim.diagnostic.severity.ERROR] = "󰅚 ",
            [vim.diagnostic.severity.WARN] = "󰀪 ",
            [vim.diagnostic.severity.INFO] = "󰋽 ",
            [vim.diagnostic.severity.HINT] = "󰌶 ",
        },
    },
    float = { border = "rounded", source = true },
})

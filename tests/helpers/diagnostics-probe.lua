-- The language servers tests/helpers/web-lsp-probe.lua does not reach, each
-- asked for the one thing that takes a whole working server: a finding in a
-- file written to have exactly that mistake.
--
-- One folder this probe builds, under ~ because that is where files on a
-- server are, holding one file per server. A client that attached and then
-- did nothing fails:
--   data.json    jsonls   a comma with nothing after it
--   compose.yaml yamlls   a list that is never closed
--   run.sh       bashls   an unquoted $1, which is shellcheck's SC2086: bashls
--                         reports it only if it found a shellcheck to run
--   mod.lua      lua_ls   a global nothing defines
--   main.py      pyright  a name nothing defines
--   main.c       clangd   an identifier nothing declares
--   main.go      gopls    a function nothing defines
--   src/main.rs  rust-analyzer  a string given to an i32, which it reports
--                         itself, before cargo has checked anything
-- The folder has a .luarc.json, so lua_ls has a root: for a Lua file with no
-- root it attaches and reports nothing, on the Mac as on a server. It has a
-- Cargo.toml for rust-analyzer, which makes it a crate with src/main.rs in
-- it, and no go.mod: lsp.lua roots gopls at a loose file's own folder.
--
-- A finding that has not come is asked for again every five seconds, by adding
-- an empty line to the buffer as typing would. That is for pyright. As it
-- starts it registers textDocument/diagnostic three times over; Neovim cancels
-- its pending pull at each and sends another; and pyright answers a cancelled
-- pull with an empty report under the same resultId as a real one. Where an
-- empty one is the last to arrive, Neovim shows nothing, and every later pull
-- is answered "unchanged" until the buffer changes. Read off lsp.log at debug
-- level, with Neovim 0.12.6 and pyright 1.1.414 on Debian 13: six starts in
-- 81 when the Python file was the first one opened, and in one of the first
-- thirty CI cells here, where it is the fifth. How often each server had to
-- be asked again is printed, so a run that needed it shows; where the wait
-- still runs out, a _SAW line says what there was instead.
--
-- Run as `nvim --headless -c 'luafile diagnostics-probe.lua'`. It deletes its
-- folder on the way out and quits nvim itself. Every line it prints is
-- KEY=value, for tests/linux-server.sh to assert on; a value that could not
-- be established is printed as false, never left out.

local function emit(k, v)
    io.stdout:write(("%s=%s\n"):format(k, tostring(v)))
end

-- A hang must still end in output the test can read, not a killed process.
-- os.exit because this fires inside the event loop, where :qa is not allowed.
local watchdog = vim.uv.new_timer()
watchdog:start(600000, 0, function()
    io.stdout:write("DIAG_TIMED_OUT=true\n")
    os.exit(1)
end)

local base = vim.fs.normalize("~/diagnostics-probe." .. vim.uv.os_getpid())
vim.fn.mkdir(base, "p")
-- cd in, and delete on VimLeave rather than before quitting: a plugin that
-- writes into the cwd on its way out (99 saves ./tmp/99-state) then writes in
-- here, and it is gone after it has.
vim.cmd.cd(vim.fn.fnameescape(base))
vim.api.nvim_create_autocmd("VimLeave", {
    callback = function()
        vim.fn.delete(base, "rf")
    end,
})

vim.fn.writefile({ "{}" }, base .. "/.luarc.json")
vim.fn.writefile(
    { "[package]", 'name = "probe"', 'version = "0.1.0"', 'edition = "2021"' },
    base .. "/Cargo.toml"
)
vim.fn.mkdir(base .. "/src", "p")

-- The file, its lines, the server, and what its finding has to say.
local cases = {
    { "JSON", "data.json", { '{ "a": 1, }' }, "jsonls", "Trailing comma" },
    { "YAML", "compose.yaml", { "services: [web, db" }, "yamlls", "Flow sequence" },
    { "SH", "run.sh", { "#!/bin/sh", "echo $1" }, "bashls", "Double quote to prevent globbing" },
    { "LUA", "mod.lua", { "return not_defined_anywhere" }, "lua_ls", "not_defined_anywhere" },
    { "PY", "main.py", { "print(not_defined_anywhere)" }, "pyright", "not_defined_anywhere" },
    { "C", "main.c", { "int main(void) { return not_declared; }" }, "clangd", "not_declared" },
    {
        "GO",
        "main.go",
        { "package main", "", "func main() { notDefined() }" },
        "gopls",
        "notDefined",
    },
    {
        "RUST",
        "src/main.rs",
        { "fn main() {", '    let _x: i32 = "a";', "}" },
        "rust_analyzer",
        "expected i32",
    },
}

for _, case in ipairs(cases) do
    local key, file, lines, server, says = unpack(case)
    vim.fn.writefile(lines, base .. "/" .. file)
    vim.cmd.edit(vim.fn.fnameescape(base .. "/" .. file))
    local buf = vim.api.nvim_get_current_buf()
    local attached = vim.wait(30000, function()
        local c = vim.lsp.get_clients({ bufnr = buf, name = server })[1]
        return c ~= nil and c.initialized == true
    end, 50)
    emit("DIAG_" .. key .. "_ATTACHED", attached)
    local function reported()
        for _, d in ipairs(vim.diagnostic.get(buf)) do
            if d.message:find(says) then
                return true
            end
        end
        return false
    end
    local found, asked_again = false, 0
    for _ = 1, attached and 12 or 0 do
        found = vim.wait(5000, reported, 100)
        if found then
            break
        end
        vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "" })
        asked_again = asked_again + 1
    end
    emit("DIAG_" .. key .. "_FOUND", found)
    emit("DIAG_" .. key .. "_ASKED_AGAIN", asked_again)
    if not found then
        local client = vim.lsp.get_clients({ bufnr = buf, name = server })[1]
        local state = client and (client:is_stopped() and "stopped" or "running") or "gone"
        local seen = {}
        for _, d in ipairs(vim.diagnostic.get(buf)) do
            seen[#seen + 1] = (d.message:gsub("\n", " "))
        end
        emit(
            "DIAG_" .. key .. "_SAW",
            ("%s %s, findings [%s]"):format(server, state, table.concat(seen, " | "))
        )
    end
end

-- What nvim said along the way, which on a machine set up right is nothing.
local said = vim.api.nvim_exec2("messages", { output = true }).output
emit("DIAG_MESSAGES", "[" .. said:gsub("\n", " | ") .. "]")
emit("DIAG_PROBE_DONE", true)
for _, client in ipairs(vim.lsp.get_clients()) do
    client:stop()
end
vim.wait(3000, function()
    return #vim.lsp.get_clients() == 0
end, 50)
vim.cmd("qa!")

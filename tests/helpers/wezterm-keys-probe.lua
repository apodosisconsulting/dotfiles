-- Loads wezterm.lua against a stand-in for WezTerm's Lua module and presses
-- Cmd-C, so the function wezterm.lua gives that key can be run without a
-- WezTerm: CI has none, and the one on the Mac is the terminal this is typed
-- into.
--
--   nvim --clean --headless -l wezterm-keys-probe.lua <path to wezterm.lua>
--
-- nvim is only the Lua interpreter. One line each, on stdout:
--   LOADED=true, or false and the error
--   CMD_C=callback, action:<name> for a plain key assignment, or absent
--   EMPTY=[...]     what the function did with nothing selected in WezTerm
--   SELECTED=[...]  and with something selected
--
-- A stand-in proves no more than it resembles. What this one copies, read from
-- the source of WezTerm 20250713 (config/src/lua.rs and
-- wezterm-gui/src/scripting/guiwin.rs): action_callback takes a function that
-- WezTerm later calls with the window and the pane the key was pressed in;
-- window:get_selection_text_for_pane(pane) returns what WezTerm has selected
-- there, the empty string where that is nothing; window:perform_action(action,
-- pane) runs a key assignment. It has those and what else wezterm.lua uses,
-- and no more: any other field of the module is an error naming the field,
-- and comes out as LOADED=false.

local function say(...)
    io.stdout:write(...)
    io.stdout:write("\n")
end

local wezterm = setmetatable({
    -- wezterm.action.CopyTo("Clipboard") and the like: any name, one argument.
    action = setmetatable({}, {
        __index = function(_, name)
            return function(argument)
                return { assignment = name, argument = argument }
            end
        end,
    }),
    action_callback = function(callback)
        return { callback = callback }
    end,
    font_with_fallback = function(fonts)
        return fonts
    end,
}, {
    __index = function(_, name)
        error(
            "the stand-in in tests/helpers/wezterm-keys-probe.lua has no wezterm." .. tostring(name),
            2
        )
    end,
})
package.preload.wezterm = function()
    return wezterm
end

local loaded, config = pcall(dofile, arg[1])
if not loaded or type(config) ~= "table" then
    say("LOADED=false ", tostring(config))
    return
end
say("LOADED=true")

-- CMD, SUPER and WIN are one modifier to WezTerm.
local cmd = { CMD = true, SUPER = true, WIN = true }
local binding
for _, key in ipairs(config.keys or {}) do
    if key.key == "c" and cmd[key.mods] then
        binding = key
    end
end
if not binding then
    say("CMD_C=absent")
    return
end
if type(binding.action) ~= "table" or type(binding.action.callback) ~= "function" then
    say(
        "CMD_C=action:",
        tostring(type(binding.action) == "table" and binding.action.assignment or binding.action)
    )
    return
end
say("CMD_C=callback")

-- Presses the key in a pane where WezTerm has `selection` selected, and lists
-- what the function asked the window and had it do. The pane is compared by
-- identity: the selection asked for, and the pane copied from, have to be the
-- one the key was pressed in.
local function press(selection)
    local did = {}
    local pane, window = {}, {}
    function window.get_selection_text_for_pane(self, asked)
        did[#did + 1] = (self == window and asked == pane) and "asked" or "asked about another pane"
        return selection
    end
    function window.perform_action(self, action, target)
        did[#did + 1] = ("%s(%s)%s"):format(
            tostring(action.assignment),
            tostring(action.argument),
            (self == window and target == pane) and "" or " in another pane"
        )
    end
    local ran, err = pcall(binding.action.callback, window, pane)
    if not ran then
        did[#did + 1] = "ERROR " .. tostring(err)
    end
    return table.concat(did, ", ")
end

say("EMPTY=[", press(""), "]")
say("SELECTED=[", press("picked out in WezTerm"), "]")

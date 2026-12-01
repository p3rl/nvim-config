local Grep = {}

function Grep.setup()
end

-- Splits a command line into arguments like a shell: whitespace separates them, and "double" or 'single' quotes
-- group words (`:Grep "foo bar" Engine`). Backslashes are kept as they are, for Windows paths and regex escapes.
local function split_args(line)
    local args = {}
    local current, quote, has_arg = {}, nil, false
    for ch in line:gmatch('.') do
        if quote then
            if ch == quote then
                quote = nil
            else
                current[#current + 1] = ch
            end
        elseif ch == '"' or ch == "'" then
            quote, has_arg = ch, true
        elseif ch:match('%s') then
            if has_arg then
                args[#args + 1] = table.concat(current)
                current, has_arg = {}, false
            end
        else
            current[#current + 1], has_arg = ch, true
        end
    end
    if has_arg then
        args[#args + 1] = table.concat(current)
    end
    return args
end

-- :Grep [rg flags] pattern [paths...] searches with ripgrep in the background and loads the matches into the
-- quickfix list. With no paths it searches the current directory.
function Grep.async_grep(line)
    local args = split_args(line)
    if #args == 0 then
        return
    end
    print(string.format("Searching for '%s'...", line))
    vim.fn.setqflist({}, 'r', { title = 'Searching for: ' .. line, lines = {} })

    local cmd = vim.list_extend({ 'rg', '--vimgrep', '--smart-case' }, args)
    -- rg searches stdin instead of the current directory when stdin is a pipe; vim.system leaves it closed.
    vim.system(cmd, { text = true }, function(result)
        vim.schedule(function()
            local lines = vim.split((result.stdout or ''):gsub('\r', ''), '\n', { trimempty = true })
            -- rg exits with 1 when nothing matched and 2 on errors such as a bad pattern or a missing path.
            if result.code == 2 and #lines == 0 then
                vim.notify('Grep: ' .. vim.trim(result.stderr or ''), vim.log.levels.ERROR)
                return
            end
            vim.fn.setqflist({}, 'r', { title = 'Search result for: ' .. line, lines = lines })
            print(string.format("Found '%d' matches for '%s'", #lines, line))
            vim.cmd('cwindow')
        end)
    end)
end

return Grep

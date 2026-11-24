-- Send commands to a PowerShell tab running scripts/nvim-listener.ps1. Each command opens a connection to the
-- listener's named pipe, sends {"cmd": ...} as a JSON line and reports the {"ok", "exit"} reply when it finishes.
-- Shell.send(cmd, { build = true }) also has the listener save the output, and loads the errors and warnings in
-- it into the quickfix list.
local Shell = { last = nil }

local function address()
    return [[\\.\pipe\]] .. (vim.g.shell_pipe or 'nvim-shell')
end

-- Put the errors and warnings from a build log in the quickfix list.
local function load_build_log(cmd, log, ok)
    local lines = vim.fn.filereadable(log) == 1 and vim.fn.readfile(log) or {}
    vim.fn.delete(log)
    lines = vim.tbl_map(function(line) return (line:gsub('^\239\187\191', ''):gsub('\r$', '')) end, lines)
    local items = vim.tbl_filter(function(item) return item.valid == 1 end,
        vim.fn.getqflist({ lines = lines, efm = vim.o.errorformat }).items)
    vim.fn.setqflist({}, ' ', { title = 'Shell: ' .. cmd, items = items })
    if #items > 0 then
        vim.cmd('botright copen')
    elseif ok then
        vim.cmd('cclose')
    end
    return #items
end

function Shell.send(cmd, opts)
    opts = opts or {}
    if cmd == nil or vim.trim(cmd) == '' then
        vim.notify('[Shell]: No command', vim.log.levels.ERROR)
        return
    end
    local log = opts.build and (vim.fn.tempname() .. '.log') or nil

    local received = ''
    local ok, chan = pcall(vim.fn.sockconnect, 'pipe', address(), {
        on_data = function(chan, data)
            -- data is a list of chunks split on newlines; the reply is complete once a newline has arrived.
            received = received .. table.concat(data, '\n')
            if not received:find('\n') then
                return
            end
            local reply = vim.trim(received)
            received = ''
            if reply == '' then
                return
            end

            local decoded, msg = pcall(vim.json.decode, reply)
            vim.schedule(function()
                pcall(vim.fn.chanclose, chan)
                if not decoded then
                    vim.notify('[Shell]: Bad reply: ' .. reply, vim.log.levels.ERROR)
                    return
                end
                local found = log and string.format(' (%d in quickfix)', load_build_log(cmd, log, msg.ok)) or ''
                if msg.ok then
                    vim.notify('[Shell]: Done: ' .. cmd .. found)
                elseif msg.exit ~= 0 then
                    vim.notify(string.format('[Shell]: Failed (exit %s): %s%s', msg.exit, cmd, found),
                        vim.log.levels.WARN)
                else
                    vim.notify('[Shell]: Failed: ' .. cmd .. found, vim.log.levels.WARN)
                end
            end)
        end,
    })
    if not ok or chan == 0 then
        vim.notify('[Shell]: No listener on ' .. address() .. '; run scripts/nvim-listener.ps1 in the other tab',
            vim.log.levels.ERROR)
        return
    end

    Shell.last = { cmd = cmd, opts = opts }
    vim.fn.chansend(chan, vim.json.encode({ cmd = cmd, log = log }) .. '\n')
end

function Shell.repeat_last()
    if not Shell.last then
        vim.notify('[Shell]: Nothing sent yet', vim.log.levels.ERROR)
        return
    end
    Shell.send(Shell.last.cmd, Shell.last.opts)
end

return Shell

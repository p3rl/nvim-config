local P4 = { _info = nil }

-- Folder to run p4 or p4vc in for `file`, so its P4CONFIG picks the right workspace. Depot paths (//...) and
-- empty names use the current buffer's folder, then Neovim's current directory (nil).
local function p4_cwd(file)
    if file == '' or file:match('^//') then
        file = vim.fn.expand('%:p')
    end
    local dir = file ~= '' and vim.fn.fnamemodify(file, ':h') or ''
    if dir ~= '' and not file:match('^%a+://') and vim.fn.isdirectory(dir) == 1 then
        return dir
    end
    return nil
end

-- Run p4 without a shell, from the file's folder. Returns the result of vim.system.
-- `-d` tells p4 the folder too: p4 trusts $PWD over the real working directory, and a Neovim started from Git Bash
-- inherits a $PWD that points elsewhere.
local function p4_run(file, args)
    local cwd = p4_cwd(file)
    local cmd = cwd and { 'p4', '-d', cwd } or { 'p4' }
    return vim.system(vim.list_extend(cmd, args), { text = true, cwd = cwd }):wait()
end

-- Error text of a failed p4_run result, or nil if it succeeded.
local function p4_error(result)
    if result.code ~= 0 or (result.stderr or '') ~= '' then
        return vim.trim(result.stderr ~= '' and result.stderr or result.stdout)
    end
end

-- Output of a p4_run result without carriage returns and the trailing newline.
local function p4_output(result)
    return vim.trim((result.stdout or ''):gsub('\r', ''))
end

-- The current buffer's file, or `filename` when one is given. Depot paths (//...) are kept as they are.
local function target_file(filename)
    if filename == nil or filename == '' then
        return vim.fn.expand('%:p')
    end
    if filename:match('^//') then
        return filename
    end
    return vim.fn.fnamemodify(filename, ':p')
end

-- Shows the output of a p4 command, or its error.
local function notify_result(result)
    local err = p4_error(result)
    if err then
        vim.notify('[P4]: ' .. err, vim.log.levels.ERROR)
    else
        vim.notify('[P4]: ' .. p4_output(result))
    end
    return err == nil
end

local function ltrim(s)
    return s:match'^%s*(.*)'
end

function P4.info(reload)
    if reload then
        P4._info = nil
    end
    if P4._info then
        return P4._info
    end
    local p4_info = {}
    local result = p4_run(vim.fn.expand('%:p'), { 'info' })
    for line in (p4_output(result) .. '\n'):gmatch('(.-)\n') do
        local k, v = line:match('^(.-):(.*)$')
        if k then
            p4_info[k:gsub(' ', '_'):lower()] = ltrim(v)
        end
    end
    if p4_info.client_name then
        P4._info = p4_info
    end
    return P4._info
end

-- Called once from init.lua: auto `p4 -zprog=perforce-workflows -zversion=1.3.1 edit` on save and change markers in the sign column.
function P4.setup()
    P4.setup_auto_edit()
    require('p4.signs').setup()
end

function P4.init(reload)
    local p4_info = P4.info(reload)
    if p4_info then
        print("[P4]: Workspace '" .. p4_info.client_name .. "' stream '" .. (p4_info.client_stream or '') .. "'")
    else
        print('[P4]: no workspace')
    end
end

function P4.has_active_workspace()
    return P4._info ~= nil
end

function P4.get_client_name()
    if P4._info then
        return P4._info.client_name
    else
        return ''
    end
end

-- Depot path (//...) of a local file or depot path, or '' if it is not in a workspace.
function P4.get_depot_path(filename)
    if filename == nil or filename == '' then
        return ''
    end
    local result = p4_run(filename, { '-ztag', '-F', '%depotFile%', 'where', filename })
    if p4_error(result) then
        return ''
    end
    return p4_output(result)
end

function P4.copy_depot_path(filename)
    local depot_path = P4.get_depot_path(target_file(filename))
    if depot_path == '' then
        vim.notify('[P4]: Not in a workspace', vim.log.levels.ERROR)
        return
    end
    print(depot_path)
    vim.fn.setreg('+', depot_path)
end

function P4.edit(filename)
    local file = target_file(filename)
    notify_result(p4_run(file, { 'edit', file }))
    if (filename == nil or filename == '') and vim.uv.fs_access(file, 'W') then
        vim.bo.readonly = false
    end
end

function P4.revert(filename)
    local file = target_file(filename)
    if notify_result(p4_run(file, { 'revert', file })) then
        -- Reload buffers whose file the revert changed on disk.
        vim.cmd.checktime()
    end
end

-- Opens a P4V window (p4vc revgraph/timelapse/history) without waiting for it.
local function p4vc(command, title, filename)
    local file = target_file(filename)
    local exe = vim.fn.exepath('p4vc')
    if exe == '' then
        vim.notify('[P4]: p4vc not found on PATH', vim.log.levels.ERROR)
        return
    end
    print("[P4]: Launching " .. title .. " for '" .. file .. "'")
    local cwd = p4_cwd(file)
    -- PWD: like p4, P4V trusts $PWD over the working directory when looking for P4CONFIG (see p4_run).
    vim.system({ exe, command, file }, { cwd = cwd, env = cwd and { PWD = cwd } or nil }, function(result)
        if result.code ~= 0 then
            vim.schedule(function()
                vim.notify('[P4]: p4vc ' .. command .. ' failed: ' .. vim.trim(result.stderr or ''), vim.log.levels.ERROR)
            end)
        end
    end)
end

function P4.revision_graph(filename) p4vc('revgraph', 'Revision Graph', filename) end
function P4.timelapse_view(filename) p4vc('timelapse', 'Timelapse View', filename) end
function P4.history_view(filename) p4vc('history', 'History View', filename) end

-- Contents of `file` at revision `rev` (e.g. "#have", "#12", "@12345") as a list of lines, or nil and an error.
local function print_revision(file, rev)
    local result = p4_run(file, { 'print', '-q', file .. rev })
    local err = p4_error(result)
    if err then
        return nil, err
    end
    local lines = vim.split(result.stdout:gsub('\r', ''), '\n', { plain = true })
    if lines[#lines] == '' then
        table.remove(lines)
    end
    return lines
end

-- True if `file` is under a P4 workspace, i.e. a P4CONFIG file (.p4config) sits in one of its parent folders.
-- This avoids running p4 for every file that is opened.
function P4.in_workspace(file)
    if file == '' or file:match('^%a+://') then
        return false
    end
    return vim.fs.root(file, vim.env.P4CONFIG or '.p4config') ~= nil
end

-- Opens the quickfix window for a P4 list (defined at the end of the file).
local open_p4_quickfix

P4.run = p4_run
P4.error = p4_error
P4.print_revision = print_revision

-- Files that are not checked out are read-only on disk. In a P4 workspace, run `p4 edit` when you make the first
-- change to one, so you can keep typing and save normally. (It can't wait until saving: Neovim refuses to write a
-- read-only file before any save hook runs.) If `p4 edit` fails, the usual read-only warning is shown.
function P4.setup_auto_edit()
    local group = vim.api.nvim_create_augroup('P4AutoEdit', { clear = true })
    vim.api.nvim_create_autocmd('FileChangedRO', {
        group = group,
        callback = function(args)
            local file = vim.api.nvim_buf_get_name(args.buf)
            if not vim.uv.fs_stat(file) or not P4.in_workspace(file) then
                return
            end
            local result = p4_run(file, { 'edit', file })
            local err = p4_error(result)
            if err or not vim.uv.fs_access(file, 'W') then
                vim.notify('[P4]: Could not open for edit: ' .. (err or vim.trim(result.stdout)), vim.log.levels.ERROR)
                return
            end
            vim.bo[args.buf].readonly = false
            vim.notify('[P4]: ' .. vim.trim(result.stdout))
        end,
    })
end

-- Diff the current buffer against a depot revision in a vertical split. `rev` is a P4 revision specifier
-- such as "#head", "#12" or "@12345"; it defaults to "#have", the revision synced to the workspace.
function P4.diff(rev)
    local file = vim.fn.expand('%:p')
    if file == '' or file:match('^p4://') then
        vim.notify('[P4]: Buffer is not a workspace file', vim.log.levels.ERROR)
        return
    end
    if rev == nil or rev == '' then
        rev = '#have'
    end

    local lines, err = print_revision(file, rev)
    if not lines then
        vim.notify('[P4]: ' .. err, vim.log.levels.ERROR)
        return
    end

    local filetype = vim.bo.filetype
    local source_win = vim.api.nvim_get_current_win()
    vim.cmd('diffthis')

    vim.cmd('vertical leftabove new')
    local buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].buftype = 'nofile'
    vim.bo[buf].bufhidden = 'wipe'
    vim.bo[buf].buflisted = false -- keep it out of :ls and the buffer picker
    vim.bo[buf].swapfile = false
    vim.bo[buf].modifiable = false
    vim.bo[buf].filetype = filetype
    vim.b[buf].p4_diff = true
    pcall(vim.api.nvim_buf_set_name, buf, 'p4://' .. vim.fn.fnamemodify(file, ':t') .. rev)
    vim.cmd('diffthis')

    -- Closing the depot side turns diff mode off in the working file again.
    vim.api.nvim_create_autocmd('BufWipeout', {
        buffer = buf,
        once = true,
        callback = function()
            if vim.api.nvim_win_is_valid(source_win) then
                vim.api.nvim_win_call(source_win, function() vim.cmd('diffoff') end)
            end
        end,
    })

    vim.api.nvim_set_current_win(source_win)
end

-- Windows of the current P4.diff_prev view; the revision buffers themselves are kept for the quickfix list.
local prev_diff = { main = nil, prev = nil }

local function close_prev_diff()
    if prev_diff.prev and vim.api.nvim_win_is_valid(prev_diff.prev) then
        vim.api.nvim_win_close(prev_diff.prev, true)
    end
    if prev_diff.main and vim.api.nvim_win_is_valid(prev_diff.main) then
        vim.api.nvim_win_call(prev_diff.main, function() vim.cmd('diffoff') end)
    end
    prev_diff.main, prev_diff.prev = nil, nil
end

-- Diff a revision against the one before it. In the quickfix window this uses the entry under the cursor (from
-- :P4Log) and keeps the cursor there, so you can move down the list diffing each change; in a revision buffer
-- ("p4://<file>#<rev>") it uses that revision.
function P4.diff_prev()
    local in_qf = vim.bo.buftype == 'quickfix'
    local buf = vim.api.nvim_get_current_buf()
    if in_qf then
        local entry = vim.fn.getqflist({ idx = vim.fn.line('.'), items = 0 }).items[1]
        buf = entry and entry.bufnr or 0
    end
    local name = buf > 0 and vim.api.nvim_buf_get_name(buf) or ''
    local file, rev = name:match('^p4://(.*)#(%d+)$')
    if not file then
        vim.notify('[P4]: Not a P4 revision; use :P4Log to list the history', vim.log.levels.ERROR)
        return
    end
    rev = tonumber(rev)
    if rev <= 1 then
        vim.notify('[P4]: #1 is the first revision', vim.log.levels.WARN)
        return
    end

    close_prev_diff()

    -- Show the revision in the window quickfix would jump to, or in the current window.
    local qf_win = vim.api.nvim_get_current_win()
    local main = qf_win
    if in_qf then
        main = vim.fn.win_getid(vim.fn.winnr('#'))
        if main == 0 or main == qf_win or vim.bo[vim.api.nvim_win_get_buf(main)].buftype == 'quickfix' then
            main = nil
            for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
                if vim.bo[vim.api.nvim_win_get_buf(win)].buftype ~= 'quickfix' then
                    main = win
                    break
                end
            end
        end
        if not main then
            vim.cmd('aboveleft split')
            main = vim.api.nvim_get_current_win()
        end
    end

    local prev_buf = vim.fn.bufadd('p4://' .. file .. '#' .. (rev - 1))
    vim.bo[prev_buf].buflisted = false

    vim.api.nvim_win_set_buf(main, buf)
    vim.api.nvim_win_call(main, function() vim.cmd('diffthis') end)
    local prev = vim.api.nvim_open_win(prev_buf, false, { split = 'left', win = main })
    vim.api.nvim_win_call(prev, function() vim.cmd('diffthis') end)
    prev_diff.main, prev_diff.prev = main, prev

    vim.api.nvim_set_current_win(in_qf and qf_win or main)
end

-- Delete every depot buffer opened by P4.diff; their BufWipeout autocmds turn diff mode off again.
function P4.diff_close()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.b[buf].p4_diff then
            vim.api.nvim_buf_delete(buf, { force = true })
        end
    end
    close_prev_diff()
end

-- Buffers named "p4://<local path>#<rev>" are filled with that revision when loaded, so the history quickfix
-- list only fetches the revisions you actually open.
vim.api.nvim_create_autocmd('BufReadCmd', {
    pattern = 'p4://*',
    callback = function(args)
        local buf = args.buf
        local file, rev = vim.api.nvim_buf_get_name(buf):match('^p4://(.*)(#%d+)$')
        if not file then
            return
        end
        local lines, err = print_revision(file, rev)
        vim.bo[buf].modifiable = true
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines or { '[P4]: ' .. err })
        vim.bo[buf].buftype = 'nofile'
        vim.bo[buf].bufhidden = 'hide'
        vim.bo[buf].buflisted = false
        vim.bo[buf].swapfile = false
        vim.bo[buf].modified = false
        vim.bo[buf].modifiable = false
        vim.bo[buf].filetype = vim.filetype.match({ filename = file }) or ''
    end,
})

-- List every revision of the current file in the quickfix list, newest first. Each entry opens that revision.
function P4.log()
    local file = vim.fn.expand('%:p')
    if file == '' or file:match('^p4://') then
        vim.notify('[P4]: Buffer is not a workspace file', vim.log.levels.ERROR)
        return
    end

    local result = p4_run(file, { '-ztag', 'filelog', '-l', file })
    local err = p4_error(result)
    if err then
        vim.notify('[P4]: ' .. err, vim.log.levels.ERROR)
        return
    end

    -- Tagged output is "... key value" lines; a multi-line description continues on untagged lines.
    local fields, last_key = {}, nil
    for line in (result.stdout:gsub('\r', '') .. '\n'):gmatch('(.-)\n') do
        local key, value = line:match('^%.%.%. (%S+) ?(.*)$')
        if key then
            fields[key], last_key = value, key
        elseif last_key and vim.trim(fields[last_key]) == '' then
            fields[last_key] = vim.trim(line) -- keep the first non-empty description line
        end
    end

    local items, i = {}, 0
    while fields['rev' .. i] do
        local rev = '#' .. fields['rev' .. i]
        local buf = vim.fn.bufadd('p4://' .. file .. rev)
        vim.bo[buf].buflisted = false
        table.insert(items, {
            bufnr = buf,
            lnum = 1,
            module = rev,
            text = string.format('%s  %-9s %-12s %-12s %s',
                os.date('%Y-%m-%d %H:%M', tonumber(fields['time' .. i]) or 0),
                fields['change' .. i] or '', fields['action' .. i] or '',
                fields['user' .. i] or '', vim.trim(fields['desc' .. i] or '')),
        })
        i = i + 1
    end

    if #items == 0 then
        vim.notify('[P4]: No history for ' .. file, vim.log.levels.WARN)
        return
    end
    vim.fn.setqflist({}, ' ', { title = 'P4 history: ' .. vim.fn.fnamemodify(file, ':t'), items = items })
    open_p4_quickfix()
end

-- Parse `p4 -ztag` output into a list of records (one per blank-line separated block).
local function parse_ztag(output)
    local records, current = {}, nil
    for line in (output:gsub('\r', '') .. '\n'):gmatch('(.-)\n') do
        local key, value = line:match('^%.%.%. (%S+) ?(.*)$')
        if key then
            current = current or {}
            current[key] = value
        elseif line == '' and current then
            table.insert(records, current)
            current = nil
        end
    end
    if current then
        table.insert(records, current)
    end
    return records
end

-- List the files opened in the current workspace in the quickfix list.
function P4.opened()
    local file = vim.fn.expand('%:p')
    local from = (file ~= '' and not file:match('^p4://')) and file or (vim.fn.getcwd() .. '/.')

    local result = p4_run(from, { '-ztag', 'opened' })
    local err = p4_error(result)
    if err then
        vim.notify('[P4]: ' .. err, vim.log.levels.ERROR)
        return
    end
    local opened = parse_ztag(result.stdout)
    if #opened == 0 then
        vim.notify('[P4]: No opened files')
        return
    end

    -- Map depot paths to local paths with a single `p4 where`, depot paths on stdin.
    local depot_files = vim.tbl_map(function(r) return r.depotFile end, opened)
    local where_cwd = p4_cwd(from)
    local where = vim.system({ 'p4', '-ztag', '-x', '-', 'where' }, {
        text = true,
        cwd = where_cwd,
        env = where_cwd and { PWD = where_cwd } or nil, -- see p4_run
        stdin = table.concat(depot_files, '\n') .. '\n',
    }):wait()
    local local_path = {}
    for _, r in ipairs(parse_ztag(where.stdout or '')) do
        if r.depotFile and r.path then
            local_path[r.depotFile] = r.path
        end
    end

    local items = {}
    for _, r in ipairs(opened) do
        table.insert(items, {
            filename = local_path[r.depotFile] or r.depotFile,
            lnum = 1,
            text = string.format('%-12s %s', r.action or '', r.change == 'default' and 'default' or ('CL ' .. (r.change or '?'))),
        })
    end
    table.sort(items, function(a, b) return a.filename < b.filename end)
    vim.fn.setqflist({}, ' ', { title = 'P4 opened', items = items })
    open_p4_quickfix()
end

-- In the :P4Opened list: open the entry under the cursor and diff it against the revision you have synced.
local function diff_opened_entry()
    local qf_win = vim.api.nvim_get_current_win()
    P4.diff_close()
    vim.cmd('cc ' .. vim.fn.line('.'))
    P4.diff()
    if vim.api.nvim_win_is_valid(qf_win) then
        vim.api.nvim_set_current_win(qf_win)
    end
end

-- d in a P4 quickfix list: in :P4Log diff the revision against the previous one, in :P4Opened diff the file
-- against #have.
function P4.qf_diff()
    local title = vim.fn.getqflist({ title = 0 }).title
    if title:match('^P4 history') then
        P4.diff_prev()
    elseif title == 'P4 opened' then
        diff_opened_entry()
    else
        vim.notify('[P4]: d only works in the :P4Log and :P4Opened lists', vim.log.levels.WARN)
    end
end

open_p4_quickfix = function()
    vim.cmd('botright copen')
    vim.keymap.set('n', 'd', P4.qf_diff, { buffer = true, desc = 'P4: diff entry' })
end

return P4

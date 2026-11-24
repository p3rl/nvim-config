-- :P4Annotate shows, in a split left of the file, the changelist, user and date that last changed each line. Run
-- it again to close. The annotation is of the revision you have synced; lines you have changed locally show as
-- "(local)" and the rest stay aligned with the file. <CR> on a line shows that changelist's description.
local Annotate = {}

local function close(win)
    if win and vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
    end
end

-- Map each line of `cur` to the line of `base` it came from, or nil for lines that were added or changed.
local function line_map(base, cur)
    local map, ia, ib = {}, 1, 1
    local base_text = table.concat(base, '\n') .. '\n'
    local cur_text = table.concat(cur, '\n') .. '\n'
    for _, h in ipairs(vim.diff(base_text, cur_text, { result_type = 'indices' })) do
        local start_a, count_a, start_b, count_b = unpack(h)
        local a_first = count_a == 0 and start_a + 1 or start_a
        local b_first = count_b == 0 and start_b + 1 or start_b
        while ib < b_first do
            map[ib], ia, ib = ia, ia + 1, ib + 1
        end
        ia, ib = a_first + count_a, b_first + count_b
    end
    while ib <= #cur do
        map[ib], ia, ib = ia, ia + 1, ib + 1
    end
    return map
end

local function describe(file, change)
    local P4 = require('p4')
    local result = P4.run(file, { 'describe', '-s', change })
    local err = P4.error(result)
    if err then
        vim.notify('[P4]: ' .. err, vim.log.levels.ERROR)
        return
    end
    vim.cmd('botright 15new')
    local buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(result.stdout:gsub('\r', ''), '\n', { trimempty = true }))
    vim.bo[buf].buftype = 'nofile'
    vim.bo[buf].bufhidden = 'wipe'
    vim.bo[buf].buflisted = false
    vim.bo[buf].modifiable = false
    vim.keymap.set('n', 'q', '<cmd>close<CR>', { buffer = buf })
end

function Annotate.toggle()
    local source_win = vim.api.nvim_get_current_win()
    local source_buf = vim.api.nvim_get_current_buf()
    if vim.w[source_win].p4_annotate_win and vim.api.nvim_win_is_valid(vim.w[source_win].p4_annotate_win) then
        close(vim.w[source_win].p4_annotate_win)
        return
    end

    local file = vim.api.nvim_buf_get_name(source_buf)
    local P4 = require('p4')
    if not P4.in_workspace(file) then
        vim.notify('[P4]: Buffer is not a workspace file', vim.log.levels.ERROR)
        return
    end
    local result = P4.run(file, { 'annotate', '-q', '-c', '-u', file .. '#have' })
    local err = P4.error(result)
    if err then
        vim.notify('[P4]: ' .. err, vim.log.levels.ERROR)
        return
    end

    -- Lines look like "12345: user 2025/11/06 <text>".
    local base, info = {}, {}
    for _, line in ipairs(vim.split(result.stdout:gsub('\r', ''), '\n', { plain = true })) do
        local change, user, date, text = line:match('^(%d+): (%S+) (%S+) ?(.*)$')
        if change then
            table.insert(base, text)
            table.insert(info, { change = change, user = user, date = date })
        end
    end

    local cur = vim.api.nvim_buf_get_lines(source_buf, 0, -1, false)
    local map = line_map(base, cur)
    local lines, width = {}, 0
    for i = 1, #cur do
        local entry = map[i] and info[map[i]]
        local text = entry and string.format('%-8s %-14s %s', entry.change, entry.user:sub(1, 14), entry.date)
            or '(local)'
        lines[i], width = text, math.max(width, #text)
    end

    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].bufhidden = 'wipe'
    vim.bo[buf].modifiable = false
    vim.api.nvim_buf_set_name(buf, 'p4annotate://' .. vim.fn.fnamemodify(file, ':t'))
    vim.api.nvim_buf_call(buf, function()
        vim.cmd([[
            syntax match P4AnnotateChange /^\d\+/
            syntax match P4AnnotateDate /\d\{4}\/\d\d\/\d\d$/
            syntax match P4AnnotateLocal /^(local)$/
            highlight default link P4AnnotateChange Number
            highlight default link P4AnnotateDate Comment
            highlight default link P4AnnotateLocal Special
        ]])
    end)

    local win = vim.api.nvim_open_win(buf, false, { split = 'left', win = source_win, width = width + 1 })
    -- Start at the same line and scroll position as the file, then bind the two together.
    local view = vim.api.nvim_win_call(source_win, vim.fn.winsaveview)
    vim.api.nvim_win_call(win, function() vim.fn.winrestview({ lnum = view.lnum, topline = view.topline, col = 0 }) end)
    for _, w in ipairs({ win, source_win }) do
        vim.wo[w].scrollbind = true
        vim.wo[w].cursorbind = true
    end
    vim.wo[win].wrap = false
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].signcolumn = 'no'
    vim.wo[win].foldcolumn = '0'
    vim.wo[win].winfixwidth = true
    vim.w[source_win].p4_annotate_win = win

    vim.keymap.set('n', '<CR>', function()
        local change = vim.api.nvim_get_current_line():match('^(%d+)')
        if change then
            describe(file, change)
        end
    end, { buffer = buf, desc = 'P4: describe changelist' })
    vim.keymap.set('n', 'q', '<cmd>close<CR>', { buffer = buf })

    -- Stop scroll-binding the file once the annotation is closed.
    vim.api.nvim_create_autocmd('WinClosed', {
        pattern = tostring(win),
        once = true,
        callback = function()
            if vim.api.nvim_win_is_valid(source_win) then
                vim.wo[source_win].scrollbind = false
                vim.wo[source_win].cursorbind = false
                vim.w[source_win].p4_annotate_win = nil
            end
        end,
    })

    vim.cmd('syncbind')
end

return Annotate

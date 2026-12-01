-- Change markers in the sign column for files in a P4 workspace, like git gutter signs: each line that differs
-- from the revision you have synced (#have) is marked as added, changed or deleted. The #have contents are
-- fetched once in the background when the file is opened; the markers then follow your edits.
--   ]h / [h     next / previous change
--   :P4Signs    fetch #have again, e.g. after syncing
local Signs = {}

local ns = vim.api.nvim_create_namespace('p4_signs')
local state = {} -- buf -> { base = "<#have contents>", hunks = {...}, timer = uv_timer }

vim.api.nvim_set_hl(0, 'P4SignAdd', { link = 'Added', default = true })
vim.api.nvim_set_hl(0, 'P4SignChange', { link = 'Changed', default = true })
vim.api.nvim_set_hl(0, 'P4SignDelete', { link = 'Removed', default = true })

local function buffer_text(buf)
    return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n') .. '\n'
end

local function place(buf, line, text, hl)
    local count = vim.api.nvim_buf_line_count(buf)
    line = math.max(1, math.min(line, count))
    vim.api.nvim_buf_set_extmark(buf, ns, line - 1, 0, { sign_text = text, sign_hl_group = hl, priority = 6 })
end

-- Recompute the hunks between #have and the buffer and redraw the signs.
function Signs.update(buf)
    local s = state[buf]
    if not s or not s.base or not vim.api.nvim_buf_is_valid(buf) then
        return
    end
    local hunks = vim.diff(s.base, buffer_text(buf), { result_type = 'indices', algorithm = 'histogram' })
    s.hunks = hunks
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for _, h in ipairs(hunks) do
        local _, count_a, start_b, count_b = unpack(h)
        if count_b == 0 then
            -- Deleted lines: mark the line below the deletion.
            place(buf, start_b + 1, '_', 'P4SignDelete')
        else
            local text, hl = '┃', count_a == 0 and 'P4SignAdd' or 'P4SignChange'
            for line = start_b, start_b + count_b - 1 do
                place(buf, line, text, hl)
            end
        end
    end
end

-- Update shortly after the last edit instead of on every keystroke.
local function schedule_update(buf)
    local s = state[buf]
    if not s or not s.base then
        return
    end
    s.timer = s.timer or vim.uv.new_timer()
    s.timer:stop()
    s.timer:start(150, 0, vim.schedule_wrap(function() Signs.update(buf) end))
end

-- Fetch the #have revision in the background, then draw the signs.
function Signs.attach(buf)
    local file = vim.api.nvim_buf_get_name(buf)
    if vim.bo[buf].buftype ~= '' or not require('p4').in_workspace(file) then
        return
    end
    state[buf] = state[buf] or {}
    if not state[buf].attached then
        -- Follow every change to the buffer, whether typed or made by a command or plugin.
        state[buf].attached = vim.api.nvim_buf_attach(buf, false, {
            on_lines = function()
                if not state[buf] then
                    return true -- detached
                end
                schedule_update(buf)
            end,
            on_reload = function() schedule_update(buf) end,
        })
    end
    -- PWD: p4 trusts $PWD over the working directory when looking for P4CONFIG, and a Neovim started from Git Bash
    -- inherits one that points elsewhere.
    local dir = vim.fn.fnamemodify(file, ':h')
    vim.system({ 'p4', 'print', '-q', file .. '#have' }, { text = true, cwd = dir, env = { PWD = dir } },
        function(result)
            vim.schedule(function()
                local s = state[buf]
                if not s or not vim.api.nvim_buf_is_valid(buf) then
                    return
                end
                if result.code ~= 0 or (result.stderr or '') ~= '' then
                    -- Not in the depot (e.g. opened for add): no base to compare with.
                    s.base = nil
                    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
                    return
                end
                s.base = result.stdout:gsub('\r', '')
                if s.base ~= '' and s.base:sub(-1) ~= '\n' then
                    s.base = s.base .. '\n'
                end
                Signs.update(buf)
            end)
        end)
end

local function detach(buf)
    local s = state[buf]
    if s and s.timer then
        s.timer:stop()
        s.timer:close()
    end
    state[buf] = nil
end

-- Jump to the next (direction 1) or previous (-1) change.
function Signs.jump(direction)
    local s = state[vim.api.nvim_get_current_buf()]
    if not s or not s.hunks or #s.hunks == 0 then
        return
    end
    local cursor = vim.fn.line('.')
    local starts = {}
    for _, h in ipairs(s.hunks) do
        table.insert(starts, h[4] == 0 and h[3] + 1 or h[3])
    end
    local target
    if direction > 0 then
        for _, line in ipairs(starts) do
            if line > cursor then target = line break end
        end
        target = target or starts[1]
    else
        for i = #starts, 1, -1 do
            if starts[i] < cursor then target = starts[i] break end
        end
        target = target or starts[#starts]
    end
    target = math.max(1, math.min(target, vim.api.nvim_buf_line_count(0)))
    vim.cmd("normal! m'")
    vim.api.nvim_win_set_cursor(0, { target, 0 })
end

function Signs.setup()
    local group = vim.api.nvim_create_augroup('P4Signs', { clear = true })
    vim.api.nvim_create_autocmd('BufReadPost', {
        group = group,
        callback = function(args) Signs.attach(args.buf) end,
    })
    vim.api.nvim_create_autocmd({ 'BufWipeout', 'BufDelete' }, {
        group = group,
        callback = function(args) detach(args.buf) end,
    })

    -- In diff mode keep the built-in ]c/[c; these work everywhere else.
    vim.keymap.set('n', ']h', function() Signs.jump(1) end, { desc = 'P4: next change' })
    vim.keymap.set('n', '[h', function() Signs.jump(-1) end, { desc = 'P4: previous change' })
    vim.api.nvim_create_user_command('P4Signs', function() Signs.attach(vim.api.nvim_get_current_buf()) end, {})
end

return Signs

local fzf = require 'fzf'.fzf
require 'fzf'.default_options = {
    height = 30
}

require 'fzf'.default_options = {
  height = 30
}

local FzfCmds = {}

function FzfCmds.files()
    local command = 'fd -tf'

    coroutine.wrap(function()
        local results = fzf(command)
        if not results then return end
        local file = vim.fn.fnameescape(results[1])
        vim.cmd('e ' .. file)
    end)()
end

function FzfCmds.buffers()
    local buf_names = {}
    for _, buf_id in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_get_option(buf_id, 'buflisted') then
            local buf_name = vim.api.nvim_buf_get_name(buf_id)
            local filename = vim.fn.fnamemodify(buf_name, ':p:.')
            buf_names[#buf_names + 1] = string.format('%2d %s', buf_id, filename)
        end
    end

    coroutine.wrap(function()
        local results = fzf(buf_names)
        if not results then return end
        local buf_id = tonumber(string.match(results[1], '%d+'))
        vim.cmd('b ' .. buf_id)
    end)()
end

function FzfCmds.tags()
  local command = 'readtags -t tags -l'

	coroutine.wrap(function()
		local results = fzf(command, opts)
		if not results then return end

    local tokens={}
    for token in string.gmatch(results[1], "([^\t]+)") do
      table.insert(tokens, token)
    end

    local file = vim.fn.fnameescape(tokens[2])
		vim.cmd('e ' .. file)
	end)()
end

-- nvim-fzf runs fzf through cmd.exe on Windows, so arguments are quoted for cmd.
local function cmd_quote(s)
    return '"' .. s:gsub('"', '""') .. '"'
end

-- Jumps to a location, keeping the current position in the jumplist.
local function jump(file, lnum, col)
    vim.cmd("normal! m'")
    if vim.fn.fnamemodify(file, ':p') ~= vim.fn.expand('%:p') then
        vim.cmd.edit(vim.fn.fnameescape(file))
    end
    vim.api.nvim_win_set_cursor(0, { lnum, math.max(col - 1, 0) })
    vim.cmd('normal! zz')
end

-- Opens a single selection, or loads several into the quickfix list.
local function open_items(items, title)
    if #items == 1 then
        jump(items[1].filename, items[1].lnum, items[1].col)
    elseif #items > 1 then
        vim.fn.setqflist({}, ' ', { title = title, items = items })
        vim.cmd('copen')
        vim.cmd('cfirst')
    end
end

-- Tab selects several results and Ctrl-q selects all of them; either goes to the quickfix list.
local multi_args = '--multi --bind ctrl-q:select-all+accept'

-- Live grep: rg runs again on every keystroke. `query` is the initial search text.
function FzfCmds.live_grep(query)
    query = query or ''
    -- rg exits with 1 when nothing matches, which fzf reports as a failure; `cd .` succeeds in both bash and cmd.
    local rg = 'rg --column --line-number --no-heading --color=always --smart-case -- {q} || cd .'
    -- fzf runs the reload command with $SHELL (cmd.exe if unset) and quotes {q} to match.
    local args = table.concat({
        '--ansi', '--disabled', multi_args,
        '--prompt', cmd_quote('Grep> '),
        '--query', cmd_quote(query),
        '--bind', cmd_quote('start:reload:' .. rg),
        '--bind', cmd_quote('change:reload:' .. rg),
    }, ' ')

    coroutine.wrap(function()
        local results = fzf({}, args)
        if not results then return end
        local items = {}
        for _, line in ipairs(results) do
            local file, lnum, col, text = line:match('^(.-):(%d+):(%d+):(.*)$')
            if file then
                items[#items + 1] = { filename = file, lnum = tonumber(lnum), col = tonumber(col), text = text }
            end
        end
        open_items(items, 'Grep: ' .. query)
    end)()
end

-- Shows LSP locations (quickfix-style items from an on_list handler) in fzf.
local function pick_locations(prompt)
    return function(list)
        local items = list.items or {}
        if #items == 0 then
            vim.notify(prompt .. ': no results', vim.log.levels.INFO)
            return
        end
        local lines = {}
        for i, item in ipairs(items) do
            local file = vim.fn.fnamemodify(item.filename, ':.')
            lines[i] = string.format('%d\t%s:%d:%d: %s', i, file, item.lnum, item.col, vim.trim(item.text or ''))
        end
        local args = table.concat({
            multi_args, '--delimiter', cmd_quote('\t'), '--with-nth', '2..',
            '--prompt', cmd_quote(prompt .. '> '),
        }, ' ')

        coroutine.wrap(function()
            local results = fzf(lines, args)
            if not results then return end
            local selected = {}
            for _, line in ipairs(results) do
                selected[#selected + 1] = items[tonumber(line:match('^(%d+)\t'))]
            end
            open_items(selected, list.title or prompt)
        end)()
    end
end

function FzfCmds.lsp_references()
    vim.lsp.buf.references({ includeDeclaration = false }, { on_list = pick_locations('References') })
end

function FzfCmds.lsp_document_symbols()
    vim.lsp.buf.document_symbol({ on_list = pick_locations('Symbols') })
end

-- With no query, Neovim prompts for one.
function FzfCmds.lsp_workspace_symbols(query)
    vim.lsp.buf.workspace_symbol(query ~= '' and query or nil, { on_list = pick_locations('Workspace symbols') })
end

return FzfCmds

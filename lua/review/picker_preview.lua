-- The review picker's previews (:ReviewList): one Telescope previewer per
-- view, so Telescope's own cycle_previewers switches between them and keeps
-- the selection. Each entry's value is the comment; filename, lnum and lnend
-- are its file and the lines it covers now.
local M = {}

local scope = require('review.scope')
local store = require('review.store')
local utils = require('review.utils')
local edit = require('review.edit')
local search = require('review.picker_search')

-- Lines of code shown on each side of the comment's lines
local CONTEXT = 5
local ns = vim.api.nvim_create_namespace('review-picker-preview')

-- Lines first..last (clamped to the file) of `filename`: from its loaded
-- buffer when there is one, as the comment's position follows that buffer,
-- else from disk.
-- Returns: lines, first line number; nil when the file cannot be read
local function file_slice(filename, first, last)
  first = math.max(first, 1)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and not utils.is_special_buffer(b)
        and utils.files_match(vim.api.nvim_buf_get_name(b), filename) then
      return vim.api.nvim_buf_get_lines(b, first - 1, last, false), first
    end
  end
  local ok, lines = pcall(vim.fn.readfile, filename, '', last)
  if not ok then return nil end
  return vim.list_slice(lines, first), first
end

-- Syntax-highlight `code` (lines from `filename`) shown in `bufnr` from row
-- `row`, each line after `indent` bytes of line number. Uses the
-- filetype's treesitter highlights; without a parser it stays plain.
local function highlight_code(bufnr, row, indent, code, filename)
  local ft = vim.filetype.match({ filename = filename })
  local lang = ft and vim.treesitter.language.get_lang(ft)
  if not lang then return end
  local source = table.concat(code, '\n')
  local ok, parser = pcall(vim.treesitter.get_string_parser, source, lang)
  if not ok then return end
  local qok, query = pcall(vim.treesitter.query.get, lang, 'highlights')
  if not qok or not query then return end
  local tree = parser:parse()[1]
  for id, node in query:iter_captures(tree:root(), source, 0, -1) do
    local sr, sc, er, ec = node:range()
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, row + sr, indent + sc, {
      end_row = row + er, end_col = indent + ec,
      hl_group = '@' .. query.captures[id] .. '.' .. lang,
    })
  end
end

-- What the preview of comment `c` (lines lnum..end_lnum) shows above the
-- code or alone: where it is, whether it is outdated, and its whole thread,
-- wrapped to `width`, with the words of `prompt` marked in the thread as
-- the picker's rows mark them.
-- Returns: lines, { [row] = highlight group } for whole-line highlights,
-- { { row, start, finish } } for the prompt's words (1-based inclusive
-- byte columns)
local function thread_part(c, lnum, end_lnum, width, prompt)
  local where = vim.fn.fnamemodify(c.filename, ':.') .. ':' .. lnum
  if end_lnum > lnum then where = where .. '-' .. end_lnum end
  local lines, hls = { where }, { [0] = 'Directory' }
  if store.is_outdated(c) then
    table.insert(lines, edit.OUTDATED_NOTE)
    hls[#lines - 1] = 'WarningMsg'
  end
  table.insert(lines, '')
  local matches = {}
  edit.mark_seen(c)
  for _, line in ipairs(edit.thread_lines(c, width)) do
    table.insert(lines, line)
    for _, s in ipairs(search.spans(prompt, line)) do
      table.insert(matches, { #lines - 1, s.start, s.finish })
    end
  end
  return lines, hls, matches
end

-- Replace preview buffer `bufnr`'s text with `lines`, highlighting the
-- whole rows in `hls` ({ [row] = group }) and the prompt's words at
-- `matches` (see thread_part)
local function show(bufnr, lines, hls, matches)
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  for row, group in pairs(hls) do
    vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { line_hl_group = group })
  end
  for _, m in ipairs(matches) do
    vim.api.nvim_buf_set_extmark(bufnr, ns, m[1], m[2] - 1, { end_col = m[3], hl_group = 'TelescopeMatching' })
  end
end

-- The selected comment's thread alone
local function thread_view(bufnr, width, entry, prompt)
  show(bufnr, thread_part(entry.value, entry.lnum, entry.lnend, width, prompt))
end

-- The selected comment's thread above the code it covers, with CONTEXT
-- lines around, numbered and its own lines marked
local function thread_and_code_view(bufnr, width, entry, prompt)
  local c, lnum, end_lnum = entry.value, entry.lnum, entry.lnend
  local lines, hls, matches = thread_part(c, lnum, end_lnum, width, prompt)
  table.insert(lines, '')
  table.insert(lines, string.rep('─', width))
  hls[#lines - 1] = 'NonText'
  local code, first = file_slice(c.filename, lnum - CONTEXT, end_lnum + CONTEXT)
  if not code then
    table.insert(lines, 'Cannot read ' .. c.filename)
    hls[#lines - 1] = 'ErrorMsg'
    show(bufnr, lines, hls, matches)
    return
  end
  local code_row = #lines
  local digits = #tostring(first + #code - 1)
  for i, text in ipairs(code) do
    table.insert(lines, string.format('%' .. digits .. 'd  ', first + i - 1) .. text)
  end
  show(bufnr, lines, hls, matches)
  for i = 1, #code do
    local n = first + i - 1
    local mine = n >= lnum and n <= end_lnum
    vim.api.nvim_buf_set_extmark(bufnr, ns, code_row + i - 1, 0, {
      end_col = digits,
      hl_group = mine and 'CursorLineNr' or 'LineNr',
      line_hl_group = mine and 'TelescopePreviewLine' or nil,
    })
  end
  highlight_code(bufnr, code_row, digits + 2, code, c.filename)
end

-- A previewer titled `title` filling its buffer with view(bufnr, width,
-- entry, prompt) for the selected entry, run in the picker's scope `sc`
-- (see scope.lua): the entry's comment is of that review, whatever the cwd
-- is by now. Telescope previews again after every sort, so the marked words
-- follow the prompt.
local function previewer(previewers, sc, title, view)
  return previewers.new_buffer_previewer({
    title = title,
    define_preview = function(self, entry, status)
      scope.run(sc, view, self.state.bufnr, vim.api.nvim_win_get_width(self.state.winid), entry,
        status.picker:_get_prompt())
    end,
  })
end

-- The picker's previewers, in cycle order: the thread with the code around
-- it, the whole file (Telescope's grep previewer, from `conf`, at the
-- comment's lines), the thread alone; the threads of the review of the
-- captured scope `sc`
function M.previewers(conf, sc)
  local previewers = require('telescope.previewers')
  return {
    previewer(previewers, sc, 'Comment and code', thread_and_code_view),
    conf.grep_previewer({}),
    previewer(previewers, sc, 'Comment', thread_view),
  }
end

return M

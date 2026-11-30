-- The float a comment's text is written in. A target says what the text is
-- for: what the buffer is called, what it starts with, and how it is saved.
-- The composer never reads or changes the review itself; the target's write
-- does.
--
-- A target is a table with:
--   name     the buffer's name
--   lines    the starting lines (default: one empty line)
--   title    the float's title, or function(kind) -> title (default: the
--            upper-cased kind)
--   kind     optional: a comment type shown in the title and stepped by the
--            cycle keys; passed on to `write`
--   subject  what is being saved, for messages ('the comment'), or
--            function(kind) -> subject
--   verb     what is done to it ('edited'), for messages
--   draft    optional: keep the text of a float closed with changed text as
--            the draft for `name`, and start the next float of that name
--            with it; a save clears it
--   write    function(text, kind) -> 'saved' | 'unchanged' | 'gone', message
--            (optional, printed, except after 'gone', which keeps the text
--            and warns), or nil and a reason (a string, optional)
local M = {}

local config = require('review.config')
local utils = require('review.utils')
local jump = require('review.jump')

-- The reason given for a refused change that names none
local UNCHANGED = 'the review could not be changed'

-- Text typed in a float that was closed or refused, by buffer name: the
-- next float with that name may start with it. Not logged, so it is gone
-- after a restart.
local drafts = {}

-- The draft kept for the buffer `name`, or nil
function M.get_draft(name)
  return drafts[name]
end

-- Keep `text` as the draft for `name`
function M.keep_draft(name, text)
  drafts[name] = text
end

-- Drop the draft for `name`
function M.clear_draft(name)
  drafts[name] = nil
end

-- Keep text the user typed for a change that failed, in the unnamed register
function M.keep(text)
  vim.fn.setreg('"', text)
end

-- Keep `text` and warn that `subject` was not `verb`ed, with the reason
function M.keep_and_warn(subject, verb, text, reason)
  M.keep(text)
  vim.notify('review: ' .. subject .. ' was not ' .. verb .. ' (' .. (reason or UNCHANGED)
    .. '); the text is in register "', vim.log.levels.WARN)
end

-- What the target's messages call what is being saved, for `kind`
local function subject_of(target, kind)
  if type(target.subject) == 'function' then return target.subject(kind) end
  return target.subject
end

-- Run the target's write on `text`. Returns whether the float may close:
-- true after a save, nothing to change, or a comment that is gone (a save's
-- message is printed, after `close` when given; a gone comment keeps the text
-- and warns, before `close`); false after a refusal, which keeps the text and
-- warns.
function M.submit(target, text, kind, close)
  local result, msg = target.write(text, kind)
  if result == nil then
    -- The float stays open: with the register, the only copy of the text
    M.keep_and_warn(subject_of(target, kind), target.verb, text, msg)
    return false
  end
  if result == 'gone' then
    -- Kept before the float closes, so the close does not warn again
    M.keep_and_warn(subject_of(target, kind), target.verb, text, 'the comment no longer exists')
    if close then close() end
    return true
  end
  if close then close() end
  if msg and msg ~= '' then print(msg) end
  return true
end

-- The float's title: the type it will save
local function kind_title(kind)
  return ' ' .. tostring(kind or '?'):upper() .. ' '
end

-- The float's footer: its keys, the type keys only when mapped and used
local function footer(has_kind)
  local keymaps = config.options.keymaps or {}
  local cycle = {}
  if has_kind then
    if keymaps.cycle_next then table.insert(cycle, keymaps.cycle_next) end
    if keymaps.cycle_previous then table.insert(cycle, keymaps.cycle_previous) end
  end
  local text = ' <CR> save · q cancel '
  if #cycle > 0 then text = text .. '· ' .. table.concat(cycle, '/') .. ' type ' end
  return text
end

-- The text of `lines` as a save takes it: trailing blank lines dropped, the
-- lines joined by breaks ('' when nothing is left)
local function trim_text(lines)
  local n = #lines
  while n > 0 and lines[n]:match('^%s*$') do n = n - 1 end
  return table.concat(lines, '\n', 1, n)
end

-- The buffer M.open is deleting to make a new one of the same name: its
-- close is not the user's, so it keeps nothing
local replacing

-- Open `target`'s float: an entered scratch float holding its lines, one
-- buffer line per line. <CR> or :w saves the text (and the type the title
-- shows, when the target has a kind); q or <Esc> closes it without saving.
-- The cycle keys step the type shown. A refused save keeps the float open.
-- Closing it any way but a save (q, <Esc>, :q!, ...) with changed text keeps
-- the text and warns.
function M.open(target)
  -- One float at a time: the view float goes
  jump.close_float()

  local name = target.name
  -- By exact name: bufnr() would also take a unique partial match
  local existing
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b) == name then existing = b break end
  end
  if existing then
    -- Already being edited (left with <C-w>p): go back to it
    local existing_win = vim.fn.bufwinid(existing)
    if existing_win ~= -1 then
      vim.api.nvim_set_current_win(existing_win)
      return
    end
    replacing = existing
    vim.api.nvim_buf_delete(existing, { force = true })
    replacing = nil
  end

  local lines = target.lines or { '' }
  local draft = target.draft and M.get_draft(name)
  if draft then lines = vim.split(draft, '\n', { plain = true }) end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].buftype = 'acwrite'
  vim.api.nvim_buf_set_name(buf, name)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false

  -- The text last saved or kept (or the one the float opened with): closing
  -- the float with any other non-empty text keeps it
  local settled = trim_text(lines)

  local pending_kind = target.kind
  local has_kind = target.kind ~= nil
  local function title()
    if type(target.title) == 'function' then return target.title(pending_kind) end
    return target.title or kind_title(pending_kind)
  end
  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'cursor', row = 1, col = 0,
    width = math.min(80, vim.o.columns - 4),
    height = math.max(3, math.min(15, #lines)),
    style = 'minimal', border = 'rounded',
    title = title(),
    footer = footer(has_kind),
  })
  vim.wo[win].wrap = true

  local function close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end

  -- Submit the float's text and pending type. `close_first` is given to
  -- submit. Returns whether the float may close.
  local function save(close_first)
    local text = trim_text(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    if text == '' then
      print('Comment text is empty (q to cancel)')
      return false
    end
    -- Settled before the write: whatever it does, the text is saved or kept,
    -- so the close that follows does not warn
    settled = text
    -- A closable float is not modified, so :wq still quits
    local modified = vim.bo[buf].modified
    vim.bo[buf].modified = false
    local ok = M.submit(target, text, pending_kind, close_first)
    if target.draft then
      -- A save is done with the text; a refusal leaves it as the draft
      if ok then M.clear_draft(name) else M.keep_draft(name, text) end
    end
    if not ok and vim.api.nvim_buf_is_valid(buf) then vim.bo[buf].modified = modified end
    return ok
  end

  -- <CR>: save and close now, before the message
  local function save_and_close()
    save(close)
  end

  -- :w (and :wq, :x): the write is still running, and :wq/:x quit the current
  -- window once it returns. Closing the float here would make that the code
  -- window, so the close waits until the write is done; after :wq/:x the
  -- float is already gone and it does nothing.
  local function save_on_write()
    if save() then vim.schedule(close) end
  end

  -- The window going by any means (q, <Esc>, :q!, :close, <C-w>o, ...) wipes
  -- the buffer: keep text changed since it was settled
  vim.api.nvim_create_autocmd('BufWipeout', {
    buffer = buf,
    once = true,
    callback = function()
      if replacing == buf then return end
      local text = trim_text(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
      if text == '' then
        -- Emptied: nothing to keep, and no older draft to offer again
        if target.draft then M.clear_draft(name) end
      elseif text ~= settled then
        if target.draft then M.keep_draft(name, text) end
        M.keep_and_warn(subject_of(target, pending_kind), target.verb, text, 'cancelled')
      end
    end,
  })

  -- Step the pending type through the configured ones. A kind no longer
  -- configured sits just before the first: next goes to the first type,
  -- previous to the last.
  local function step(dir)
    local types = utils.get_comment_types()
    if #types == 0 then return end
    local idx = 0
    for i, t in ipairs(types) do
      if t == pending_kind then idx = i break end
    end
    if dir > 0 then
      pending_kind = types[idx % #types + 1]
    else
      pending_kind = types[idx <= 1 and #types or idx - 1]
    end
    -- Title only: a full config round-trip would re-anchor the float to the
    -- cursor inside it
    vim.api.nvim_win_set_config(win, { title = title() })
  end

  vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = buf, callback = save_on_write })
  local function map(lhs, fn, desc)
    vim.keymap.set('n', lhs, fn, { buffer = buf, nowait = true, silent = true, desc = desc })
  end
  map('<CR>', save_and_close, 'Save the comment')
  map('q', close, 'Close without saving')
  map('<Esc>', close, 'Close without saving')
  if has_kind then
    local keymaps = config.options.keymaps or {}
    if keymaps.cycle_next then map(keymaps.cycle_next, function() step(1) end, 'Next comment type') end
    if keymaps.cycle_previous then map(keymaps.cycle_previous, function() step(-1) end, 'Previous comment type') end
  end
end

return M

-- Moving between comments and accepting where outdated ones are now:
-- jump_comment and reanchor.
local M = {}

local utils = require('review.utils')
local scope = require('review.scope')
local store = require('review.store')
local location = require('review.store.location')
local context = require('review.context')
local track = require('review.track')
local edit = require('review.edit')

-- The comment to jump to from the current buffer, in the current scope's
-- review: the next (direction 1) or previous (direction -1) across all
-- files, ordered by file then line, wrapping around at the ends.
-- Returns: the comment, the line to open it at, and whether its file is
-- another than the current one; nil when there is no comment
local function find_target(direction)
  local all = store.all()
  if #all == 0 then
    print('No review comments')
    return
  end
  -- Where each comment is now, read from the originals (the copies below
  -- are renamed, so they are never passed to the store)
  local line_of = {}
  for _, c in ipairs(all) do line_of[c.id] = (store.range(c)) end
  local sorted = vim.deepcopy(all)

  -- Name every comment on this file (however its path is spelled, e.g.
  -- through a symlink) by the first comment's spelling of it, so they order
  -- and compare as one file. `sorted` is a copy, so renaming is safe.
  local file = vim.fn.fnamemodify(utils.get_real_filepath(), ':p')
  local canonical
  for _, c in ipairs(sorted) do
    if utils.files_match(c.filename, file) then
      canonical = canonical or c.filename
      c.filename = canonical
    end
  end
  file = canonical or file

  -- In a diff buffer, comments on the file it shows sit where signs and view
  -- put them (their anchor's lines in this revision); those this revision
  -- does not show are skipped. Other files keep store.range, since the jump
  -- opens the real file.
  if utils.is_special_buffer(0) then
    local shown = {}
    for _, c in ipairs(sorted) do
      if c.filename == file then line_of[c.id] = (utils.range_in(c, 0)) end
      if line_of[c.id] then table.insert(shown, c) end
    end
    sorted = shown
    if #sorted == 0 then
      print('No review comments')
      return
    end
  end

  table.sort(sorted, function(a, b)
    if a.filename ~= b.filename then return a.filename < b.filename end
    return line_of[a.id] < line_of[b.id]
  end)
  local line = vim.fn.line('.')
  local function is_after(c)
    if c.filename ~= file then return c.filename > file end
    return line_of[c.id] > line
  end
  local function is_before(c)
    if c.filename ~= file then return c.filename < file end
    return line_of[c.id] < line
  end

  local target
  if direction > 0 then
    for _, c in ipairs(sorted) do
      if is_after(c) then target = c break end
    end
    target = target or sorted[1]
  else
    for i = #sorted, 1, -1 do
      if is_before(sorted[i]) then target = sorted[i] break end
    end
    target = target or sorted[#sorted]
  end

  return target, line_of[target.id], target.filename ~= file
end

-- Jump to the next (direction 1) or previous (direction -1) comment across
-- all files of the review of the current file (see scope.lua), ordered by
-- file then line, wrapping around at the ends
function M.jump_comment(direction)
  local sc = scope.for_command()
  if not sc then return end
  local target, lnum, edit_file = scope.run(sc, find_target, direction)
  if target then M.open_comment(target, lnum, edit_file) end
end

-- Open comment `c` at line `lnum` (clamped to the buffer) with its preview:
-- first `:edit` its file when `edit` is true.
function M.open_comment(c, lnum, edit_file)
  if edit_file then vim.cmd('edit ' .. vim.fn.fnameescape(c.filename)) end
  -- The file may have shrunk since the comment was made
  lnum = math.max(1, math.min(lnum, vim.api.nvim_buf_line_count(0)))
  vim.api.nvim_win_set_cursor(0, { lnum, 0 })
  -- Open the float once the jump has settled: the main loop dispatches the
  -- jump's CursorMoved after this returns, which would close a float opened
  -- now. Skip it if the cursor has gone elsewhere by then.
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  vim.schedule(function()
    if vim.api.nvim_get_current_win() == win and vim.api.nvim_get_current_buf() == buf
      and vim.fn.line('.') == lnum then
      edit.view_comment()
    end
  end)
end

-- Re-anchor the outdated comments covering the current line of `file`, the
-- name of file buffer `bufnr`, in the review of its file: run in its scope
-- (see M.reanchor). Accept where they are now: re-anchor each to the
-- buffer's content as it is (unsaved edits included, as when adding a
-- comment), making it current. One update event per comment; nothing is
-- logged when no outdated comment covers the line.
local function reanchor_file(bufnr, file)
  local line = vim.fn.line('.')
  local changes, found = {}, 0
  -- The buffer's content, read and snapshotted once for every comment
  -- re-anchored; false once the snapshot failed (warned about once)
  local snap
  -- One location for the snapshot and the update events naming it
  local n = store.with_location(function()
    for _, c in ipairs(store.all()) do
      local lnum, end_lnum = store.range(c)
      if lnum <= line and end_lnum >= line and utils.files_match(c.filename, file) then
        found = found + 1
        if store.is_outdated(c) and snap ~= false then
          if snap == nil then
            local ok, case, why = location.committable(file)
            if not ok then
              vim.notify('review: not re-anchoring ' .. location.why_not(file, case, why),
                vim.log.levels.WARN)
              return nil
            end
            local err
            snap, err = context.snapshot_buffer(bufnr)
            if err then
              vim.notify('review: snapshot not saved, comments not re-anchored: '
                .. tostring(err), vim.log.levels.WARN)
              snap = false
            end
          end
          if snap then
            table.insert(changes, { id = c.id, anchor = context.anchor(lnum, end_lnum, snap) })
          end
        end
      end
    end

    if #changes == 0 then
      vim.notify(found == 0 and 'review: no comment on this line'
        or 'review: no outdated comment on this line', vim.log.levels.INFO)
      return nil
    end
    return store.update(changes)
  end)
  if not n then return end
  -- The tracking extmark still holds the outdated position (or is invalid,
  -- if the whole range was deleted): place it again from the new anchor
  for _, ch in ipairs(changes) do track.forget(ch.id) end
  track.relocate_buffer(bufnr, store.all())
  store.refresh()
  vim.notify(string.format('review: re-anchored %d comment%s', n, n == 1 and '' or 's'),
    vim.log.levels.INFO)
end

-- :ReviewReanchor: the buffer must be the file itself; its review is the
-- file's own (see scope.lua), chosen here
function M.reanchor()
  local bufnr = vim.api.nvim_get_current_buf()
  if vim.bo[bufnr].buftype ~= '' or utils.is_special_buffer(bufnr)
      or vim.api.nvim_buf_get_name(bufnr) == '' then
    vim.notify('review: re-anchor from the file itself, not a diff or special buffer',
      vim.log.levels.WARN)
    return
  end
  local file = vim.api.nvim_buf_get_name(bufnr)
  local sc = scope.for_action(file)
  if not sc then return end
  scope.run(sc, reanchor_file, bufnr, file)
end

return M

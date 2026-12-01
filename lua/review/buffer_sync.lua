-- Keeping comments in step with a file's buffer: relocating them when the
-- file is read or reloaded, and writing their anchors back when it is saved.
local M = {}

local scope = require('review.scope')
local utils = require('review.utils')
local location = require('review.store.location')
local store = require('review.store')
local context = require('review.context')
local track = require('review.track')
local signs = require('review.signs')

-- Whether `bufnr` holds a real file (not a diff buffer or a special one)
local function is_file_buffer(bufnr)
  return vim.bo[bufnr].buftype == '' and not utils.is_special_buffer(bufnr)
    and vim.api.nvim_buf_get_name(bufnr) ~= ''
end

-- The file in `bufnr` was read or reloaded from disk (`event`): relocate its
-- comments, in its file's review (see scope.lua), from its content (never
-- from a diff buffer, which holds an old revision). Positions are kept in
-- memory only; nothing is logged here (anchors are written back only when
-- the file is saved, see write_back).
local function relocate_buffer(bufnr)
  if vim.bo[bufnr].buftype ~= '' or utils.is_special_buffer(bufnr) then return end
  local sc = scope.for_buffer(bufnr)
  if not sc then return end
  scope.run(sc, function()
    local comments = store.all()
    local moved_here = track.relocate_buffer(bufnr, comments)
    -- Relocation moves only this buffer's comments: redraw its signs now
    local name = utils.get_real_filepath(bufnr)
    if name ~= '' then signs.draw(bufnr, name, store.in_file(utils.path_key(name))) end
    if moved_here then store.refresh() end
  end)
end

-- Whether `p`, comment `c`'s pos, names other lines, or another version
-- of its file, than its anchor
local function moved(c, p)
  local a = c.anchor or {}
  return p.sha ~= a.sha or p.lnum ~= a.lnum or p.end_lnum ~= a.end_lnum
end

-- The file in `bufnr` was saved (as `file`, the written file): re-anchor its
-- current and shifted comments to the saved content, one update event per
-- comment whose anchor changed, so they reopen where they are now. Positions
-- are first recomputed by diffing each anchor's snapshot against the saved
-- content (an edit inside a range makes it outdated, which the tracking
-- extmark alone would not); outdated comments keep their anchor. Signs and
-- pickers are redrawn when a position changed, or when any comment is
-- outdated (an in-place edit may have been cached as outdated before the
-- save, so the relocation sees no change). A write of part of the buffer, or to another
-- file, is ignored: the anchors would name content the file doesn't have.
local function rewrite_anchors(bufnr, name)
  -- A comment with a snapshot is relocated by diffing it against the saved
  -- content; one with none (from before anchors) can't be diffed, and its
  -- tracking extmark says where it is now
  local relocated, outdated
  -- One location for the snapshot and the update events naming it
  local updated = store.with_location(function()
    local mine, snapshotted = {}, {}
    for _, c in ipairs(store.all()) do
      if utils.files_match(c.filename, name) then
        table.insert(mine, c)
        if c.anchor and c.anchor.sha then table.insert(snapshotted, c) end
      end
    end
    relocated = track.relocate_buffer(bufnr, snapshotted)

    local changes = {}
    -- The saved content, read and snapshotted once for every comment anchored
    local snap
    for _, c in ipairs(mine) do
      local p = store.pos(c)
      if p and p.state == 'outdated' then outdated = true end
      if p and p.state ~= 'outdated' and moved(c, p) then
        if not snap then
          -- A copy of a file the tracked review must not hold is not written
          -- (silently: the comments stay where their earlier snapshot puts them)
          if not location.committable(name) then break end
          local err
          snap, err = context.snapshot_buffer(bufnr)
          if err then
            vim.notify('review: snapshot not saved, comment anchors not updated: '
              .. tostring(err), vim.log.levels.WARN)
            break
          end
        end
        table.insert(changes, { id = c.id, anchor = context.anchor(p.lnum, p.end_lnum, snap) })
      end
    end

    return #changes > 0 and (store.update(changes) or 0) > 0
  end)

  if updated then
    -- Place the marks from the new anchors (a changed anchor is relocated
    -- afresh, see track.relocate_buffer), then redraw
    track.relocate_buffer(bufnr, store.all())
    store.refresh()
  elseif relocated or outdated then
    store.refresh()
  end
end

-- The file in `bufnr` was saved (as `file`, the written file): rewrite_anchors
-- in its file's review, chosen from the buffer (see scope.lua). A file whose
-- review git cannot name is left alone.
local function write_back(bufnr, file)
  if not is_file_buffer(bufnr) or vim.bo[bufnr].modified then return end
  local name = vim.api.nvim_buf_get_name(bufnr)
  if vim.fn.fnamemodify(file, ':p') ~= vim.fn.fnamemodify(name, ':p') then return end
  -- A range write (':1,5w!') fires FileWritePost, not BufWritePost, so
  -- write_back never sees one
  local sc = scope.for_buffer(bufnr)
  if not sc then return end
  scope.run(sc, rewrite_anchors, bufnr, name)
end

M.relocate_buffer = relocate_buffer
M.write_back = write_back

return M

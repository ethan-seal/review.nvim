-- Sign and extmark drawing for the review's comments, and the caches that
-- decide when a buffer needs redrawing. The drawing itself is
-- utils.refresh_buffer_signs, always looked up on utils at call time.
local M = {}

local scope = require('review.scope')
local utils = require('review.utils')
local store = require('review.store')
local track = require('review.track')

-- { tick, events } of each buffer when its signs were last drawn: its
-- b:changedtick and the journal (events dir) they were drawn from, so
-- BufEnter only redraws a buffer that changed since, or whose review is
-- another's now
local drawn_at = {}

-- The pending TextChanged redraw of each buffer: a generation number, so
-- only the last of a burst of changes redraws (see schedule_redraw)
local redraw_gen = {}
local REDRAW_DELAY = 150

-- Draw the signs of `comments` in `bufnr`, which shows file `name`. Called
-- in the scope of the file's review (scope.run), whose positions it reads
-- and whose journal it records as the drawn one. The positions of a real
-- file's comments are read once for the whole file; a diff buffer places
-- each comment itself (see utils.range_in).
function M.draw(bufnr, name, comments)
  local positions = not utils.is_special_buffer(bufnr) and track.positions(name) or nil
  utils.refresh_buffer_signs(bufnr, name, comments, positions)
  drawn_at[bufnr] = { tick = vim.api.nvim_buf_get_changedtick(bufnr), events = store.events_dir() }
end

-- Whether `buf`'s signs are drawn from the current review at its current
-- content (in the scope of its file)
local function is_drawn(buf)
  local d = drawn_at[buf]
  return d ~= nil and d.tick == vim.api.nvim_buf_get_changedtick(buf) and d.events == store.events_dir()
end

-- Redraw signs in every loaded buffer, each from its own file's review (see
-- scope.lua), and drop the tracking extmarks of that review's comments that
-- are gone: a review's tracking is pruned from its own comments only, never
-- another's. Called when any shown review's comments changed. The cwd's
-- review is as it was last synced; another review is read first (its
-- comments are not rendered by its own sync).
-- Each buffer is given only the comments on its file (the store's path
-- index, by path_key as files_match compares), so the pass is not
-- comments x buffers. A buffer whose review is unknown (git gave no answer)
-- keeps its signs.
function M.refresh_all()
  local order, groups = { scope.cwd }, { [scope.cwd] = {} }
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) then
      local sc, name = scope.for_buffer(bufnr)
      if sc and name ~= '' then
        local group = groups[sc]
        if not group then
          group = {}
          groups[sc] = group
          table.insert(order, sc)
        end
        table.insert(group, { bufnr, name })
      end
    end
  end
  track.batch(function()
    for _, sc in ipairs(order) do
      scope.run(sc, function()
        scope.load(sc)
        track.prune(store.loaded())
        for _, b in ipairs(groups[sc]) do
          M.draw(b[1], b[2], store.in_file(utils.path_key(b[2])))
        end
      end)
    end
  end)
end

-- Draw the signs of the live comments on `name` in `bufnr`, from its file's
-- review. Syncs first. opts: as for store.all
function M.draw_file(bufnr, name, opts)
  local sc = scope.for_buffer(bufnr)
  if not sc then return end
  scope.run(sc, function()
    store.all(opts)
    M.draw(bufnr, name, store.in_file(utils.path_key(name)))
  end)
end

-- Buffer `buf` (showing `file`) was entered: sync its file's review, then
-- redraw its signs only if it changed since they were last drawn (or was
-- drawn from another review) (opts: as for store.all)
function M.on_buf_enter(buf, file, opts)
  local sc = scope.for_buffer(buf)
  if not sc then return end
  scope.run(sc, function()
    store.all(opts)
    if not is_drawn(buf) then
      M.draw(buf, file, store.in_file(utils.path_key(file)))
    end
  end)
end

-- Buffer `buf` changed: redraw its signs once edits pause
function M.schedule_redraw(buf)
  local gen = (redraw_gen[buf] or 0) + 1
  redraw_gen[buf] = gen
  vim.defer_fn(function()
    if redraw_gen[buf] ~= gen or not vim.api.nvim_buf_is_loaded(buf) then return end
    redraw_gen[buf] = nil
    local file = utils.get_real_filepath(buf)
    if file == '' then return end
    local sc = scope.for_buffer(buf)
    if not sc then return end
    scope.run(sc, function()
      if is_drawn(buf) then return end
      store.all()
      M.draw(buf, file, store.in_file(utils.path_key(file)))
    end)
  end, REDRAW_DELAY)
end

-- Buffer `buf` was wiped out: drop what is cached for it
function M.forget(buf)
  drawn_at[buf] = nil
  redraw_gen[buf] = nil
end

return M

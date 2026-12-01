-- Refreshing an open review picker (:ReviewList, :ReviewTrash) in place: the
-- prompt is kept, and once the new rows have sorted the selection moves to
-- the nearest surviving row. A picker follows the review it was opened on
-- (see follow).
local M = {}

local scope = require('review.scope')
local store = require('review.store')

-- Make `picker` refreshable. Call once, after the picker is made and before
-- it is found.
-- id_of(entry): the id of a row, when a refresh should keep the selected id
-- (the row of that id, if it is still listed, wins); without it the refresh
-- keeps the selected row's position.
-- Returns refresh(finder): replace the picker's rows with `finder`'s, keeping
-- the prompt; the row selected afterwards is the one of the old selection's
-- id, or else the row now at its position (the last shown row when it was
-- the last).
function M.bind(picker, id_of)
  -- What to select once the next refresh has sorted: { id, index }
  local target

  picker:register_completion_callback(function(self)
    if not target then return end
    local want = target
    target = nil
    local n, found = 0, nil
    for entry in self.manager:iter() do
      n = n + 1
      if want.id ~= nil and id_of(entry) == want.id then found = n end
    end
    if n == 0 then return end
    -- Rows past max_results are not shown; Telescope's scroller would wrap
    -- them to the other end of the list
    local max = self.max_results or n
    local idx = (found and found <= max) and found or math.min(want.index, n, max)
    self:set_selection(self:get_row(idx))
  end)

  return function(finder)
    local sel = id_of and picker:get_selection()
    local row = picker:get_selection_row()
    target = { id = sel and id_of(sel) or nil, index = row and picker:get_index(row) or 1 }
    picker:refresh(finder, { reset_prompt = false })
  end
end

-- Keep the open picker whose prompt buffer is `bufnr` on the review of
-- captured scope `sc` (scope.lua): hold the review for background sync, and
-- call redraw() on the next event-loop turn after any change to that
-- journal, however many came meanwhile. Closing the picker (its prompt
-- buffer unloading) releases both, and a redraw queued before then does
-- nothing. redraw() must read the review through scope.run(sc, ...).
-- Returns: queue(), asking for such a redraw (a picker's own action, such
-- as a restore, whose change it is told of anyway when it is made in `sc`)
function M.follow(sc, bufnr, redraw)
  local closed, queued = false, false
  local function queue()
    if queued then return end
    queued = true
    vim.schedule(function()
      queued = false
      if closed or not vim.api.nvim_buf_is_valid(bufnr) then return end
      redraw()
    end)
  end
  local release = scope.hold(sc)
  local unsubscribe = store.subscribe(queue, sc.loc.events)
  vim.api.nvim_create_autocmd('BufUnload', {
    buffer = bufnr,
    once = true,
    callback = function()
      closed = true
      unsubscribe()
      release()
    end,
  })
  return queue
end

return M

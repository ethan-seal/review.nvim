-- The review trash: its rows and its Telescope picker
local M = {}

local function first_line(s)
  return (tostring(s or ''):match('^[^\n]*'))
end

-- One row per entry of store.trash_list()/trash_entries(), in their order:
-- { id, journal, filename, lnum, text } where text is
-- `<time> delete|clear <TYPE>: <first line of body> [<id>]` (time `?` when
-- the removal has no numeric ts)
function M.rows(list)
  local out = {}
  for _, t in ipairs(list) do
    local c = t.comment
    -- Where it was: its anchor, not store.range(), which would place a
    -- tracking mark for a comment that is not live
    local lnum = tonumber(type(c.anchor) == 'table' and c.anchor.lnum or c.lnum) or 1
    local time = type(t.ts) == 'number' and os.date('%Y-%m-%d %H:%M', math.floor(t.ts / 1000)) or '?'
    table.insert(out, {
      id = t.id,
      journal = t.journal,
      filename = c.filename,
      lnum = lnum,
      text = string.format('%s %s %s: %s [%s]', time, t.op, tostring(c.kind or 'note'):upper(),
        first_line(c.body), t.id),
    })
  end
  return out
end

-- Open the `Review trash` picker on `list` (store.trash_list()), with `t`
-- the Telescope modules { pickers, finders, conf, actions, action_state }.
-- Enter calls restore(id) and keeps the picker open. While open, every change
-- to the review redraws it on the next event-loop turn from
-- store.trash_entries() (no further sync), keeping the prompt and the
-- selected id, or the row nearest the old selection when that id is gone.
function M.pick(t, list, restore)
  local store = require('quickfix-review.store')
  local picker, prompt_bufnr, unsubscribe
  local queued = false
  -- What to select once the next refresh has sorted: { id, index }
  local target

  local function finder(entries)
    return t.finders.new_table({
      results = M.rows(entries),
      entry_maker = function(r)
        local text = string.format('%s:%d: %s', vim.fn.fnamemodify(r.filename or '', ':.'), r.lnum, r.text)
        return { value = r.id, display = text, ordinal = text, filename = r.filename, lnum = r.lnum,
          journal = r.journal }
      end,
    })
  end
  local function is_open()
    return prompt_bufnr ~= nil and vim.api.nvim_buf_is_valid(prompt_bufnr)
  end
  local function redraw()
    if queued then return end
    queued = true
    vim.schedule(function()
      queued = false
      if not is_open() then return end
      local sel = picker:get_selection()
      local row = picker:get_selection_row()
      target = { id = sel and sel.value, index = row and picker:get_index(row) or 1 }
      picker:refresh(finder(store.trash_entries()), { reset_prompt = false })
    end)
  end

  picker = t.pickers.new({}, {
    prompt_title = 'Review trash',
    finder = finder(list),
    sorter = t.conf.generic_sorter({}),
    previewer = t.conf.grep_previewer({}),
    attach_mappings = function(bufnr)
      prompt_bufnr = bufnr
      unsubscribe = store.subscribe(redraw)
      vim.api.nvim_create_autocmd('BufUnload', {
        buffer = bufnr,
        once = true,
        callback = function() unsubscribe() end,
      })
      t.actions.select_default:replace(function()
        local entry = t.action_state.get_selected_entry()
        if entry then
          if entry.journal ~= store.events_dir() then
            -- A row of the review before the project changed: load the
            -- current one and let the user choose again from it
            store.trash_list()
          else
            restore(entry.value)
          end
        end
        redraw()
      end)
      return true
    end,
  })
  picker:register_completion_callback(function(self)
    if not target then return end
    local want = target
    target = nil
    local n, found = 0, nil
    for entry in self.manager:iter() do
      n = n + 1
      if entry.value == want.id then found = n end
    end
    if n == 0 then return end
    -- Rows past max_results are not shown; Telescope's scroller would wrap
    -- them to the other end of the list
    local max = self.max_results or n
    local idx = (found and found <= max) and found or math.min(want.index, n, max)
    self:set_selection(self:get_row(idx))
  end)
  picker:find()
end

return M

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
-- selected id, or the row nearest the old selection when that id is gone
-- (see picker_refresh).
function M.pick(t, list, restore)
  local store = require('review.store')
  local picker, prompt_bufnr, unsubscribe, refresh
  local queued = false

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
      refresh(finder(store.trash_entries()))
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
  refresh = require('review.picker_refresh').bind(picker, function(entry) return entry.value end)
  picker:find()
end

return M

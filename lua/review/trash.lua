-- The review trash: its rows and its Telescope picker
local M = {}

local scope = require('review.scope')
local store = require('review.store')

local function first_line(s)
  return (tostring(s or ''):match('^[^\n]*'))
end

-- One row per entry of store.trash_list()/trash_entries(), in their order:
-- { id, filename, lnum, text } where text is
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
      filename = c.filename,
      lnum = lnum,
      text = string.format('%s %s %s: %s [%s]', time, t.op, tostring(c.kind or 'note'):upper(),
        first_line(c.body), t.id),
    })
  end
  return out
end

-- Open the `Review trash` picker on `list` (store.trash_list() of the
-- review of captured scope `sc`, see scope.lua), with `t` the Telescope
-- modules { pickers, finders, conf, actions, action_state }.
-- Enter calls restore(id) in that scope and keeps the picker open. While
-- open, every change to that review redraws it on the next event-loop turn
-- from store.trash_entries(), after bringing that review up to date
-- (scope.load: the change may have been made through another store of it),
-- keeping the prompt and the selected id, or the row nearest the old
-- selection when that id is gone (see picker_refresh).
--
-- Property: the picker acts only on the journal it opened.
--
--   open A's trash -> change cwd to B -> restore an A row before the refresh
--   only A restores the row; the picker still shows A's remaining trash
--
-- Rules that keep it:
--  * Capture: the rows, the redraws and the restore all run through
--    scope.run(sc, ...) with the scope the caller chose when it opened the
--    picker; no callback chooses it again from the current buffer or cwd.
--  * Subscription: while open, the picker holds its review for background
--    sync and redraws on changes to that journal only (see
--    picker_refresh.follow); closing it releases both and a queued redraw
--    then does nothing.
function M.pick(t, sc, list, restore)
  local picker, refresh, queue

  local function finder(entries)
    return t.finders.new_table({
      results = M.rows(entries),
      entry_maker = function(r)
        local text = string.format('%s:%d: %s', vim.fn.fnamemodify(r.filename or '', ':.'), r.lnum, r.text)
        return { value = r.id, display = text, ordinal = text, filename = r.filename, lnum = r.lnum }
      end,
    })
  end

  picker = t.pickers.new({}, {
    prompt_title = 'Review trash',
    finder = finder(list),
    sorter = t.conf.generic_sorter({}),
    previewer = t.conf.grep_previewer({}),
    attach_mappings = function(bufnr)
      queue = require('review.picker_refresh').follow(sc, bufnr, function()
        refresh(finder(scope.run(sc, function()
          scope.load(sc)
          return store.trash_entries()
        end)))
      end)
      t.actions.select_default:replace(function()
        local entry = t.action_state.get_selected_entry()
        if entry then scope.run(sc, restore, entry.value) end
        queue()
      end)
      return true
    end,
  })
  refresh = require('review.picker_refresh').bind(picker, function(entry) return entry.value end)
  picker:find()
end

return M

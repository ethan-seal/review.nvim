-- The rows the review trash is shown as
local M = {}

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

return M

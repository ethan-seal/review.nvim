-- The review picker's search (:ReviewList). Each prompt word must occur
-- as it is typed (a plain substring, never letters spread apart) in a
-- comment's whole thread (body and every turn), not only in the row
-- shown; case is ignored unless the word has an uppercase letter. Rows
-- keep the list's order. A prompt word key:value is a filter instead,
-- case-insensitive: type:<prefix> keeps comments whose type starts with
-- it, is:<prefix> those with a state starting with it (approved, open:
-- not approved, outdated), file:<text> those whose path relative to the
-- cwd holds it. Every filter must hold.
local record = require('quickfix-review.store.record')

local M = {}

-- The text the prompt is matched against for comment c shown as
-- `row_text`: the row (with its [approved] and [outdated] tags), then the
-- whole body and every turn, on one line
function M.ordinal(c, row_text)
  local parts = { row_text, c.body }
  for _, t in ipairs(record.turns(c)) do table.insert(parts, record.turn_line(t)) end
  return (table.concat(parts, ' '):gsub('%s+', ' '))
end

-- What the filters test for comment c at pos p (store.pos)
function M.facets(c, p)
  local is = { record.is_approved(c) and 'approved' or 'open' }
  if p and p.state == 'outdated' then table.insert(is, 'outdated') end
  return { type = c.kind:lower(), is = is, file = vim.fn.fnamemodify(c.filename, ':.'):lower() }
end

local MATCH = {
  type = function(f, v) return vim.startswith(f.type, v) end,
  is = function(f, v)
    return vim.iter(f.is):any(function(s) return vim.startswith(s, v) end)
  end,
  file = function(f, v) return f.file:find(v, 1, true) ~= nil end,
}

-- A prompt's filters, { { match, value } } with the value lowercased, and
-- its other words
local function parse(prompt)
  local filters, words = {}, {}
  for word in prompt:gmatch('%S+') do
    local key, value = word:match('^(%a+):(.*)$')
    local match = key and MATCH[key:lower()]
    if match then
      table.insert(filters, { match, value:lower() })
    else
      table.insert(words, word)
    end
  end
  return filters, words
end

-- `text` as prompt word `word` is matched against it: lowercased
-- (`lower`) unless the word has an uppercase letter
local function haystack(word, text, lower)
  return word:find('%u') and text or lower
end

-- A Telescope sorter (`sorters`: telescope.sorters) for the review
-- picker: it drops the rows the prompt rejects, keeps the others in the
-- list's order (with a tiebreak that keeps it, see M.keep_order) and
-- highlights the prompt's words in the row
function M.sorter(sorters)
  return sorters.Sorter:new({
    scoring_function = function(_, prompt, ordinal, entry)
      local filters, words = parse(prompt)
      for _, f in ipairs(filters) do
        if not f[1](entry.facets, f[2]) then return -1 end
      end
      local lower = ordinal:lower()
      for _, w in ipairs(words) do
        if not haystack(w, ordinal, lower):find(w, 1, true) then return -1 end
      end
      return 0
    end,
    highlighter = function(_, prompt, display) return M.spans(prompt, display) end,
  })
end

-- Where the prompt's words (not its filters) occur in `text`, matched as
-- the sorter matches them: { { start =, finish = } }, 1-based inclusive
-- byte columns, every occurrence of each word
function M.spans(prompt, text)
  local _, words = parse(prompt)
  local lower = text:lower()
  local spans = {}
  for _, w in ipairs(words) do
    local hay, at = haystack(w, text, lower), 1
    while true do
      local s, e = hay:find(w, at, true)
      if not s then break end
      table.insert(spans, { start = s, finish = e })
      at = e + 1
    end
  end
  return spans
end

-- Telescope's tiebreak for rows of equal score: never reorder them
function M.keep_order() return false end

return M

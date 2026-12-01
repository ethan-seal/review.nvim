-- A comment record: its identity (new_id), normalizing a record read from
-- disk or given by a caller (normalize, parse_anchor), and how it is placed
-- and displayed (pos, range, headline), and the conversation on it (turns,
-- last_agent_text, is_approved, turn_line).
local M = {}

local notify = require('review.notify')
local reduce = require('review.reduce')
local storage = require('review.storage')
local state = require('review.store.state')
local track = require('review.track')

---A reply turn of a comment's conversation (reduce.valid_turn)
---@class review.Turn
---@field eid string the reply event that wrote it
---@field ts number
---@field author 'user'|'agent'
---@field kind 'reply'|'approve'|'unapprove'
---@field text string? always set on a reply, optional on an approve

---A comment's saved range and the snapshot it is numbered in: where its anchor
---pins it, rewritten on a save or :ReviewReanchor
---@class review.Anchor
---@field sha string? the snapshot the saved range is numbered in; nil without a snapshot
---@field lnum integer first line of the saved range, in the snapshot's version of the file
---@field end_lnum integer last line of the saved range, at least lnum
---@field lines string[]? the saved range's lines, as they were then
---@field before string[]? the lines just before the saved range
---@field after string[]? the lines just after the saved range

---A comment, as record.normalize builds it from a stored record
---@class review.Comment
---@field id string
---@field filename string absolute path
---@field kind string lowercase, 'note' when the record has none
---@field body string
---@field response string? a reply an old record stored as `response`
---@field replies review.Turn[]?
---@field lnum integer the comment's own first line: the stored line, read only without an anchor (written equal to the saved range)
---@field end_lnum integer the comment's own last line, at least lnum
---@field context table?
---@field anchor review.Anchor? nil from normalize when the record has none; the store's view fills it
---@field pos review.Pos? the current range and state, added by review.comments()
---@field created_at number
---@field extra table? fields of the record that normalize does not know

-- A stable identity for a comment: 16 hex chars from the store's entropy
-- (the OS RNG). Not math.random, which LuaJIT leaves unseeded, so every
-- Neovim would produce the same sequence.
function M.new_id()
  local bytes = state.random(8)
  return (bytes:gsub('.', function(b) return string.format('%02x', b:byte()) end))
end

function M.has_id(item)
  return type(item.id) == 'string' and item.id ~= ''
end

-- The fields normalize() understands; any other field of a record is kept in
-- its `extra` table. `text` is a legacy field that is parsed, then dropped
-- (or kept as extra.legacy_text when the record didn't take all of it).
local KNOWN = {
  id = true, filename = true, kind = true, body = true, response = true, lnum = true,
  end_lnum = true, context = true, created_at = true, text = true, anchor = true, replies = true,
}

-- A finite number (not NaN or +-inf, which vim.json.encode refuses), or nil
local function finite(v)
  if type(v) ~= 'number' or v ~= v or v == math.huge or v == -math.huge then return nil end
  return v
end

-- A line number (1 or more), or nil. A numeric string ("12", as an external
-- tool may write) is accepted; "1e999" (inf) is not.
local function to_line(v)
  if type(v) == 'string' then v = tonumber(v) end
  v = finite(v)
  if not v or v ~= math.floor(v) or v < 1 then return nil end
  return v
end

local function has_nonfinite(v)
  if type(v) == 'number' then return finite(v) == nil end
  if type(v) ~= 'table' then return false end
  for _, x in pairs(v) do
    if has_nonfinite(x) then return true end
  end
  return false
end

-- `v` without its non-finite numbers, at any depth; a list is rebuilt
-- without holes. Only tables that held one are copied.
---@param v any
---@return any
local function drop_nonfinite(v)
  if not has_nonfinite(v) then return v end
  if type(v) ~= 'table' then return nil end
  local n = 0
  for _ in pairs(v) do n = n + 1 end
  local out = setmetatable({}, getmetatable(v))
  if n == #v then
    for _, x in ipairs(v) do
      local kept = drop_nonfinite(x)
      if kept ~= nil then table.insert(out, kept) end
    end
  else
    for k, x in pairs(v) do out[k] = drop_nonfinite(x) end
  end
  return out
end

local function nonempty(s)
  return type(s) == 'string' and s ~= '' and s or nil
end

local function string_list(t)
  if type(t) ~= 'table' then return nil end
  local out = {}
  for i = 1, #t do
    if type(t[i]) ~= 'string' then return nil end
    out[i] = t[i]
  end
  return out
end

-- The well-formed turns (reduce.valid_turn) of a record's `replies`, in
-- order, as a new list of new turns; nil when there are none
---@return review.Turn[]|nil
local function parse_replies(list)
  if type(list) ~= 'table' then return nil end
  local out = {}
  for _, t in ipairs(list) do
    if reduce.valid_turn(t) then
      table.insert(out, { eid = t.eid, ts = t.ts, author = t.author, kind = t.kind, text = t.text })
    end
  end
  return out[1] ~= nil and out or nil
end

-- A comment's anchor, { sha, lnum, end_lnum, lines, before, after }, as
-- written when it was made: lnum/end_lnum are relative to the snapshot
-- `sha`. nil when `a` has no valid line number; a bad field is dropped.
---@return review.Anchor|nil
function M.parse_anchor(a)
  if type(a) ~= 'table' then return nil end
  local lnum = to_line(a.lnum)
  if not lnum then return nil end
  local end_lnum = to_line(a.end_lnum)
  if not end_lnum or end_lnum < lnum then end_lnum = lnum end
  return {
    sha = nonempty(a.sha),
    lnum = lnum,
    end_lnum = end_lnum,
    lines = string_list(a.lines),
    before = string_list(a.before),
    after = string_list(a.after),
  }
end

-- `root` joined with the root-relative `rel`
local function join(root, rel)
  return (root:gsub('/+$', '')) .. '/' .. rel
end

-- The absolute path of a stored filename: a relative one (written by
-- relativize) joined to `root`, the project root of the review it was read
-- from; an absolute one, or a relative one with no root (never written by
-- this plugin: only a hand-edited or foreign record), made absolute by
-- fnamemodify(':p') as before. `rebases` (the review's old project roots,
-- see reduce.lua) apply first: an absolute filename strictly under one of
-- them (the longest that matches) is taken as the same relative path under
-- `root`, so a review adopted from a moved project (store/adopt.lua) shows
-- its comments from before relative filenames where the files are now.
function M.resolve_filename(filename, root, rebases)
  if root and filename:sub(1, 1) ~= '/' then return join(root, filename) end
  if root and rebases and filename:sub(1, 1) == '/' then
    local best
    for _, from in ipairs(rebases) do
      if type(from) == 'string' and filename:sub(1, #from + 1) == from .. '/' and #filename > #from + 1
          and (not best or #from > #best) then
        best = from
      end
    end
    if best then return join(root, filename:sub(#best + 2)) end
  end
  return vim.fn.fnamemodify(filename, ':p')
end

-- The symlink-resolved form of `path`; for a file that no longer exists,
-- its resolved directory joined with its name (nil if that is gone too)
local function resolved_path(path)
  local p = vim.uv.fs_realpath(path)
  if p then return p end
  local dir = vim.uv.fs_realpath(vim.fn.fnamemodify(path, ':h'))
  return dir and join(dir, vim.fn.fnamemodify(path, ':t')) or nil
end

-- The record `c` as it is written to the journal at `loc`: in a
-- per-project dir (loc.per_project, one root per dir), a file under the
-- project root is named relative to it (no './', forward slashes), so the
-- review survives the repo being moved (and adopted, see store/adopt.lua);
-- any other file keeps its absolute name. Returns a shallow copy when it
-- changes the name; `c` itself is never changed.
function M.relativize(c, loc)
  if not (loc and loc.per_project and loc.root) or type(c.filename) ~= 'string' then return c end
  local abs = vim.fn.fnamemodify(c.filename, ':p')
  local p = resolved_path(abs)
  if not p then return c end
  local root = (loc.root:gsub('/+$', ''))
  if p:sub(1, #root + 1) ~= root .. '/' or #p == #root + 1 then return c end
  local out = {}
  for k, v in pairs(c) do out[k] = v end
  out.filename = p:sub(#root + 2)
  return out
end

-- The comment record `item` holds, at the validated `filename`, `lnum` and
-- `end_lnum` (all nil for an unplaced record, see M.normalize_unplaced).
-- Gives it an id if it has none (comments saved before ids existed).
local function fill(item, root, rebases, filename, lnum, end_lnum)
  local kind, body = nonempty(item.kind), nonempty(item.body)
  local response = nonempty(item.response)
  -- An external tool (or an older one) may write the v1 text into a v2
  -- record, e.g. appending " | Response: ..." to it; merge it in. Text the
  -- record didn't take all of (its kind or body differ from the text's) is
  -- kept as extra.legacy_text rather than lost.
  local legacy_text
  if type(item.text) == 'string' then
    local t_kind, t_body, t_response = storage.parse_text(item.text)
    t_body = nonempty(t_body)
    kind = kind or t_kind
    body = body or t_body
    if t_response then response = t_response end
    ---@diagnostic disable-next-line: need-check-nil -- kind is set whenever t_kind is not nil (kind or t_kind)
    local kind_taken = t_kind == nil or kind:lower() == t_kind
    local body_taken = t_body == nil or body == t_body
    if not (kind_taken and body_taken) then legacy_text = item.text end
  end

  local extra = {}
  for k, v in pairs(item) do
    if not KNOWN[k] then extra[k] = v end
  end
  if legacy_text and extra.legacy_text == nil then extra.legacy_text = legacy_text end

  local id = M.has_id(item) and item.id or M.new_id()
  local context = type(item.context) == 'table' and item.context or nil
  -- inf and NaN (1e999 in JSON) can't be written back: vim.json.encode
  -- refuses them
  if has_nonfinite(extra) or has_nonfinite(context) then
    extra, context = drop_nonfinite(extra), drop_nonfinite(context)
    -- Warned about once per record
    notify.once('nonfinite:' .. id, string.format('dropped infinite or NaN numbers from comment %s', id),
      vim.log.levels.WARN)
  end

  return {
    id = id,
    filename = filename and M.resolve_filename(filename, root, rebases),
    kind = kind and kind:lower() or 'note',
    body = body or '',
    response = response,
    replies = parse_replies(item.replies),
    lnum = lnum,
    end_lnum = end_lnum,
    context = context,
    anchor = M.parse_anchor(item.anchor),
    created_at = finite(item.created_at) or state.time(),
    extra = next(extra) ~= nil and extra or nil,
  }
end

-- Keep only the fields of a comment record, giving it an id if it has none
-- (comments saved before ids existed). Returns nil for a record that has no
-- file or no valid line number.
-- A relative filename (as record.relativize writes it) is resolved against
-- `root`, the project root of the review it was read from, never the cwd;
-- an absolute one is kept as it is (only made canonical by fnamemodify),
-- unless it is under one of `rebases` (see resolve_filename).
---@return review.Comment|nil
function M.normalize(item, root, rebases)
  local filename = item.filename
  if type(filename) ~= 'string' or filename == '' then return nil end
  local lnum = to_line(item.lnum)
  if not lnum then return nil end
  -- Older saves were raw quickfix items, where end_lnum 0 means "unset";
  -- an end before the start is never valid, so treat it as a single line.
  local end_lnum = to_line(item.end_lnum)
  if not end_lnum or end_lnum < lnum then end_lnum = lnum end
  return fill(item, root, rebases, filename, lnum, end_lnum)
end

-- A record normalize refuses, as a comment with nil `lnum` and `end_lnum`,
-- and a nil `filename` unless the record has a non-empty one. Only for
-- listing it (store.unplaced): the view never holds it.
---@return review.Comment
function M.normalize_unplaced(item, root, rebases)
  return fill(item, root, rebases, nonempty(item.filename), nil, nil)
end

-- Where a comment is now, { sha, lnum, end_lnum, state } (see track.lua), or
-- nil for a record not read through the store (no id or anchor)
---@return review.Pos|nil
function M.pos(c)
  if type(c.id) ~= 'string' or type(c.filename) ~= 'string' or type(c.anchor) ~= 'table' then
    return nil
  end
  return track.pos(c)
end

-- Whether a comment's code changed since it was made (see track.lua)
function M.is_outdated(c)
  local p = M.pos(c)
  return p ~= nil and p.state == 'outdated'
end

-- The lines a comment is displayed at: its pos (where its anchor's lines
-- are now), else its anchor, else the record's top-level lnum/end_lnum (a
-- record not read through the store).
-- Returns: lnum, end_lnum
---@return integer lnum
---@return integer end_lnum
function M.range(c)
  local r = M.pos(c) or c.anchor or c
  local lnum = r.lnum or c.lnum
  return lnum, r.end_lnum or lnum
end

-- A comment as displayed: "[KIND] body", or "[KIND:L1-5] body" for a range.
-- `lnum`, `end_lnum`: its range when the caller already has it (else
-- M.range(c))
---@param c review.Comment
---@param lnum integer?
---@param end_lnum integer?
---@return string
function M.headline(c, lnum, end_lnum)
  local label = c.kind:upper()
  if not lnum then lnum, end_lnum = M.range(c) end
  if end_lnum > lnum then
    label = string.format('%s:L%d-%d', label, lnum, end_lnum)
  end
  return '[' .. label .. '] ' .. c.body
end

-- A comment's conversation: its turns, oldest first, each { author, kind,
-- text } (and, for one a reply event wrote, its eid and ts). First the
-- agent's reply an old record stored as `response`, if any, then `replies`.
-- A new list: the caller may change it.
function M.turns(c)
  local turns = {}
  if c.response then turns[1] = { author = 'agent', kind = 'reply', text = c.response } end
  for _, t in ipairs(c.replies or {}) do table.insert(turns, t) end
  return turns
end

-- A fingerprint of what a reader of comment `c` sees: the sha256 (hex) of
-- its type, text, each turn's author, kind and text, and `code` (the lines
-- it covers). Arrays only, so key order can't matter; a missing text is
-- vim.NIL. Not in it: eids, times, the anchor, line numbers.
---@param c review.Comment
---@param code string[]
---@return string
function M.fingerprint(c, code)
  local turns = {}
  for i, t in ipairs(M.turns(c)) do
    turns[i] = { t.author, t.kind, t.text == nil and vim.NIL or t.text }
  end
  return vim.fn.sha256(vim.json.encode({ c.kind, c.body, turns, code }))
end

-- The text of a comment's newest agent turn, or nil when it has none
function M.last_agent_text(c)
  local turns = M.turns(c)
  for i = #turns, 1, -1 do
    if turns[i].author == 'agent' then return turns[i].text end
  end
  return nil
end

-- Whether a comment is approved: exactly when its last turn is a user's
-- approve, so any later turn ends the approval. Never a stored field.
function M.is_approved(c)
  local turns = M.turns(c)
  local last = turns[#turns]
  return last ~= nil and last.author == 'user' and last.kind == 'approve'
end

-- The sentence a text's final `?` ends: what follows the last `.`, `!`, `?`
-- or blank line before it. `text` is lowercased, trailing whitespace dropped.
local function final_question(text)
  if text:sub(-1) ~= '?' then return nil end
  local body = text:sub(1, -2)
  local start = 1
  for pos in body:gmatch('[%.!%?]()') do start = pos end
  local from = 1
  while true do
    local _, e = body:find('\n[ \t\r]*\n', from)
    if not e then break end
    start = math.max(start, e + 1)
    from = e
  end
  return body:sub(start)
end

-- Whether a comment awaits the user's decision: its last turn is an agent
-- answer that asks for one. The answer's last paragraph (the text after the
-- last line holding only whitespace) has `Recommendation:`, or the answer
-- ends with a question containing `approve this` or `should I` (any case;
-- `should I` as whole words). Never true for an approved comment: its last
-- turn is the user's.
function M.awaits_approval(c)
  local turns = M.turns(c)
  local last = turns[#turns]
  if last == nil or last.author ~= 'agent' or type(last.text) ~= 'string' then return false end
  local text = last.text:lower():gsub('%s+$', '')
  local paragraph = text
  for pos in text:gmatch('\n[ \t\r]*\n()') do paragraph = text:sub(pos) end
  if paragraph:find('recommendation:', 1, true) then return true end
  local question = final_question(text)
  if not question then return false end
  return question:find('approve this', 1, true) ~= nil
    or question:find('%f[%w]should i%f[%W]') ~= nil
end

-- One turn as display text; the reader puts its own separator before it.
-- "Agent: <text>" or "You: <text>" for a reply; "You: approved" or "You:
-- approval withdrawn" for a user's approve or unapprove, ending ": <text>"
-- when the turn has text.
function M.turn_line(t)
  local who = t.author == 'agent' and 'Agent' or 'You'
  if t.kind == 'approve' or t.kind == 'unapprove' then
    local line = who .. (t.kind == 'approve' and ': approved' or ': approval withdrawn')
    return t.text and (line .. ': ' .. t.text) or line
  end
  return who .. ': ' .. (t.text or '')
end

return M

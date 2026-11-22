-- A seeded generator of journal histories, for property tests of the journal
-- (docs/journal.md). From a seed, gen.history gives the steps another Neovim
-- and git take on a journal's segments; gen.oracle computes the comments the
-- segments hold, sharing no state with the plugin; gen.check runs a property
-- on many seeds and names the one that fails.
--
--   local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
--   gen.check('my property', function(seed)
--     for _, step in ipairs(gen.history(seed)) do step.run(events) end
--     ...
--   end)
--
-- A failing property raises "<name>: failed on seed <n> (QFR_SEED=<n>
-- replays it)", then the history's steps, one per line, then the error.
-- QFR_SEED=<n> scripts/test.sh <file> runs each property once, on seed n;
-- without it each property runs on seeds 1..gen.SEEDS.
--
-- Every draw (ids, eids, ts, the journal_id, byte positions) comes from the
-- PRNG here, never from math.random (which the plugin or a test may use or
-- reseed) nor from log.event or log.new_journal_id (the OS RNG and the
-- clock). Steps write with io.open and uv.fs_rename only, never through the
-- plugin's store, journal or log.append: a test that wraps those would see
-- the history's writes. Every line is encoded in a fixed key order, and no
-- byte depends on the path written to, so the same seed gives the same
-- bytes in any dir.
local M = {}

local uv = vim.uv or vim.loop

-- The segment format version; read, never written through
local VERSION = require('quickfix-review.log').VERSION
local segment = require('quickfix-review.store.segment')

-- Seeds per property without QFR_SEED, and steps per history
M.SEEDS = 200
M.LENGTH = 20

-- The kinds of step, by who takes them
M.KINDS = {
  neovim = { 'add', 'update', 'delete', 'torn', 'complete', 'seal' },
  git = { 'replace_current', 'replace_next', 'remove_next', 'headerless_next', 'rewrite_tail' },
}

local BY = {}
for by, kinds in pairs(M.KINDS) do
  for _, k in ipairs(kinds) do BY[k] = by end
end
-- Every kind, in a fixed order (the draw order)
local ALL_KINDS = vim.list_extend(vim.list_extend({}, M.KINDS.neovim), M.KINDS.git)
-- Opt-in kinds: drawn only when opts.kinds names them, so the default
-- histories stay as they were. rewrite_back rewrites bytes a sync alone
-- does not notice (more than TAIL before the end), so a property that
-- expects syncs to settle can't take it.
BY.rewrite_back = 'git'

-- How many bytes at a segment's end rewrite_tail may change (reader.lua's
-- M.TAIL_BYTES: the bytes kept to tell a rewritten segment from an appended one)
local TAIL = 256

---------------------------------------------------------------------------
-- PRNG: Park-Miller (minimal standard), exact in doubles

local MOD = 2147483647

local Rng = {}
Rng.__index = Rng

function M.rng(seed)
  local s = math.floor(tonumber(seed) or 0) % MOD
  if s <= 0 then s = s + MOD - 1 end
  local r = setmetatable({ s = s }, Rng)
  -- Small seeds give small first states: warm up so 1, 2, 3... decorrelate
  for _ = 1, 8 do r:next() end
  return r
end

function Rng:next()
  self.s = (self.s * 48271) % MOD
  return self.s
end

-- An integer in lo..hi
function Rng:int(lo, hi)
  return lo + math.floor((self:next() - 1) / (MOD - 1) * (hi - lo + 1))
end

function Rng:pick(list)
  return list[self:int(1, #list)]
end

-- n hex digits
function Rng:hex(n)
  local out = {}
  for i = 1, n do out[i] = string.format('%x', self:int(0, 15)) end
  return table.concat(out)
end

---------------------------------------------------------------------------
-- Line encoders: objects as { key, value } pairs, in that order

local function obj(pairs_)
  local parts = {}
  for i, kv in ipairs(pairs_) do
    local v = kv[2]
    if type(v) == 'table' and v.__obj then
      v = obj(v.__obj)
    else
      v = vim.json.encode(v)
    end
    parts[i] = vim.json.encode(kv[1]) .. ':' .. v
  end
  return '{' .. table.concat(parts, ',') .. '}'
end

local function nested(pairs_) return { __obj = pairs_ } end

local function header_line(journal_id, seg)
  return obj({ { 'op', 'header' }, { 'v', VERSION }, { 'journal_id', journal_id }, { 'seg', seg } }) .. '\n'
end

local COMMENT_KEYS = { 'id', 'filename', 'kind', 'body', 'response', 'lnum', 'end_lnum' }

local function comment_obj(c)
  local p = {}
  for _, k in ipairs(COMMENT_KEYS) do
    if c[k] ~= nil then table.insert(p, { k, c[k] }) end
  end
  return nested(p)
end

-- The line of `ev` ({ op, eid, ts, comment | id, set?, unset? })
local function event_line(ev)
  local p = { { 'op', ev.op }, { 'eid', ev.eid }, { 'ts', ev.ts } }
  if ev.op == 'add' then
    table.insert(p, { 'comment', comment_obj(ev.comment) })
  else
    table.insert(p, { 'id', ev.id })
    if ev.set then table.insert(p, { 'set', comment_obj(ev.set) }) end
    if ev.unset then table.insert(p, { 'unset', ev.unset }) end
  end
  return obj(p) .. '\n'
end

---------------------------------------------------------------------------
-- File helpers (io.open and libuv only)


local function fail(what, path, err)
  error(string.format('gen_journal: could not %s %s: %s', what, path, tostring(err)), 0)
end

local function read_all(path)
  local fh = io.open(path, 'rb')
  if not fh then return nil end
  local data = fh:read('*a')
  fh:close()
  return data
end

local function last_byte(path)
  local fh = io.open(path, 'rb')
  if not fh then return nil end
  local size = fh:seek('end')
  local b = nil
  if size > 0 then
    fh:seek('set', size - 1)
    b = fh:read(1)
  end
  fh:close()
  return b
end

-- Append `bytes` to `path`; when `ensure_newline`, a \n first if the file
-- does not end in one (as log.append does)
local function append(path, bytes, ensure_newline)
  if ensure_newline then
    local b = last_byte(path)
    if b and b ~= '\n' then bytes = '\n' .. bytes end
  end
  local fh, err = io.open(path, 'ab')
  if not fh then fail('append to', path, err) end
  fh:write(bytes)
  fh:close()
end

-- Write `bytes` to a new file beside the events dir, then rename it over
-- segment n (a git checkout)
local function stage_and_rename(events, n, bytes, k)
  local tmp = events .. '.tmp.gen-' .. k
  local fh, err = io.open(tmp, 'wb')
  if not fh then fail('create', tmp, err) end
  fh:write(bytes)
  fh:close()
  local ok, rerr = uv.fs_rename(tmp, segment.path(events, n))
  if not ok then
    os.remove(tmp)
    fail('rename over', segment.path(events, n), rerr)
  end
end

-- Write `bytes` at byte `offset` of `path` in place: the inode and the size
-- are kept
local function rewrite_at(path, offset, bytes)
  local fd, err = uv.fs_open(path, 'r+', 438)
  if not fd then fail('open', path, err) end
  local n, werr = uv.fs_write(fd, bytes, offset)
  uv.fs_close(fd)
  if n ~= #bytes then fail('rewrite', path, werr or 'short write') end
end

---------------------------------------------------------------------------
-- The history

local FILES = { 'a.lua', 'b.lua', 'lib/c.lua', 'README.md' }
local COMMENT_KINDS = { 'issue', 'suggestion', 'note', 'question' }
local WORDS = { 'rename', 'this', 'leaks', 'why', 'off by one', 'nil here', 'ok', 'later' }

local function words(rng, n)
  local out = {}
  for i = 1, n do out[i] = rng:pick(WORDS) end
  return table.concat(out, ' ')
end

-- The generation-time model of the journal and the draws
local function new_model(rng)
  return {
    rng = rng,
    journal_id = rng:hex(16),
    cur = 0,        -- the segment Neovim appends to
    next = nil,     -- segment cur+1: nil, 'headed' or 'headerless'
    body = {},      -- [n] = true when segment n holds bytes after its header
    live = {},      -- ids added and not deleted, in add order (approximate
                    -- once git replaces a segment: update/delete may then
                    -- name an id that is gone, which the journal ignores)
    used = {},      -- every id drawn
    torn = nil,     -- the open torn line: { seg, rest, id }
    counter = 0,
  }
end

local function fresh_id(m)
  local id
  repeat id = m.rng:hex(16) until not m.used[id]
  m.used[id] = true
  return id
end

local function stamp(m, ev)
  m.counter = m.counter + 1
  ev.eid = 'gen-' .. m.counter
  ev.ts = 1700000000000 + m.counter * 1000
  return ev
end

local function new_comment(m)
  local rng = m.rng
  local lnum = rng:int(1, 200)
  local c = {
    id = fresh_id(m),
    filename = rng:pick(FILES),
    kind = rng:pick(COMMENT_KINDS),
    body = words(rng, rng:int(1, 4)),
    lnum = lnum,
    end_lnum = lnum + rng:int(0, 5),
  }
  if rng:int(1, 3) == 1 then c.response = words(rng, rng:int(1, 3)) end
  return c
end

local function add_event(m)
  return stamp(m, { op = 'add', comment = new_comment(m) })
end

local function remove_live(m, id)
  for i, x in ipairs(m.live) do
    if x == id then
      table.remove(m.live, i)
      return
    end
  end
end

-- k add lines, for a segment git writes; their ids, in order
local function add_lines(m, k)
  local lines, ids = {}, {}
  for i = 1, k do
    local ev = add_event(m)
    lines[i] = event_line(ev)
    ids[i] = ev.comment.id
  end
  return table.concat(lines), ids
end

local function count_adds(k) return k == 1 and '1 add' or (k .. ' adds') end

-- Whether kind `kind` can be taken now
local function applies(m, kind)
  if BY[kind] == 'neovim' and m.next == 'headerless' then return false end
  if kind == 'update' or kind == 'delete' then return #m.live > 0 end
  if kind == 'torn' then return m.torn == nil end
  if kind == 'complete' then return m.torn ~= nil end
  if kind == 'seal' then return m.torn == nil end
  if kind == 'remove_next' then return m.next ~= nil end
  if kind == 'headerless_next' then return m.next == nil end
  if kind == 'rewrite_tail' then return m.body[m.cur] == true end
  -- Only the last segment: a sealed one rewritten after a move-on is not
  -- told (quickfix-review-nvim-wuij)
  if kind == 'rewrite_back' then return m.body[m.cur] == true and m.next == nil end
  return true
end

-- A whole-line append of `ev` by Neovim to segment cur
local function whole_line(m, ev, describe)
  local n = m.cur
  local bytes = event_line(ev)
  if m.torn and m.torn.seg == n then m.torn = nil end -- the \n written first closes it for good
  m.body[n] = true
  return {
    describe = describe .. ' ' .. segment.name(n),
    event = ev,
    run = function(events) append(segment.path(events, n), bytes, true) end,
  }
end

local make = {}

function make.add(m)
  local ev = add_event(m)
  table.insert(m.live, ev.comment.id)
  return whole_line(m, ev, 'add ' .. ev.comment.id .. ' to')
end

function make.update(m)
  local rng = m.rng
  local id = rng:pick(m.live)
  local ev = stamp(m, { op = 'update', id = id })
  local what = rng:int(1, 3)
  local said
  if what == 1 then
    ev.set = { body = words(rng, rng:int(1, 4)) }
    said = 'set body'
  elseif what == 2 then
    ev.set = { response = words(rng, rng:int(1, 3)) }
    said = 'set response'
  else
    ev.unset = { 'response' }
    said = 'unset response'
  end
  return whole_line(m, ev, 'update ' .. id .. ' (' .. said .. ') in')
end

function make.delete(m)
  local id = m.rng:pick(m.live)
  remove_live(m, id)
  return whole_line(m, stamp(m, { op = 'delete', id = id }), 'delete ' .. id .. ' in')
end

function make.torn(m)
  local n = m.cur
  local ev = add_event(m)
  local line = event_line(ev)
  local k = m.rng:int(1, #line - 1)
  local head, rest = line:sub(1, k), line:sub(k + 1)
  m.torn = { seg = n, rest = rest, id = ev.comment.id }
  m.body[n] = true
  return {
    describe = string.format('torn: append %d of %d bytes of add %s to %s', k, #line, ev.comment.id, segment.name(n)),
    run = function(events) append(segment.path(events, n), head, true) end,
  }
end

function make.complete(m)
  local t = m.torn
  m.torn = nil
  table.insert(m.live, t.id)
  return {
    describe = string.format('complete: append the last %d bytes of add %s to %s', #t.rest, t.id, segment.name(t.seg)),
    run = function(events) append(segment.path(events, t.seg), t.rest, false) end,
  }
end

function make.seal(m)
  local n = m.cur + 1
  local bytes = header_line(m.journal_id, n)
  if m.cur == 0 then
    m.cur = 1 -- the opening step: segment 1 is the one appended to
  else
    m.next = 'headed'
  end
  return {
    describe = 'seal: create ' .. segment.name(n) .. ' holding only a header',
    run = function(events)
      if n == 1 then vim.fn.mkdir(events, 'p') end
      local fh, err = io.open(segment.path(events, n), 'wb')
      if not fh then fail('create', segment.path(events, n), err) end
      fh:write(bytes)
      fh:close()
    end,
  }
end

local function replace(m, n, k, step_no)
  local lines, ids = add_lines(m, k)
  local bytes = header_line(m.journal_id, n) .. lines
  vim.list_extend(m.live, ids)
  m.body[n] = k > 0 or nil
  return bytes, function(events) stage_and_rename(events, n, bytes, step_no) end
end

function make.replace_current(m, step_no)
  local n = m.cur
  local k = m.rng:int(0, 2)
  if m.torn and m.torn.seg == n then m.torn = nil end
  local _, run = replace(m, n, k, step_no)
  return {
    describe = string.format('replace_current: rename a new %s (header + %s) over it', segment.name(n), count_adds(k)),
    run = run,
  }
end

function make.replace_next(m, step_no)
  local n = m.cur + 1
  local k = m.rng:int(0, 2)
  local was = m.next
  m.next = 'headed'
  local _, run = replace(m, n, k, step_no)
  return {
    describe = string.format('replace_next: rename a new %s (header + %s) over %s', segment.name(n), count_adds(k),
      was and ('the ' .. was .. ' one') or 'nothing'),
    run = run,
  }
end

function make.remove_next(m)
  local n = m.cur + 1
  m.next = nil
  m.body[n] = nil
  return {
    describe = 'remove_next: remove ' .. segment.name(n),
    run = function(events)
      local ok, err = os.remove(segment.path(events, n))
      if not ok then fail('remove', segment.path(events, n), err) end
    end,
  }
end

function make.headerless_next(m)
  local n = m.cur + 1
  local k = m.rng:int(1, 2)
  local bytes = add_lines(m, k)
  m.next = 'headerless'
  m.body[n] = nil
  return {
    describe = string.format('headerless_next: create %s holding %s and no header', segment.name(n), count_adds(k)),
    run = function(events)
      local fh, err = io.open(segment.path(events, n), 'wb')
      if not fh then fail('create', segment.path(events, n), err) end
      fh:write(bytes)
      fh:close()
    end,
  }
end

local ALPHABET = 'abcdefxyz0123456789{}":,'

function make.rewrite_tail(m)
  local n = m.cur
  local sub = m.rng:int(1, MOD - 1)
  return {
    describe = string.format('rewrite_tail: rewrite bytes in place in the last %d of %s (sub-seed %d)', TAIL,
      segment.name(n), sub),
    -- Positions are picked against the file as it is when the step runs:
    -- never a \n, never on the header line, so lines and the header survive
    run = function(events)
      local path = segment.path(events, n)
      local data = read_all(path)
      if not data then fail('read', path, 'missing') end
      local first_nl = data:find('\n', 1, true) or #data
      local eligible = {}
      for p = math.max(first_nl + 1, #data - TAIL + 1), #data do
        if data:byte(p) ~= 10 then table.insert(eligible, p) end
      end
      if #eligible == 0 then return end
      local r = M.rng(sub)
      for _ = 1, r:int(1, 4) do
        local p = r:pick(eligible)
        local i = r:int(1, #ALPHABET)
        rewrite_at(path, p - 1, ALPHABET:sub(i, i))
      end
    end,
  }
end

-- Like rewrite_tail, but anywhere in segment cur after its header, which
-- the reader may have read more than TAIL bytes back
function make.rewrite_back(m)
  local n = m.cur
  local sub = m.rng:int(1, MOD - 1)
  return {
    describe = string.format('rewrite_back: rewrite bytes in place anywhere after the header of %s (sub-seed %d)',
      segment.name(n), sub),
    run = function(events)
      local path = segment.path(events, n)
      local data = read_all(path)
      if not data then fail('read', path, 'missing') end
      local first_nl = data:find('\n', 1, true) or #data
      local eligible = {}
      for p = first_nl + 1, #data do
        if data:byte(p) ~= 10 then table.insert(eligible, p) end
      end
      if #eligible == 0 then return end
      local r = M.rng(sub)
      for _ = 1, r:int(1, 4) do
        local p = r:pick(eligible)
        local i = r:int(1, #ALPHABET)
        rewrite_at(path, p - 1, ALPHABET:sub(i, i))
      end
    end,
  }
end

-- The history of `seed`: a list of steps { kind, by ('neovim' or 'git'),
-- describe (one line, no path), run(events) (events: the events dir to write
-- the journal in; the first step creates it) }. Whole-line Neovim appends
-- also carry `event`, the event written ({ op, eid, ts, comment | id, set?,
-- unset? }).
-- It opens with a seal creating segment 1, then takes opts.length (default
-- M.LENGTH) steps, each of a kind drawn uniformly from opts.kinds (default:
-- every kind) among those that apply, then closes so every segment is
-- headed and ends in \n: a headerless next is replaced by a headed one, and
-- an open torn line is completed. A seal never comes between a torn step
-- and its complete: the torn line is a write in flight under the lock,
-- which Neovim finishes before it seals. The opening and closing steps are taken
-- whatever opts.kinds says.
-- opts: { kinds = { kind... }, length = n }
function M.history(seed, opts)
  opts = opts or {}
  local kinds = opts.kinds or ALL_KINDS
  for _, k in ipairs(kinds) do
    if not BY[k] then error('gen_journal: unknown kind ' .. tostring(k), 2) end
  end
  local m = new_model(M.rng(seed))
  local steps = {}
  local function take(kind)
    if BY[kind] == 'neovim' and m.next == 'headed' then
      -- A real Neovim appends to the last segment
      m.cur, m.next = m.cur + 1, nil
    end
    local step = make[kind](m, #steps + 1)
    step.kind, step.by = kind, BY[kind]
    step.describe = step.by .. ' ' .. step.describe
    table.insert(steps, step)
  end

  take('seal')
  for i = 1, opts.length or M.LENGTH do
    local ok = {}
    for _, k in ipairs(kinds) do
      if applies(m, k) then table.insert(ok, k) end
    end
    if #ok == 0 then
      error(string.format('gen_journal: no kind of {%s} applies at step %d of seed %s', table.concat(kinds, ', '),
        i, tostring(seed)), 2)
    end
    take(m.rng:pick(ok))
  end
  if m.next == 'headerless' then take('replace_next') end
  if m.torn then take('complete') end
  return steps
end

---------------------------------------------------------------------------
-- The oracle

-- The live comments the journal in `events_dir` holds, in add order, read
-- and folded here alone (not through log, reduce or test_helper): every
-- complete line of each segment ^%d+%.jsonl$, in segment order; a segment
-- whose first line is not a header is skipped whole; a line that does not
-- decode to an object with a string op is skipped. add of a live or deleted
-- id is ignored; update applies set then unset (never to id) to a live id;
-- delete moves a live id to deleted.
function M.oracle(events_dir)
  local segs = {}
  for name, t in vim.fs.dir(events_dir) do
    local n = (t == 'file' or t == nil) and name:match('^(%d+)%.jsonl$')
    if n then table.insert(segs, { n = tonumber(n), path = events_dir .. '/' .. name }) end
  end
  table.sort(segs, function(a, b) return a.n < b.n end)

  local live, order, deleted = {}, {}, {}
  local function fold(ev)
    if ev.op == 'add' then
      local c = ev.comment
      if type(c) ~= 'table' or type(c.id) ~= 'string' or c.id == '' then return end
      if live[c.id] or deleted[c.id] then return end
      live[c.id] = vim.deepcopy(c)
      table.insert(order, c.id)
    elseif ev.op == 'update' then
      local c = type(ev.id) == 'string' and live[ev.id]
      if not c then return end
      if type(ev.set) == 'table' then
        for k, v in pairs(ev.set) do
          if k ~= 'id' then c[k] = v end
        end
      end
      if type(ev.unset) == 'table' then
        for _, k in ipairs(ev.unset) do
          if k ~= 'id' then c[k] = nil end
        end
      end
    elseif ev.op == 'delete' then
      if type(ev.id) == 'string' and live[ev.id] then
        deleted[ev.id] = true
        live[ev.id] = nil
      end
    end
  end

  for _, s in ipairs(segs) do
    local data = read_all(s.path) or ''
    local first = true
    for line in data:gmatch('([^\n]*)\n') do
      local ok, ev = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
      if not ok or type(ev) ~= 'table' or type(ev.op) ~= 'string' then ev = nil end
      if first then
        first = false
        if not (ev and ev.op == 'header' and type(ev.journal_id) == 'string' and ev.journal_id ~= '') then
          break
        end
      elseif ev then
        fold(ev)
      end
    end
  end

  local out = {}
  for _, id in ipairs(order) do
    if live[id] then table.insert(out, live[id]) end
  end
  return out
end

---------------------------------------------------------------------------
-- The runner

-- The steps of `seed`'s history, one per line, numbered
function M.listing(seed, opts)
  local lines = {}
  for i, step in ipairs(M.history(seed, opts)) do
    lines[i] = string.format('  %d. %s', i, step.describe)
  end
  return table.concat(lines, '\n')
end

-- Run property fn(seed): on seed QFR_SEED alone when it is set (read on each
-- call), else on seeds 1..M.SEEDS, stopping at the first failure, which is
-- raised (with no position prefix) as "<name>: failed on seed <n>
-- (QFR_SEED=<n> replays it)", then the steps of the history of that seed
-- under `opts`, one per line, then the error
function M.check(name, fn, opts)
  local seeds = {}
  local env = vim.env.QFR_SEED
  if env ~= nil and env ~= '' then
    local n = tonumber(env)
    if not n or n ~= math.floor(n) then
      error(string.format('%s: QFR_SEED must be an integer, not %q', name, env), 0)
    end
    seeds[1] = n
  else
    for i = 1, M.SEEDS do seeds[i] = i end
  end
  for _, seed in ipairs(seeds) do
    local ok, err = pcall(fn, seed)
    if not ok then
      local listed_ok, listing = pcall(M.listing, seed, opts)
      if not listed_ok then listing = '  (the history could not be listed: ' .. tostring(listing) .. ')' end
      error(string.format('%s: failed on seed %d (QFR_SEED=%d replays it)\n%s\n%s', name, seed, seed, listing,
        tostring(err)), 0)
    end
  end
end

return M

-- Properties of syncs, adds and restarts over generated journal histories
-- (test/gen_journal.lua), on the simulated fs (test/sim_fs.lua): two
-- production stores add, update, delete and sync through the plugin's own
-- code, while an outside editor applies the history's other steps (another
-- Neovim's seals and torn lines, git's) to the same simulated files. The
-- seed decides the steps and how the actors' fs calls interleave.
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')

print('\nRunning simulated journal property tests...')

test_helper.setup_test_environment()
local test_file = test_helper.create_test_file('line 1\nline 2\nline 3\n')
local abs = vim.fn.fnamemodify(test_file, ':p')

local config = require('quickfix-review.config')
local file = require('quickfix-review.file')
local journal = require('quickfix-review.store.journal')
local log = require('quickfix-review.log')
local migrate = require('quickfix-review.store.migrate')
local reader = require('quickfix-review.store.reader')
local segment = require('quickfix-review.store.segment')
local state = require('quickfix-review.store.state')
local store = require('quickfix-review.store')
local sync = require('quickfix-review.store.sync')

-- The review the stores work on, laid out as a storage_file's
local FILE = '/sim/review.json'
local LOC = {
  dir = '/sim', lock = FILE .. '.lock', flock = FILE .. '.journal.lock',
  events = FILE .. '.events', snapshots = FILE .. '.snapshots', tmp = nil,
}
local EVENTS = LOC.events
local MAX_BYTES = 700
-- reader.TAIL_BYTES: the bytes before the read position a sync compares
local TAIL = reader.TAIL_BYTES

local NEOVIM_ONLY = { kinds = gen.KINDS.neovim }
local WITH_BACK = { kinds = vim.list_extend(vim.list_extend({ 'rewrite_back' }, gen.KINDS.neovim), gen.KINDS.git) }
-- The steps the stores take; every other kind is the editor's
local STORE_KINDS = { add = true, update = true, delete = true }
-- The steps another Neovim takes under the journal lock
local LOCKED_KINDS = { seal = true, torn = true, complete = true }
local ALPHABET = 'abcdefxyz0123456789{}":,'
local WORDS = { 'rename', 'this', 'leaks', 'why', 'off by one', 'nil here', 'ok', 'later' }
-- The kinds the adds draw from
local COMMENT_KINDS = config.type_order(config.default_comment_types)

-- A store on the simulation `S`: its fs, clock and wait are S's, its
-- entropy drawn from `rng`, its pid `pid`
local function new_store(S, rng, pid)
  return state.new({
    review = function() return LOC end,
    fs = S.fs,
    hrtime = function() return S.now_ns end,
    gettimeofday = function()
      local us = math.floor(S.now_ns / 1000)
      return 1700000000 + math.floor(us / 1e6), us % 1e6
    end,
    time = function() return 1700000000 + math.floor(S.now_ns / 1e9) end,
    wait = function(ms)
      S.now_ns = S.now_ns + ms * 1e6
      table.insert(S.trace, S.actor .. ' wait ' .. ms .. ' ms')
      coroutine.yield()
    end,
    random = function(n)
      local out = {}
      for i = 1, n do out[i] = string.char(rng:int(0, 255)) end
      return table.concat(out)
    end,
    pid = function() return pid end,
    pid_alive = function() return true end,
  })
end

---------------------------------------------------------------------------
-- The simulated files, read and written here alone (never through the
-- plugin's parser or reducer)

-- The segment numbers in the simulated events dir, ascending
local function segments(S)
  local out = {}
  local prefix = EVENTS .. '/'
  for p in pairs(S.paths) do
    local n = p:sub(1, #prefix) == prefix and p:sub(#prefix + 1):match('^(%d+)%.jsonl$')
    if n then table.insert(out, tonumber(n)) end
  end
  table.sort(out)
  return out
end

local function data_of(S, path)
  local ino = S.paths[path]
  return ino and S.files[ino].data
end

-- The byte ending the header line of `data`, and its journal_id, or nil
-- when its first line is not a header
local function header_end(data)
  local nl = data and data:find('\n', 1, true)
  if not nl then return nil end
  local ok, ev = pcall(vim.json.decode, data:sub(1, nl - 1))
  if ok and type(ev) == 'table' and ev.op == 'header' and type(ev.journal_id) == 'string' then
    return nl, ev.journal_id
  end
  return nil
end

-- Each write ticks the clock: a new mtime and ctime (Rule 2)
local function append_to(S, path, bytes)
  local f = S.files[S.paths[path]]
  f.data = f.data .. bytes
  f.mtime = S.tick()
end

local function write_at(S, path, p, ch)
  local f = S.files[S.paths[path]]
  f.data = f.data:sub(1, p - 1) .. ch .. f.data:sub(p + 1)
  f.mtime = S.tick()
end

-- `list` (comment records), every field of each, printed
local function shape(list) return vim.inspect(list) end

-- The comments gen.oracle folds from `segs` ([n] = bytes), written to a
-- scratch dir
local function fold(segs)
  local dir = vim.fn.tempname() .. '-sim'
  vim.fn.mkdir(dir, 'p')
  for n, data in pairs(segs) do
    local fh = io.open(segment.path(dir, n), 'wb')
    assert.truthy(fh, 'opened scratch segment ' .. n)
    fh:write(data)
    fh:close()
  end
  local got = shape(gen.oracle(dir))
  vim.fn.delete(dir, 'rf')
  return got
end

-- The comments of the simulated journal as it is now
local function final(S)
  local segs = {}
  for _, n in ipairs(segments(S)) do segs[n] = data_of(S, segment.path(EVENTS, n)) end
  return fold(segs)
end

-- The comments of the bytes store `k`'s reader R accepted (Rule 1): each
-- sealed segment's from its own move-on read (a whole read whose stat
-- identity R recorded), the current one assembled per stretch from its own
-- reads of R's inode whose bytes hash to that stretch. nil and why when a
-- stretch or a segment has no such read.
local function accepted(reads, R)
  local segs = {}
  for n = 1, R.seg - 1 do
    local path = segment.path(EVENTS, n)
    for i = #reads, 1, -1 do
      local x = reads[i]
      if x.path == path and x.from == 0 and x.id == R.sealed[n] then
        segs[n] = x.data
        break
      end
    end
    if not segs[n] then return nil, 'no move-on read of segment ' .. n .. ' has identity ' .. tostring(R.sealed[n]) end
  end
  local parts, at = {}, 0
  for _, st in ipairs(R.stretches) do
    if st.from ~= at then return nil, 'the stretches do not tile segment ' .. R.seg end
    local found
    for i = #reads, 1, -1 do
      local x = reads[i]
      if x.path == R.path and x.ino == R.ino and x.from <= st.from and x.from + #x.data >= st.to then
        local b = x.data:sub(st.from - x.from + 1, st.to - x.from)
        if vim.fn.sha256(b) == st.sha then
          found = b
          break
        end
      end
    end
    if not found then return nil, string.format('no read of segment %d holds stretch [%d, %d)', R.seg, st.from, st.to) end
    table.insert(parts, found)
    at = st.to
  end
  if at ~= R.offset then return nil, 'the stretches end at ' .. at .. ', not ' .. R.offset end
  segs[R.seg] = table.concat(parts)
  return fold(segs)
end

---------------------------------------------------------------------------
-- The outside editor

-- An add line of the editor's, its id, kind and body drawn from `rng`
local function add_line(rng, ctx)
  ctx.counter = ctx.counter + 1
  local words = {}
  for i = 1, rng:int(1, 4) do words[i] = rng:pick(WORDS) end
  local lnum = rng:int(1, 3)
  return vim.json.encode({ op = 'add', eid = 'ed-' .. ctx.counter, ts = 1700000000000 + ctx.counter * 1000,
    comment = { id = 'ed' .. rng:hex(14), filename = abs, kind = rng:pick(COMMENT_KINDS),
      body = table.concat(words, ' '), lnum = lnum, end_lnum = lnum } }) .. '\n'
end

local function header_line(jid, n) return vim.json.encode(log.segment_header(jid, n)) .. '\n' end

-- The first byte of segment `n` (inode `ino`) whose rewrite every store
-- notices at its next sync: within TAIL of the furthest complete line any
-- store has read of it, by a read in flight or not. A store that has
-- sealed the segment and is not loading is exempt: its next sync compares
-- the segment's stat. Rs: [k] = store k's reader, or nil.
local function noticed_from(ctx, Rs, n, ino)
  local far = 0
  for k, reads in ipairs(ctx.reads) do
    if not (Rs[k] and Rs[k].seg > n and not ctx.loading[k]) then
      for _, x in ipairs(reads) do
        local nl = x.ino == ino and x.data:match('.*()\n')
        if nl then far = math.max(far, x.from + nl) end
      end
    end
  end
  return far - TAIL + 1
end

-- A targeted rewrite of `region` ('tail', 'behind' or 'sealed') as one
-- scheduler step: the reader position of a store with a reader is taken and
-- 1 to 4 distinct bytes of the region written, each to a different value,
-- never a \n or a header byte. A 'tail' or 'sealed' rewrite writes only
-- bytes every store notices at its next sync (noticed_from). Returns a
-- description, or nil and why it was not taken. Asserts each byte reached
-- its region (Rule 2).
local function rewrite(S, ctx, region, r)
  local readers, Rs = {}, {}
  for k, st in ipairs(ctx.stores) do
    local R = st:run(journal._reader)
    if R and R.seg then
      table.insert(readers, { k = k, R = R })
      Rs[k] = R
    end
  end
  if #readers == 0 then return nil, 'no store has a reader' end
  local pick = r:pick(readers)
  local R = pick.R
  if region == 'sealed_or_tail' then region = (R.seg > 1 and r:int(1, 2) == 1) and 'sealed' or 'tail' end
  local path, lo, hi
  if region == 'sealed' then
    if R.seg < 2 then return nil, 'store ' .. pick.k .. ' reads segment 1' end
    local n = r:int(1, R.seg - 1)
    path = segment.path(EVENTS, n)
    local data = data_of(S, path)
    local h = header_end(data)
    if not h then return nil, 'its sealed segment has no header' end
    lo, hi = math.max(h + 1, noticed_from(ctx, Rs, n, S.paths[path])), #data
  else
    path = R.path
    if S.paths[path] ~= R.ino then return nil, 'its segment was replaced' end
    local h = header_end(data_of(S, path))
    if not h then return nil, 'its segment has no header' end
    if region == 'tail' then
      lo, hi = math.max(h + 1, R.offset - TAIL + 1, noticed_from(ctx, Rs, R.seg, R.ino)), R.offset
    else
      lo, hi = h + 1, R.offset - TAIL
    end
  end
  local data = data_of(S, path)
  local eligible = {}
  for p = lo, math.min(hi, #data) do
    if data:byte(p) ~= 10 then table.insert(eligible, p) end
  end
  if #eligible == 0 then return nil, 'no byte in its ' .. region end
  local seg = tonumber(path:match('(%d+)%.jsonl$'))
  local at = {}
  -- Distinct bytes, so a later write never puts back an earlier one
  for _ = 1, math.min(r:int(1, 4), #eligible) do
    local p = table.remove(eligible, r:int(1, #eligible))
    local old = data_of(S, path):sub(p, p)
    local ch
    repeat
      local i = r:int(1, #ALPHABET)
      ch = ALPHABET:sub(i, i)
    until ch ~= old
    write_at(S, path, p, ch)
    -- Against the reader position itself, not the bounds p was drawn in
    local reached = data_of(S, path):sub(p, p) ~= old
    if region == 'sealed' then
      reached = reached and seg < R.seg
    elseif region == 'tail' then
      reached = reached and S.paths[path] == R.ino and R.offset - TAIL < p and p <= R.offset
    else
      reached = reached and S.paths[path] == R.ino and p <= R.offset - TAIL
    end
    if not reached then error(string.format('the rewrite of byte %d of %s missed its %s', p, path, region), 0) end
    table.insert(at, p - 1)
  end
  ctx.regions[region] = ctx.regions[region] + 1
  return string.format('rewrite %s (store %d at segment %d offset %d): %s bytes %s', region, pick.k, R.seg, R.offset,
    segment.name(seg), table.concat(at, ','))
end

-- Take step `kind` on the simulated dir as it is now (Rule 1): cur is its
-- highest headed segment, after which only a headerless one may follow.
-- Returns a description, or nil and why it was skipped.
local function edit(S, ctx, kind, r)
  local segs = segments(S)
  local last = segs[#segs]
  local _, jid = header_end(data_of(S, segment.path(EVENTS, 1)))
  if not jid then return nil, 'segment 1 has no header' end
  local headed_last = header_end(data_of(S, segment.path(EVENTS, last))) ~= nil
  local cur = headed_last and last or last - 1
  local cur_path, next_path = segment.path(EVENTS, cur), segment.path(EVENTS, cur + 1)
  local next_exists = not headed_last
  if kind == 'seal' then
    if next_exists then return nil, 'a next segment exists' end
    S.bind(next_path, header_line(jid, cur + 1))
    return 'seal: create ' .. segment.name(cur + 1)
  elseif kind == 'torn' then
    if next_exists then return nil, 'a next segment exists' end
    local line = add_line(r, ctx)
    local k = r:int(1, #line - 1)
    local head = line:sub(1, k)
    if data_of(S, cur_path):sub(-1) ~= '\n' then head = '\n' .. head end
    append_to(S, cur_path, head)
    ctx.torn = line:sub(k + 1)
    return string.format('torn: append %d of %d bytes to %s', k, #line, segment.name(cur))
  elseif kind == 'complete' then
    if not ctx.torn then return nil, 'no torn line' end
    append_to(S, cur_path, ctx.torn)
    local n = #ctx.torn
    ctx.torn = nil
    return string.format('complete: append the last %d bytes to %s', n, segment.name(cur))
  elseif kind == 'replace_current' or kind == 'replace_next' then
    local n = kind == 'replace_current' and cur or cur + 1
    local k = r:int(0, 2)
    local bytes = header_line(jid, n)
    for _ = 1, k do bytes = bytes .. add_line(r, ctx) end
    if n == cur then ctx.torn = nil end
    S.bind(segment.path(EVENTS, n), bytes)
    return string.format('%s: rename a new %s (header + %d adds) over it', kind, segment.name(n), k)
  elseif kind == 'remove_next' then
    if next_exists then
      S.paths[next_path] = nil
      return 'remove_next: remove the headerless ' .. segment.name(cur + 1)
    end
    if cur > 1 and data_of(S, cur_path) == header_line(jid, cur) then
      S.paths[cur_path] = nil
      return 'remove_next: remove ' .. segment.name(cur) .. ', holding only its header'
    end
    return nil, 'no next segment'
  elseif kind == 'headerless_next' then
    if next_exists then return nil, 'a next segment exists' end
    local k = r:int(1, 2)
    local bytes = ''
    for _ = 1, k do bytes = bytes .. add_line(r, ctx) end
    S.bind(next_path, bytes)
    return string.format('headerless_next: create %s holding %d adds and no header', segment.name(cur + 1), k)
  elseif kind == 'rewrite_tail' then
    return rewrite(S, ctx, 'sealed_or_tail', r)
  elseif kind == 'rewrite_back' then
    return rewrite(S, ctx, 'behind', r)
  end
  error('the editor takes no ' .. kind, 0)
end

-- Whether a store holds the journal lock
local function locked(S)
  local ino = S.paths[LOC.flock]
  return (ino ~= nil and S.locks[ino] ~= nil) or S.dirs[LOC.lock] ~= nil
end

local function editor(S, ctx, kinds, r)
  return coroutine.create(function()
    local function note(what) table.insert(S.trace, 'editor ' .. what) end
    local function take(kind)
      coroutine.yield()
      while not S.paths[segment.path(EVENTS, 1)] or (LOCKED_KINDS[kind] and locked(S)) do
        if ctx.stores_done == #ctx.stores then return end
        coroutine.yield()
      end
      local done, why = edit(S, ctx, kind, r)
      note(done or (kind .. ' skipped: ' .. why))
    end
    for _, kind in ipairs(kinds) do take(kind) end
    -- As a history closes: every segment headed, no torn line open
    local segs = segments(S)
    if #segs > 0 and not header_end(data_of(S, segment.path(EVENTS, segs[#segs]))) then take('replace_next') end
    if ctx.torn then take('complete') end
  end)
end

---------------------------------------------------------------------------
-- One run

-- One run of `seed` on the history of gen.history(seed, opts): the editor
-- takes its steps that are not a store's, the two stores its adds, updates
-- and deletes (each to a store the seed picks) with syncs where the seed
-- says. After a sync that did not reload, the syncing store's comments must
-- be those of the bytes its reader accepted; after every actor stops, a new
-- store's must be those of the final files.
-- opts: the history's (kinds), and exclusive (each sync runs twice with no
-- other actor between; the second must not reload) and settle (after every
-- actor stops, each store reaches the final files' comments within two
-- syncs).
-- Returns { trace, err, compared, regions, appends, behind }
local function run(seed, opts)
  opts = opts or {}
  local rng = gen.rng(seed * 17 + 1)
  local S = sim_fs.new(rng)
  S.now_ns = 0
  S.mkdirs('/sim')
  local ctx = {
    stores = { new_store(S, gen.rng(seed * 17 + 2), 1001), new_store(S, gen.rng(seed * 17 + 3), 1002) },
    index = {}, reads = { {}, {} }, reloads = { 0, 0 }, counter = 0, stores_done = 0, compared = 0,
    regions = { tail = 0, behind = 0, sealed = 0 }, appends = 0, lock_fd = {}, lock_at = {}, loading = {},
  }
  for k, st in ipairs(ctx.stores) do ctx.index[st] = k end

  -- The steps: the opening seal is the first store's first add, which
  -- creates the journal
  local plan = gen.rng(seed * 17 + 4)
  local actions, edits = { { { 'add' } }, {} }, {}
  for i, step in ipairs(gen.history(seed, opts)) do
    if i > 1 then
      if STORE_KINDS[step.kind] then
        table.insert(actions[plan:int(1, 2)], { step.kind })
      else
        table.insert(edits, step.kind)
      end
      if plan:int(1, 2) == 1 then table.insert(actions[plan:int(1, 2)], { 'sync' }) end
    end
  end
  for k = 1, 2 do table.insert(actions[k], { 'sync' }) end

  local function sync_checked(k, name)
    local before = ctx.reloads[k]
    if opts.exclusive then S.only = name end
    local ok = sync.sync_data()
    -- A review with no journal yet loads on every sync
    if ok and opts.exclusive and journal._reader() then
      local again = ctx.reloads[k]
      if not sync.sync_data() then
        S.only = nil
        return
      end
      if ctx.reloads[k] ~= again then error(name .. ': a sync with no change since the last reloaded', 0) end
    end
    S.only = nil
    if not ok or ctx.reloads[k] ~= before then return end
    local R = journal._reader()
    if not R then return end
    local want, why = accepted(ctx.reads[k], R)
    if not want then error(name .. ': ' .. why, 0) end
    local got = shape(journal.comments())
    if got ~= want then
      error(string.format('%s: after a sync at segment %d offset %d, in memory %s\nthe bytes it accepted hold %s',
        name, R.seg, R.offset, got, want), 0)
    end
    ctx.compared = ctx.compared + 1
  end

  local function actor(k)
    local name = k == 1 and 'one' or 'two'
    local my = gen.rng(seed * 17 + 5 + k)
    return coroutine.create(function()
      for i, a in ipairs(actions[k]) do
        local kind = a[1]
        table.insert(S.trace, name .. ' ' .. kind)
        if kind == 'sync' then
          sync_checked(k, name)
        elseif kind == 'add' then
          store.add({ filename = abs, lnum = my:int(1, 3), kind = my:pick(COMMENT_KINDS),
            body = string.format('s%d %d %s', k, i, my:hex(my:int(8, 40))) })
        else
          local live = journal.comments()
          if #live > 0 then
            local id = live[my:int(1, #live)].id
            if kind == 'update' then
              store.edit(id, 'edited ' .. my:hex(my:int(4, 20)))
            else
              store.remove(id)
            end
          end
        end
      end
      ctx.stores_done = ctx.stores_done + 1
    end)
  end

  -- Instruments: each store's reads and reloads (and whether it is
  -- loading), the lock taken, its syncs under the lock, the writes to
  -- segments, the birth of each file
  local orig_read, orig_open, orig_bind, orig_sync = file.read, migrate.open, S.bind, sync.sync_data
  local orig_flock, orig_write = S.fs.flock, S.fs.write
  file.read = function(path, from, upto, fs)
    local snap, err, code = orig_read(path, from, upto, fs)
    local k = ctx.index[state.current()]
    if snap and fs == S.fs and k then
      table.insert(ctx.reads[k], { path = path, from = snap.from, data = snap.data, ino = snap.stat.ino, id = snap.id })
    end
    return snap, err, code
  end
  migrate.open = function(...)
    local k = ctx.index[state.current()]
    if not k then return orig_open(...) end
    ctx.reloads[k] = ctx.reloads[k] + 1
    ctx.loading[k] = true
    local ok, err, changed = orig_open(...)
    ctx.loading[k] = nil
    return ok, err, changed
  end
  S.bind = function(...)
    local f = orig_bind(...)
    f.born = S.clock
    return f
  end
  S.fs.flock = function(fd, op)
    local ok, code = orig_flock(fd, op)
    if ok and op ~= 8 and S.actor then ctx.lock_fd[S.actor] = fd end
    return ok, code
  end
  -- The locked sync: one started while its actor holds the journal lock
  sync.sync_data = function(...)
    local fd = S.actor and ctx.lock_fd[S.actor]
    local h = fd and S.handles[fd]
    if h and h.path == LOC.flock and S.locks[h.ino] == fd then ctx.lock_at[S.actor] = S.clock end
    return orig_sync(...)
  end
  -- No append behind: a headed next segment there when the store's locked
  -- sync started means the write goes to it, not here
  S.fs.write = function(fd, data, offset)
    local h = S.handles[fd]
    local n = h and h.path and h.path:sub(1, #EVENTS + 1) == EVENTS .. '/' and h.path:match('/(%d+)%.jsonl$')
    if n and S.actor and S.actor ~= 'editor' then
      ctx.appends = ctx.appends + 1
      local succ = S.paths[segment.path(EVENTS, tonumber(n) + 1)]
      local f = succ and S.files[succ]
      local lock_at = ctx.lock_at[S.actor]
      if f and lock_at and f.born <= lock_at and header_end(f.data) and not ctx.behind then
        ctx.behind = string.format('%s appended to %s, whose headed next segment was there at its locked sync',
          S.actor, segment.name(tonumber(n)))
      end
    end
    return orig_write(fd, data, offset)
  end

  local saved_max, notify = config.options.segment_max_bytes, vim.notify
  config.options.segment_max_bytes = MAX_BYTES
  vim.notify = function() end
  local closing = vim.list_extend({}, edits)
  local ok, err = pcall(function()
    local er = gen.rng(seed * 17 + 8)
    local ed = editor(S, ctx, closing, er)
    S.run({
      { name = 'one', co = actor(1), store = ctx.stores[1] },
      { name = 'two', co = actor(2), store = ctx.stores[2] },
      { name = 'editor', co = ed },
    })
    local want = final(S)
    if opts.settle then
      for k, st in ipairs(ctx.stores) do
        local got
        for _ = 1, 2 do
          got = st:run(function()
            sync.sync_data()
            return shape(journal.comments())
          end)
          if got == want then break end
        end
        if got ~= want then error(string.format('store %d did not settle: in memory %s\nthe files hold %s', k, got, want), 0) end
      end
    end
    -- A restart: a new store loads the final files
    local fresh = new_store(S, gen.rng(seed * 17 + 9), 1003)
    local got = fresh:run(function()
      sync.sync_data()
      return shape(journal.comments())
    end)
    if got ~= want then error('after a restart, in memory ' .. got .. '\nthe files hold ' .. want, 0) end
  end)
  file.read, migrate.open, S.bind, S.fs.flock, S.fs.write = orig_read, orig_open, orig_bind, orig_flock, orig_write
  sync.sync_data = orig_sync
  config.options.segment_max_bytes = saved_max
  vim.notify = notify
  return { trace = S.trace, err = not ok and err or nil, compared = ctx.compared, regions = ctx.regions,
    appends = ctx.appends, behind = ctx.behind }
end

local function listing(trace)
  local lines = {}
  for i, t in ipairs(trace) do lines[i] = string.format('  %d. %s', i, t) end
  return table.concat(lines, '\n')
end

-- gen.check over run(seed, opts), then check(res); a failure lists the
-- trace that ran
local function check_runs(name, opts, check)
  local traces = {}
  gen.check(name, function(seed)
    local res = run(seed, opts)
    traces[seed] = res.trace
    if res.err then error(res.err, 0) end
    if check then check(res) end
  end, { listing = function(seed) return listing(traces[seed] or {}) end })
end

-- Property. After a sync that does not reload, a store's comments are
-- those of the bytes its reader accepted, through its position. After every
-- actor stops and a restart, they are those of the final files; with no
-- rewrite behind the tail, two syncs bring each store there too. Each
-- targeted rewrite lands in the region it was aimed at.
-- - Rule 1, accepted bytes only. The expected comments come from
--   gen.oracle, never the plugin's parser or reducer. For a sync it folds,
--   per segment, bytes that store's reader itself read: a sealed segment's
--   from its own move-on read, the current segment's assembled per stretch
--   from its own reads of its inode whose bytes match that stretch (another
--   store's read of the path can hold bytes this reader never accepted).
--   The editor takes each step's segment from the simulated dir when it
--   runs, and keeps the segments contiguous and each before the last
--   headed: only then do gen.oracle and the reader fold the same files.
-- - Rule 2, rewrite coverage. A target region is measured from the reader
--   position in the same scheduler step as the write, never from the
--   file's end (with a torn last line the reader sits before it). A sealed
--   segment's rewrite is seen by the next sync's stat comparison, which
--   needs a new change time on every simulated write. A tail or sealed
--   rewrite writes only bytes every store notices at its next sync; one
--   behind the tail is seen at the next move-on.

assert.run_test('property: races: a sync that does not reload holds the bytes its reader accepted, and once every actor stops two syncs reach the files\' comments', function()
  local compared = 0
  local regions = { tail = 0, behind = 0, sealed = 0 }
  check_runs('races', { settle = true }, function(res)
    compared = compared + res.compared
    for k, v in pairs(res.regions) do regions[k] = regions[k] + v end
  end)
  assert.truthy(compared > 0, 'some sync was compared')
  if (vim.env.QFR_SEED or '') == '' then
    for _, region in ipairs({ 'tail', 'sealed' }) do
      assert.truthy(regions[region] > 0, 'some rewrite landed ' .. region .. ': ' .. vim.inspect(regions))
    end
  end
end)

assert.run_test('property: no append behind: a headed next segment there at the locked sync takes the add', function()
  local appends = 0
  check_runs('no append behind', nil, function(res)
    appends = appends + res.appends
    if res.behind then error(res.behind, 0) end
  end)
  assert.truthy(appends > 0, 'some comment was appended')
end)

assert.run_test('property: it settles: without git steps, at most two syncs reach the files\' comments', function()
  check_runs('it settles', { kinds = NEOVIM_ONLY.kinds, settle = true })
end)

assert.run_test('property: no needless reload: a sync with no change since the last does not reload', function()
  check_runs('no needless reload', { exclusive = true })
end)

-- Without settle: a rewrite behind the tail of a store's current segment is
-- not seen until its next move-on
assert.run_test('property: rewrite back: after rewrites anywhere, a restart shows the files\' comments', function()
  local behind = 0
  check_runs('rewrite back', WITH_BACK, function(res) behind = behind + res.regions.behind end)
  if (vim.env.QFR_SEED or '') == '' then
    assert.truthy(behind > 0, 'some rewrite landed behind the tail')
  end
end)

---------------------------------------------------------------------------
-- The simulator and the editor, by example

assert.run_test('a same-size in-place simulated write changes the path\'s stat identity', function()
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs('/sim')
  S.bind('/sim/f', 'abcdef')
  local before = file.stat_id('/sim/f', S.fs)
  write_at(S, '/sim/f', 2, 'z')
  local after = file.stat_id('/sim/f', S.fs)
  assert.truthy(before ~= after, 'the editor\'s write: ' .. before .. ' then ' .. after)
  local fd = S.fs.open('/sim/f', 'r')
  S.fs.write(fd, 'y', 3)
  S.fs.close(fd)
  assert.truthy(file.stat_id('/sim/f', S.fs) ~= after, 'a write through a handle')
  assert.equals(S.files[S.paths['/sim/f']].data, 'azcyef', 'the same size')
end)

-- A simulation with one store, its journal holding `n` adds of long bodies
-- (segment_max_bytes: max)
local function one_store(n, max)
  local S = sim_fs.new(gen.rng(5))
  S.now_ns = 0
  S.mkdirs('/sim')
  local st = new_store(S, gen.rng(6), 1001)
  local ctx = { stores = { st }, regions = { tail = 0, behind = 0, sealed = 0 }, counter = 0 }
  local saved = config.options.segment_max_bytes
  config.options.segment_max_bytes = max
  st:run(function()
    for i = 1, n do
      assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'comment ' .. i .. ' ' .. string.rep('x', 120) }),
        'add ' .. i)
    end
    sync.sync_data()
  end)
  config.options.segment_max_bytes = saved
  return S, st, ctx
end

-- Sync `st` once: the reloads it made and its comments
local function sync_of(st)
  local reloads, original = 0, migrate.open
  migrate.open = function(...)
    reloads = reloads + 1
    return original(...)
  end
  local ok, got = pcall(st.run, st, function()
    sync.sync_data()
    return shape(journal.comments())
  end)
  migrate.open = original
  if not ok then error(got, 0) end
  return reloads, got
end

assert.run_test('git rewriting a sealed segment in place, or replacing it: the next sync reloads and shows the files', function()
  for _, how in ipairs({ 'rewrite', 'replace' }) do
    local S, st = one_store(8, 700)
    assert.truthy(#segments(S) >= 2, how .. ': sealed: ' .. #segments(S) .. ' segments')
    local path = segment.path(EVENTS, 1)
    local data = data_of(S, path)
    if how == 'rewrite' then
      -- One byte of a body, the same size
      local p = data:find('comment 1 ', 1, true) + 8
      write_at(S, path, p, 'Q')
    else
      local _, jid = header_end(data)
      S.bind(path, header_line(jid, 1) .. add_line(gen.rng(7), { counter = 0 }))
    end
    local reloads, got = sync_of(st)
    assert.equals(reloads, 1, how .. ': the sync reloads')
    assert.equals(got, final(S), how .. ': the comments of the files')
  end
end)

assert.run_test('a rewrite behind the tail, then a headed next: the old reader is stale at move-on and the store settles', function()
  local S, st, ctx = one_store(6, 1000000)
  local R = st:run(journal._reader)
  assert.truthy(R.offset > TAIL + 200, 'read past the tail: ' .. R.offset)
  local done, why = rewrite(S, ctx, 'behind', gen.rng(3))
  assert.truthy(done, 'rewrote behind the tail: ' .. tostring(why))
  local _, jid = header_end(data_of(S, segment.path(EVENTS, 1)))
  S.bind(segment.path(EVENTS, 2), header_line(jid, 2))
  local ret = st:run(function() return reader.read(vim.deepcopy(R), function() end) end)
  assert.equals(ret, 'stale', 'the move-on')
  local want, got = final(S), nil
  for _ = 1, 2 do
    _, got = sync_of(st)
    if got == want then break end
  end
  assert.equals(got, want, 'the store settles on the rewritten journal')
end)

assert.run_test('simulated journal: the same seed gives the same trace', function()
  for _, seed in ipairs({ 1, 9 }) do
    assert.equals(listing(run(seed, WITH_BACK).trace), listing(run(seed, WITH_BACK).trace), 'seed ' .. seed)
  end
end)

assert.run_test('simulated journal: a failure gives its seed, the trace that ran and the assertion', function()
  local saved = vim.env.QFR_SEED
  vim.env.QFR_SEED = nil
  local trace
  local ok, err = pcall(gen.check, 'races', function(seed)
    trace = run(seed, WITH_BACK).trace
    if seed == 4 then error('forced on four', 0) end
  end, { listing = function() return listing(trace) end })
  vim.env.QFR_SEED = saved
  assert.falsy(ok, 'the property failed')
  local prefix = 'races: failed on seed 4 (QFR_SEED=4 replays it)\n'
  assert.equals(err:sub(1, #prefix), prefix, 'starts with the name and the seed')
  assert.truthy(err:find(listing(run(4, WITH_BACK).trace), 1, true), 'lists the trace that ran')
  assert.equals(err:sub(-#'forced on four'), 'forced on four', 'ends with the assertion')
end)

test_helper.cleanup_test_environment()

return assert

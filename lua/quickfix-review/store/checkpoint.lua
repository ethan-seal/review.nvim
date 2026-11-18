-- Checkpoints of a v3 journal (docs/journal.md#checkpoints): the reduced
-- state as of a position (seg, offset) in the journal, in
-- `checkpoints/<seg>-<offset>.json`. Derived and disposable: any of them
-- may be deleted at any time, and one that is invalid is ignored (and
-- deleted by the next GC). Never the source of truth, so a corrupt or stale
-- one costs time, never data.
--
-- { v = 3, state_v = reduce.STATE_VERSION, journal_id, seg, offset, lines,
--   state = { comments, trash, removed }, imports = { sha... },
--   refs = { sha... }, prefix_sha, sealed = { { size, sha }... } }
-- `lines` is how many lines of segment `seg` precede `offset` (for the
-- line numbers of warnings); `refs` the snapshot hashes the segment names
-- up to `offset`. No index is ever written (reduce.persisted).
--
-- The content hashes tie a checkpoint to the bytes it was built from:
-- `prefix_sha` is the sha256 of segment `seg`'s bytes [0, offset), and
-- `sealed` has one { size, sha } per segment 1 .. seg-1, over its whole
-- file. A segment can be replaced with other bytes behind the same header
-- (a git checkout or merge of an in-repo journal), so load checks them
-- every time: a sealed segment's hash is taken again unless this operation
-- already hashed that same file (segment.observer: its whole stat identity
-- unchanged, not its inode or size alone). A checkpoint without them
-- is rejected ('no content hash'), and one whose bytes differ ('content
-- changed'). Either costs a replay from an older checkpoint, never data.
local M = {}

local file = require('quickfix-review.file')
local reduce = require('quickfix-review.reduce')
local segment = require('quickfix-review.store.segment')

local uv = vim.uv or vim.loop

local JSON_NIL = { luanil = { object = true, array = true } }

function M.name(seg, offset) return string.format('%06d-%012d.json', seg, offset) end

-- The checkpoint files in `dir`, newest (furthest position) first:
-- { path, seg, offset }...; and the paths of temp files (`*.tmp.<pid>`)
function M.list(dir)
  local out, tmps = {}, {}
  local handle = uv.fs_scandir(dir)
  while handle do
    local name = uv.fs_scandir_next(handle)
    if not name then break end
    local seg, offset = name:match('^(%d+)%-(%d+)%.json$')
    if seg then
      table.insert(out, { path = dir .. '/' .. name, seg = tonumber(seg), offset = tonumber(offset) })
    elseif name:match('%.tmp%.%d+$') then
      table.insert(tmps, dir .. '/' .. name)
    end
  end
  table.sort(out, function(a, b)
    if a.seg ~= b.seg then return a.seg > b.seg end
    return a.offset > b.offset
  end)
  return out, tmps
end

local function is_list(t)
  if type(t) ~= 'table' then return false end
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n == #t
end

-- A checkpoint's bytes `raw` decoded and checked against the journal `j`
-- ({ events = dir, journal_id }) without reading any segment: the rules of
-- docs/journal.md#checkpoints that need no segment (v, state_v,
-- journal_id, a position, the content hashes present) and a state the
-- reducer accepts. Pure: no IO.
-- Returns: { state (reindexed), imports (set), seg, offset, lines, refs
-- (list of hashes, or nil when it has none), prefix_sha, sealed (the
-- claimed { size, sha } of segments 1 .. seg-1, by number) }, or nil and
-- why it is invalid
function M.decode(raw, j)
  local ok, doc = pcall(vim.json.decode, raw, JSON_NIL)
  if not ok or type(doc) ~= 'table' then return nil, 'does not parse' end
  if doc.v ~= 3 then return nil, 'not v3' end
  if doc.state_v ~= reduce.STATE_VERSION then return nil, 'stale state_v' end
  if doc.journal_id ~= j.journal_id then return nil, 'another journal' end
  if type(doc.seg) ~= 'number' or type(doc.offset) ~= 'number' or doc.offset < 1 then return nil, 'no position' end
  if type(doc.prefix_sha) ~= 'string' or not is_list(doc.sealed) or #doc.sealed ~= doc.seg - 1 then
    return nil, 'no content hash'
  end
  local sealed = {}
  for i, e in ipairs(doc.sealed) do
    if type(e) ~= 'table' or type(e.size) ~= 'number' or type(e.sha) ~= 'string' then return nil, 'no content hash' end
    sealed[i] = { size = e.size, sha = e.sha }
  end
  -- The reducer's own checks of a state: the records are copied, and the
  -- index rebuilt
  local state = reduce.new()
  local ignored = reduce.load_state(state, doc.state)
  if ignored or not is_list(doc.state.comments) or not is_list(doc.state.removed) then return nil, 'bad state' end
  local imports = {}
  for _, sha in ipairs(is_list(doc.imports) and doc.imports or {}) do
    if type(sha) == 'string' then imports[sha] = true end
  end
  local refs
  if is_list(doc.refs) then
    refs = {}
    for _, sha in ipairs(doc.refs) do
      if type(sha) == 'string' and #sha == 64 and sha:match('^%x+$') then table.insert(refs, sha:lower()) end
    end
  end
  return {
    state = state, imports = imports, seg = doc.seg, offset = doc.offset,
    lines = type(doc.lines) == 'number' and doc.lines or 0, refs = refs,
    prefix_sha = doc.prefix_sha, sealed = sealed,
  }
end

-- A decoded checkpoint `doc` (decode) checked against the bytes of journal
-- `j` it was built from. Its own segment is read once, whole (file.read),
-- and that one read answers whether the position is within the segment and
-- on a line start, and the prefix hash (of its bytes before doc.offset);
-- it also holds the lines after the checkpoint, so a reader started there
-- (store/reader.lua: reader.new) parses them from the bytes checked here.
-- Then each sealed segment's size (cheap, by stat), then its hash through
-- `observe` (optional, a new segment.observer(j.events) by default: the
-- operation's observer, shared by every checkpoint it tries).
-- Returns: doc's fields with prefix_sha, snap (the read of segment seg,
-- whole) and sealed (the verified { size, sha, id } of segments 1 ..
-- seg-1, by number), or nil and why it is invalid
function M.verify(doc, j, observe)
  local snap, _, code = file.read(segment.path(j.events, doc.seg), 0)
  if not snap then
    if code == 'ENOENT' then return nil, 'past the end of the journal' end
    return nil, 'unreadable segment'
  end
  local data = snap.data
  if #data < doc.offset then return nil, 'past the end of the journal' end
  if data:sub(doc.offset, doc.offset) ~= '\n' then return nil, 'mid-line' end
  if segment.sha(data:sub(1, doc.offset)) ~= doc.prefix_sha then return nil, 'content changed' end
  for i, e in ipairs(doc.sealed) do
    local st = uv.fs_stat(segment.path(j.events, i))
    if not st or st.size ~= e.size then return nil, 'content changed' end
  end
  observe = observe or segment.observer(j.events)
  local sealed = {}
  for i, e in ipairs(doc.sealed) do
    local h = observe(i)
    if not h or h.size ~= e.size or h.sha ~= e.sha then return nil, 'content changed' end
    sealed[i] = { size = e.size, sha = e.sha, id = h.id }
  end
  return {
    state = doc.state, imports = doc.imports, seg = doc.seg, offset = doc.offset, lines = doc.lines,
    refs = doc.refs, prefix_sha = doc.prefix_sha, snap = snap, sealed = sealed,
  }
end

-- The checkpoint at `path`, read, decoded (decode) and checked against the
-- journal `j` (verify, with `observe`)
-- Returns: what verify returns, or nil and why it is invalid ('unreadable'
-- when the checkpoint itself can't be read)
function M.load(path, j, observe)
  local fh = io.open(path, 'rb')
  if not fh then return nil, 'unreadable' end
  local raw = fh:read('*a')
  fh:close()
  if not raw then return nil, 'unreadable' end
  local doc, why = M.decode(raw, j)
  if not doc then return nil, why end
  return M.verify(doc, j, observe)
end

-- Encode a checkpoint of `state` at (seg, offset) of journal `journal_id`,
-- built from the bytes whose hashes are `prefix_sha` (segment seg's
-- [0, offset)) and `sealed` ({ size, sha } of segments 1 .. seg-1): both
-- required, as a checkpoint without them is never loaded
-- Returns: the JSON, or nil and an error
function M.encode(journal_id, seg, offset, lines, state, imports, refs, prefix_sha, sealed)
  if type(prefix_sha) ~= 'string' or type(sealed) ~= 'table' or #sealed ~= seg - 1 then
    return nil, 'no content hash for the checkpoint'
  end
  local list = {}
  for i = 1, seg - 1 do
    local e = sealed[i]
    if type(e) ~= 'table' or type(e.size) ~= 'number' or type(e.sha) ~= 'string' then
      return nil, 'no content hash of segment ' .. i .. ' for the checkpoint'
    end
    list[i] = { size = e.size, sha = e.sha }
  end
  local ok, encoded = pcall(vim.json.encode, {
    v = 3, state_v = reduce.STATE_VERSION, journal_id = journal_id, seg = seg, offset = offset,
    lines = lines, state = reduce.persisted(state), imports = vim.tbl_keys(imports), refs = refs,
    prefix_sha = prefix_sha, sealed = list,
  })
  if not ok then return nil, 'could not encode the checkpoint' end
  return encoded
end

-- Delete the checkpoints of journal `j` ({ events, journal_id }) in `dir`
-- that are not needed: every temp file (only written under the lock, which
-- the caller holds, so any present is a dead writer's), every invalid one,
-- and the valid ones past the newest `keep`. Call with the lock held. Never
-- touches `events/`.
-- Returns: how many files were deleted
function M.gc(dir, j, keep)
  local list, tmps = M.list(dir)
  local count = 0
  for _, p in ipairs(tmps) do
    if os.remove(p) then count = count + 1 end
  end
  local kept = 0
  -- Each unchanged sealed segment hashed at most once in this GC
  local observe = segment.observer(j.events)
  for _, cp in ipairs(list) do
    if kept < keep and M.load(cp.path, j, observe) then
      kept = kept + 1
    elseif os.remove(cp.path) then
      count = count + 1
    end
  end
  return count
end

-- Write checkpoint `encoded` at (seg, offset) into `dir` durably (temp
-- file, fsync, rename, dir fsync), then GC (see gc). Call with the lock
-- held. Two instances writing the same position write the same bytes.
-- Returns: ok, err
function M.write(dir, j, seg, offset, encoded, mode, keep)
  if vim.fn.isdirectory(dir) == 0 then
    local ok = pcall(vim.fn.mkdir, dir, 'p')
    if not ok or vim.fn.isdirectory(dir) == 0 then return false, 'Could not create ' .. dir end
  end
  local ok, err = segment.durable_write(dir .. '/' .. M.name(seg, offset), encoded, mode)
  if not ok then return false, err end
  M.gc(dir, j, keep)
  return true, nil
end

return M

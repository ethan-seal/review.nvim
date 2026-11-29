-- Adopting an orphaned review (qfr.lua adopt): the review of another storage
-- dir, e.g. the dir the project had before it was moved or renamed (the
-- dir is keyed on the realpath of the project root), copied into the
-- current project's dir. The event segments and snapshots are copied
-- (never hard-linked: the active segment is appended to, and a shared inode
-- would make both reviews share every write). The old dir is read in its
-- own layout: an in-repo
-- review's (another clone's or worktree's .review, told by its
-- marker file events/.gitattributes) or a flat stdpath dir's. It is only
-- read, except for the lock files its own writers take (an in-repo one's
-- under its git-ignored local/).
--
-- The one event adopt appends (to the copied active segment, before the
-- journal is put in place: segments are never rewritten) is a rebase
-- { from_root = the old project root }, when the review holds absolute
-- filenames under it (records logged before filenames were relative): the
-- reader shows them under the current root (record.resolve_filename). The
-- old root is not stored anywhere: it is found among the ancestors of those
-- filenames, as the one whose name and sha256 give the old dir's name
-- (location.resolve's `<name>-<sha256(root):sub(1, 12)>`). A dir not named
-- so (a custom storage_dir), or records logged through a symlinked path,
-- give no root, and adopt copies the journal as it is.
--
-- Into a review stored in the repo, a review with a comment on a file git
-- ignores or outside the repo is refused (see uncommittable): the repo's
-- review is committed, with the commented lines and the file's snapshot.
local M = {}

local journal = require('review.store.journal')
local log = require('review.log')
local location = require('review.store.location')
local lock = require('review.store.lock')
local record = require('review.store.record')
local segment = require('review.store.segment')
local state = require('review.store.state')

-- The paths of the review in storage dir `dir`, in its own layout: the
-- in-repo one (repo_location) when it has the marker file
-- events/.gitattributes, which every in-repo writer creates before its
-- first write and a fresh clone has, the flat one of a stdpath dir
-- otherwise. Never decided from local/ (a fresh clone has none) nor from
-- the dir's name (a storage_dir can be named anything). The one place
-- adopt derives the source's paths, so it takes the locks the source's own
-- writers take. Through `fs`.
local function location_of(dir, fs)
  if fs.lstat(dir .. '/events/.gitattributes') then return location.repo_location(dir) end
  return location.stdpath_location(dir)
end

-- Whether the dir at `loc` already holds a review (location.has_review):
-- structural, so adopting never has to merge two journals
local has_review = location.has_review

-- Whether the review at `loc` is a journal that holds no comment: nothing
-- live, trashed or removed after a replay, and no event other than
-- headers and historical imports in its raw history. Replay skips
-- imports, so a journal holding only a header and imports is empty, but
-- any later event (a delete, clear, update, reply, ...) makes it a review,
-- even when the replay records nothing for it.
local function empty_journal(loc, fs)
  local r = journal.replay(loc.events, fs)
  if not r then return false end
  local st = r.state
  if #st.comments > 0 or next(st.trash) ~= nil or #st.removed > 0 then return false end
  for _, n in ipairs(segment.list(loc.events, fs)) do
    local res = log.read(segment.path(loc.events, n), 0, 0, {}, fs)
    if not res then return false end
    for _, ev in ipairs(res.events) do
      if ev.op ~= 'header' and ev.op ~= 'import' then return false end
    end
  end
  return true
end

-- The project root the storage dir `old_real` was made for, confirmed by
-- its name (see the header), among the ancestors of the absolute filenames
-- in `state` (live and trashed records), or nil
local function old_root(old_real, state)
  local name, hash = vim.fn.fnamemodify(old_real, ':t'):match('^(.+)%-(' .. ('%x'):rep(12) .. ')$')
  if not name then return nil end
  local seen = {}
  local function find(filename)
    if type(filename) ~= 'string' or filename:sub(1, 1) ~= '/' then return nil end
    local dir = filename
    while true do
      dir = dir:match('^(.*)/[^/]*$')
      if not dir or dir == '' then return nil end
      if seen[dir] then return nil end
      seen[dir] = true
      if dir:match('[^/]*$') == name and vim.fn.sha256(dir):sub(1, 12) == hash then return dir end
    end
  end
  for _, r in ipairs(state.comments) do
    local root = find(r.filename)
    if root then return root end
  end
  for _, r in pairs(state.trash) do
    local root = find(r.filename)
    if root then return root end
  end
  return nil
end

-- Copy the file `src` to the new file `dst` (which must not exist) with
-- `src`'s mode, fsync'ed: a copy of the bytes, never a link
-- Through `fs`.
-- Returns: ok, err
local function copy_file(src, dst, fs)
  local st = fs.stat(src)
  local data = location.read_bytes(src, fs)
  if not st or not data then return false, 'Could not read ' .. src end
  local fd, err = fs.open(dst, 'wx', bit.band(st.mode, 511))
  if not fd then return false, 'Could not create ' .. dst .. ': ' .. tostring(err) end
  local n, werr = fs.write(fd, data, 0)
  local synced, serr = true, nil
  if n == #data then synced, serr = fs.fsync(fd) end
  fs.close(fd)
  if n ~= #data or not synced then
    fs.unlink(dst)
    return false, 'Could not write ' .. dst .. ': ' .. tostring(werr or serr or 'short write')
  end
  return true, nil
end

-- A 64-hex run: a snapshot's name (the sha256 of its content)
local SHA_RUN = '%f[%x]' .. ('%x'):rep(64) .. '%f[^%x]'

-- Add to `set` the snapshot names the lines of `data` after its first (the
-- segment header) name
local function add_refs(set, data)
  local nl = data:find('\n', 1, true)
  if not nl then return end
  for sha in data:sub(nl + 1):gmatch(SHA_RUN) do set[sha:lower()] = true end
end

-- Copy the snapshots in `from` named in `names` (a set) that `to` lacks
-- (snapshots are named by the sha of their content, so an existing one is
-- the same). One no event names (an orphan) is not copied. Each is written
-- to a temp (in `tmp_dir`, the in-repo review's local/tmp, else beside it)
-- and then given its name, so in every layout no partial file is ever left
-- under a sha name in snapshots/. Through `fs`.
-- Returns: ok, err
local function copy_snapshots(from, to, tmp_dir, names, fs)
  local entries = fs.entries(from)
  if not entries then return true, nil end
  if not segment.ensure_dir(to, fs) then return false, 'Could not create ' .. to end
  for _, entry in ipairs(entries) do
    local name = entry.name
    if entry.type == 'file' and name:match('^%x+$') and names[name:lower()] and not fs.stat(to .. '/' .. name) then
      local src = from .. '/' .. name
      local st = fs.stat(src)
      local data = location.read_bytes(src, fs)
      if not st or not data then return false, 'Could not read ' .. src end
      local dst = to .. '/' .. name
      local res, err = segment.create_file(dst, data, bit.band(st.mode, 511), segment.tmp_for(dst, tmp_dir), fs)
      if not res then return false, err end
    end
  end
  segment.fsync_dir(to, fs)
  if tmp_dir then segment.fsync_dir(tmp_dir, fs) end
  return true, nil
end

-- Why the review at `old` can't be adopted into `loc`, or nil
-- Returns: reason or nil, the journal's inspect() result, and whether `loc`
-- holds an empty journal (see empty_journal) to be replaced
local function refusal(loc, old, fs)
  local replace = false
  if has_review(loc, fs) then
    if not empty_journal(loc, fs) then
      return 'the current project already has a review in ' .. loc.dir
        .. ' (adopting only copies into a project that has none)'
    end
    replace = true
  end
  local info, err = journal.inspect(old.events, fs)
  if not info then
    return old.dir .. ' holds no v3 review (' .. tostring(err) .. '); a comments.json alone is not a review'
  end
  return nil, info, replace
end

-- The check of the segments staged for an adopt into a review in the repo.
-- The property: after the adopt, every comment a copied event names is on a
-- file git would commit (location.committable), because the review in the
-- repo is committed whole: each comment's lines (its anchor) in the events,
-- and the file's snapshot. Three rules make it hold:
-- - Every record: every event that carries a comment's filename is read,
--   delete and clear included (not just what journal.replay returns), so a
--   comment that was deleted, or whose add is gone, is still checked.
-- - Same bytes: it parses the staged copies, the bytes that are renamed in,
--   so a rewrite of the source (an in-repo one is git's to change) cannot
--   change what was checked.
-- - Fails closed: a non-empty line that does not decode, bytes after the
--   last newline, a record whose filename is not a string, or an event
--   naming an id no record collected has, refuses: its file can't be known.
local DAMAGED = ' has a damaged event, whose file can\'t be checked'

-- The records of the comments `ev` carries, or nil if what it carries is
-- not a list of them (the add, restore and delete events carry one as
-- `comment`, import and clear a list as `comments`)
local function carried(ev)
  if ev.op == 'add' or ev.op == 'restore' or ev.op == 'delete' then
    if ev.comment == nil then return {} end
    return { ev.comment }
  elseif ev.op == 'import' or ev.op == 'clear' then
    if ev.comments == nil then return {} end
    if type(ev.comments) ~= 'table' or not vim.islist(ev.comments) then return nil end
    return ev.comments
  end
  return {}
end

-- Events that name a comment by `id` and carry no filename of their own
local NAMING = { delete = true, restore = true, update = true, reply = true }

-- Why the segments `segs` staged in `staging` can't be committed in the repo
-- `loc`, or nil. `from_root` is the rebase event adopt will append, if any.
-- Returns: a reason (after `Not adopting <dir>: `, see cli.lua), or nil
local function uncommittable(loc, staging, segs, from_root, fs)
  local rebases, known, named, filenames = { from_root }, {}, {}, {}
  for _, n in ipairs(segs) do
    local path = segment.path(staging, n)
    local name = vim.fn.fnamemodify(path, ':t')
    local data = location.read_bytes(path, fs)
    if not data then return 'Could not read ' .. path end
    local seen = {}
    local parsed, perr = log.parse(data, 0, 0, seen, path)
    if not parsed then return perr end
    if next(seen) ~= nil or parsed.offset ~= #data then return name .. DAMAGED end
    for _, ev in ipairs(parsed.events) do
      if ev.op == 'rebase' and type(ev.from_root) == 'string' then table.insert(rebases, ev.from_root) end
      local list = carried(ev)
      if not list then return name .. DAMAGED end
      for _, r in ipairs(list) do
        if type(r) ~= 'table' or type(r.filename) ~= 'string' then return name .. DAMAGED end
        if type(r.id) == 'string' then known[r.id] = true end
        table.insert(filenames, r.filename)
      end
      if NAMING[ev.op] and type(ev.id) == 'string' then table.insert(named, { id = ev.id, seg = name }) end
    end
  end
  for _, nm in ipairs(named) do
    if not known[nm.id] then return nm.seg .. DAMAGED end
  end
  local files = {}
  for _, filename in ipairs(filenames) do
    files[record.resolve_filename(filename, loc.root, rebases)] = true
  end
  local sorted = vim.tbl_keys(files)
  table.sort(sorted)
  local first, refused = nil, 0
  for _, file in ipairs(sorted) do
    local ok, case, why = location.committable(file)
    if not ok then
      refused = refused + 1
      first = first or { file = file, case = case, why = why }
    end
  end
  if not first then return nil end
  local reason = 'it has comments on ' .. location.why_not(first.file, first.case, first.why)
  if refused > 1 then
    reason = reason .. string.format(' (and %d more file%s)', refused - 1, refused > 2 and 's' or '')
  end
  return reason
end

-- Build the journal to adopt in the new dir `staging` (made in
-- `staging_dir`): a copy of each of `info.segs` of `old`, a rebase event to
-- `from_root` when there is one, and in the repo the events/.gitattributes
-- marker; then move it to `loc.events`, an empty journal (`replace`) aside.
-- A failure leaves `staging` for the caller to delete; the repo's marker,
-- moved into it, is put back here.
-- `refs` (a set) is filled with the snapshot names the staged segments name,
-- read from the staged bytes before the move.
-- Through `fs`.
-- Returns: true and the path an empty journal was moved aside to (or nil), or
-- false and a reason
local function stage_and_move(loc, old, info, replace, from_root, staging_dir, tmp_dir, staging, refs, fs)
  if not segment.ensure_dir(staging, fs) then
    return false, 'Could not create ' .. staging
  end
  for _, n in ipairs(info.segs) do
    local cp, cerr = copy_file(segment.path(old.events, n), segment.path(staging, n), fs)
    if not cp then return false, cerr end
    local staged = location.read_bytes(segment.path(staging, n), fs)
    if not staged then return false, 'Could not read ' .. segment.path(staging, n) end
    add_refs(refs, staged)
  end
  if loc.in_repo then
    local why = uncommittable(loc, staging, info.segs, from_root, fs)
    if why then return false, why end
  end
  if from_root then
    local last = segment.path(staging, info.segs[#info.segs])
    local lmode = bit.band((fs.stat(last) or { mode = 420 }).mode, 511)
    local aok, aerr = log.append(last, { log.event('rebase', { from_root = from_root }) }, lmode, fs)
    if not aok then return false, 'Could not write to ' .. last .. ': ' .. tostring(aerr) end
  end
  -- In the repo, events/.gitattributes moves with the journal: the
  -- existing one (its bytes kept) into the staging dir, else a new one,
  -- so the adopted events/ is still marked (and an events/ holding only
  -- it can be replaced). Moved back if the journal can't be moved in.
  local marker, staged_marker, marker_moved
  if loc.in_repo then
    marker, staged_marker = loc.events .. '/.gitattributes', staging .. '/.gitattributes'
    if fs.lstat(marker) then
      local mv, merr = fs.rename(marker, staged_marker)
      if not mv then return false, 'Could not move ' .. marker .. ': ' .. tostring(merr) end
      marker_moved = true
    else
      local res, cerr = segment.create_file(staged_marker, location.GITATTRIBUTES, 420,
        segment.tmp_for(staged_marker, tmp_dir), fs)
      if not res then return false, tostring(cerr) end
    end
  end
  local function restore_marker()
    if not marker_moved then return end
    segment.ensure_dir(loc.events, fs)
    fs.rename(staged_marker, marker)
  end
  segment.fsync_dir(staging, fs)
  -- An empty journal (see empty_journal) is moved aside, and put back if
  -- the new one can't be moved in; an empty events/ (a review never
  -- written to) is replaced
  local aside
  if replace then
    aside = staging_dir .. '/events.replaced-' .. state.pid()
    fs.rmtree(aside)
    local moved, merr = fs.rename(loc.events, aside)
    if not moved then
      restore_marker()
      return false, 'Could not move ' .. loc.events .. ' aside: ' .. tostring(merr)
    end
  elseif fs.stat(loc.events) then
    fs.rmdir(loc.events)
  end
  local renamed, rerr = fs.rename(staging, loc.events)
  if not renamed then
    if aside then fs.rename(aside, loc.events) end
    restore_marker()
    return false, 'Could not move ' .. staging .. ' to ' .. loc.events .. ': ' .. tostring(rerr)
  end
  return true, aside
end

-- Copy the journal of the storage dir `old_dir` into the current project's
-- (per-project) storage dir, which must hold no review. `old_dir` is read
-- in its own layout (see location_of). Both reviews' locks are held while
-- copying. Does not sync: the caller does.
-- Both reviews' files are reached through the current store's fs
-- (state.fs()), the old review's lock taken as the current store; only the
-- files git is asked about are the user's, on disk.
-- Returns: true and the number of segments copied, or false and a reason
function M.adopt(old_dir)
  if type(old_dir) ~= 'string' or old_dir == '' then return false, 'no directory given' end
  local fs = state.fs()
  local loc = state.review()
  if not loc.per_project then
    return false, 'adopting needs the default per-project storage dir (storage_file or storage_dir is set)'
  end
  local old_real = fs.realpath(vim.fn.fnamemodify(vim.fs.normalize(old_dir), ':p'))
  if not old_real or not segment.is_dir(old_real, fs) then return false, old_dir .. ' is not a directory' end
  local cur_real = fs.realpath(loc.dir)
  if old_real == loc.dir or old_real == cur_real then
    return false, old_dir .. ' is the current project\'s own storage dir'
  end
  local old = location_of(old_real, fs)
  local why = refusal(loc, old, fs)
  if why then return false, why end
  -- An in-repo source's lock files go under its git-ignored local/: seeded
  -- (local/.gitignore) before any lock is taken, as its own writers do, so
  -- no lock file is ever visible to git. Nothing for a flat source.
  local _, terr = location.ensure_tmp(old, fs)
  if terr then return false, terr end

  local got, ok, res = journal.locked(loc, function()
    local lok, cok, cres = lock.with_lock(old, function()
      -- Again under the locks: another Neovim may have written meanwhile
      local reason, info, replace = refusal(loc, old, fs)
      if reason then return false, reason end
      ---@cast info -?
      local replayed, perr = journal.replay(old.events, fs)
      if not replayed then return false, old.dir .. ': ' .. tostring(perr) end
      local from_root = old_root(old.dir, replayed.state)
      -- Copied into a staging dir beside events/ (in the repo, in
      -- local/tmp), then renamed into place, so a reader sees no journal or
      -- all of it
      local tmp_dir, terr = location.ensure_tmp(loc, fs)
      if terr then return false, terr end
      local staging_dir = tmp_dir or loc.dir
      local staging = staging_dir .. '/events.adopt-' .. state.pid()
      fs.rmtree(staging)
      local refs = {}
      local moved, aside = stage_and_move(loc, old, info, replace, from_root, staging_dir, tmp_dir, staging, refs, fs)
      if not moved then
        fs.rmtree(staging)
        return false, aside
      end
      segment.fsync_dir(loc.dir, fs)
      if tmp_dir then segment.fsync_dir(tmp_dir, fs) end
      if aside then fs.rmtree(aside) end
      local sok, serr = copy_snapshots(old.snapshots, loc.snapshots, tmp_dir, refs, fs)
      if not sok then
        vim.notify('review: adopted the review, but not all of its snapshots: ' .. tostring(serr),
          vim.log.levels.WARN)
      end
      return true, #info.segs
    end, state.current(), fs)
    if not lok then return false, cok end
    return cok, cres
  end, fs)
  if not got then return false, ok end
  return ok, res
end

return M

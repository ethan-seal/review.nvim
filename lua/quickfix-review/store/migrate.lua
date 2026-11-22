-- Getting a review into its journal (docs/journal.md) and opening it (open):
-- starting a journal from the project's comments.json (or loading it
-- read-only when its dir is not writable), and noticing a comments.json
-- that reappears next to a journal.
local M = {}

local journal = require('quickfix-review.store.journal')
local location = require('quickfix-review.store.location')
local log = require('quickfix-review.log')
local notify = require('quickfix-review.notify')
local record = require('quickfix-review.store.record')
local segment = require('quickfix-review.store.segment')
local storage = require('quickfix-review.storage')
local utils = require('quickfix-review.utils')

local uv = vim.uv or vim.loop

-- The plugin's root (this file is <root>/lua/quickfix-review/store/migrate.lua),
-- found as scripts/qfr.lua finds it, for the qfr.lua adopt command the
-- moved-to-repo warning gives
local source = (debug.getinfo(1, 'S').source:gsub('^@', ''))
local plugin = vim.fn.fnamemodify(vim.fn.resolve(vim.fn.fnamemodify(source, ':p')), ':h:h:h:h')

-- Load the records of a comments.json (its raw bytes): upgraded, normalized,
-- hand-copied duplicate ids split, and records that can't be shown dropped
-- with a warning. `backup` is where the original is kept (the
-- comments.json.pre-log.bak of a migration), or nil when it is left in place
-- (loaded read-only). A relative filename resolves against `root` (the
-- project root; nil for an explicit storage_file).
-- Returns: records, or nil and an error
local function load_records(raw, path, backup, root)
  local list, err = storage.parse(raw, path)
  if not list then return nil, err end
  local loaded, seen, dropped = {}, {}, 0
  for _, item in ipairs(list) do
    local c = type(item) == 'table' and record.normalize(item, root) or nil
    if not c then
      dropped = dropped + 1
    else
      -- A hand-copied comment shares its id; give the copy its own, so
      -- remove(id) never deletes both
      if seen[c.id] then c.id = record.new_id() end
      seen[c.id] = true
      table.insert(loaded, c)
    end
  end
  if dropped > 0 then
    local kept = backup and ('original kept at ' .. backup)
      or 'storage is read-only; the file is unchanged'
    vim.notify(string.format('quickfix-review: dropped %d comment(s) with an invalid line number or no file in %s;'
      .. ' %s', dropped, path, kept), vim.log.levels.WARN)
  end
  return loaded
end

-- The records as written to the journal at `loc` (see record.relativize)
local function serialise_all(records, loc)
  local out = {}
  for i, c in ipairs(records) do out[i] = record.relativize(storage.serialise(c), loc) end
  return out
end

-- An explicit storage_file that is the old global default file: it is
-- never renamed away (older versions import from it)
local function is_legacy_global(loc)
  return loc.explicit == true and utils.files_match(loc.path, vim.fn.stdpath('data') .. '/quickfix-review.json')
end

-- Whether the review at `loc` has a journal (any segment)
local function has_journal(loc)
  return #segment.list(loc.events) > 0
end

-- Start the journal from `events` (an import): segment 1, created complete
-- with its header, with `mode`. Call with the lock held.
-- Returns: ok, err
local function start_journal(loc, events, mode)
  local created, err = journal.create(loc, events, mode)
  if not created then return false, 'Could not write ' .. segment.path(loc.events, 1) .. ': ' .. tostring(err) end
  return true, nil
end

-- Where to keep comments.json (at `path`) when it is moved aside:
-- comments.json.pre-log.bak, or, when an earlier migration's backup already
-- has that name, comments.json.pre-log.<unix ms>.bak (never overwritten).
-- Call with the lock held.
local function backup_name(path)
  local plain = path .. location.MIGRATED
  if not uv.fs_stat(plain) then return plain end
  local sec, usec = uv.gettimeofday()
  local stem = path .. '.pre-log.' .. string.format('%d', sec * 1000 + math.floor(usec / 1000))
  local bak, n = stem .. '.bak', 1
  while uv.fs_stat(bak) do
    bak, n = stem .. '-' .. n .. '.bak', n + 1
  end
  return bak
end

-- Move comments.json into a new journal: under the lock, create segment 1
-- holding the header and an import of its comments (with the sha256 of its
-- bytes), then rename it to comments.json.pre-log.bak (see backup_name),
-- which keeps the original bytes. A crash before the rename is finished by
-- the next sync, which finds the import's sha256 in the journal. An unreadable
-- comments.json is refused: nothing is written and the file is left alone.
-- Returns: ok (boolean), err (string or nil)
local function migrate_json(loc)
  local got, ok, err = journal.locked(loc, function()
    if has_journal(loc) then return true end -- another Neovim did it
    local src = uv.fs_stat(loc.path)
    if not src then return true end
    local raw = location.read_bytes(loc.path)
    if not raw then return nil, 'Could not read ' .. loc.path end
    local bak = backup_name(loc.path)
    local records, lerr = load_records(raw, loc.path, bak, loc.root)
    if not records then return nil, lerr end
    local import = log.event('import', { source_sha256 = vim.fn.sha256(raw), comments = serialise_all(records, loc) })
    local sok, serr = start_journal(loc, { import }, bit.band(src.mode, 511))
    if not sok then return nil, serr end
    -- The old global default file stays in place (older versions import
    -- from it); the journal's import sha256 marks it done
    if is_legacy_global(loc) then return true end
    local renamed, rerr = uv.fs_rename(loc.path, bak)
    if not renamed then
      vim.notify(string.format('quickfix-review: migrated %s into %s but could not rename it: %s',
        loc.path, loc.events, tostring(rerr)), vim.log.levels.WARN)
    end
    return true
  end)
  if not got then return false, ok end
  return ok == true, err
end

-- comments.json in a storage dir that is not writable, so it can't be
-- migrated: load it read-only (as if imported, but nothing is written),
-- again only when it changes. Changes are refused (see mutate_at).
-- Returns: ok (boolean), err (string or nil), changed (boolean)
local function load_readonly(loc, src)
  local key = string.format('%d:%d.%d', src.size, src.mtime.sec, src.mtime.nsec)
  if journal.key() == loc.events and journal.readonly_key() == key then return true, nil, false end
  local raw = location.read_bytes(loc.path)
  if not raw then return false, 'Could not read ' .. loc.path end
  local records, err = load_records(raw, loc.path, nil, loc.root)
  if not records then return false, err end
  journal.load_readonly(loc, serialise_all(records, loc), key)
  return true, nil, true
end

-- An in-repo review (<root>/.quickfix-review) with no journal whose root
-- still has a review in its old stdpath dir (location.stdpath_dir, the
-- default before reviews moved into the repo): that review is not imported
-- or adopted automatically (adopt only reads it, on qfr.lua adopt). Told
-- once per session per root.
-- Returns: nothing
local function moved_to_repo(loc)
  if not loc.in_repo then return end
  local old = location.stdpath_location(location.stdpath_dir(loc.root))
  if not location.has_review(old) then return end
  local r = journal.inspect(old.events) and journal.replay(old.events)
  local msg
  if r then
    msg = string.format("this project's review is now kept in %s; run  nvim --clean -l %s adopt %s  from the"
      .. ' project before adding comments here to bring over the %d comment(s) in the old location', loc.dir,
      vim.fn.shellescape(plugin .. '/scripts/qfr.lua'), vim.fn.shellescape(old.dir), #r.state.comments)
  else
    msg = string.format("this project's review is now kept in %s; the old review at %s is from a version"
      .. ' before the v3 journal (or can\'t be read), which qfr.lua adopt can\'t bring over; it is left as it is',
      loc.dir, uv.fs_stat(old.path) and old.path or old.dir)
  end
  notify.once('moved:' .. loc.root, msg, vim.log.levels.WARN)
end

-- There is no journal: migrate comments.json into a new one (or load it
-- read-only if its dir is not writable), or leave it to the first change
-- to start. The legacy global file is never read.
-- Returns: ok (boolean), err (string or nil), changed (boolean: what is
-- shown was replaced)
function M.init_storage(loc)
  local src = uv.fs_stat(loc.path)
  if src and not uv.fs_access(loc.dir, 'W') then return load_readonly(loc, src) end
  -- No longer read-only: what was shown is migrated now, or gone
  local was_readonly = journal.mode() == 'readonly'
  if was_readonly then journal.switch(loc) end
  local ok, err = true, nil
  if src then
    ok, err = migrate_json(loc)
  elseif not loc.explicit then
    moved_to_repo(loc)
  end
  return ok, err, was_readonly
end
-- Open the review at `loc`: load its journal (every event), or, with none
-- yet, init_storage (comments.json, or nothing) and then
-- load it
-- Returns: ok, err, changed (what is shown was replaced)
function M.open(loc)
  local was = journal.mode()
  local function load()
    local ok, err = journal.load(loc)
    if not ok then return false, err, was ~= nil end
    return true, nil, true
  end

  if has_journal(loc) then return load() end

  -- None yet: nothing is shown until something starts the journal
  local ok, err, replaced = M.init_storage(loc)
  if not ok then return false, err, replaced or (was ~= nil and was ~= 'readonly') end
  if has_journal(loc) then return load() end
  if journal.mode() ~= 'readonly' and was ~= nil then
    journal.switch(loc)
    return true, nil, true
  end
  return true, nil, replaced or false
end

-- comments.json versions (path:size:mtime) already looked at
local reappeared_seen = {}

-- comments.json next to an existing journal: either a migration that
-- crashed before its rename (the journal holds an import with its sha256),
-- which is finished now, or something wrote it after the migration (an
-- external tool, an older plugin). That one is not read, and not deleted:
-- warn once.
function M.check_reappeared(loc)
  -- The legacy global file is left in place by design (see migrate_json)
  if is_legacy_global(loc) then return end
  local st = uv.fs_stat(loc.path)
  if not st then return end
  local key = string.format('%s:%d:%d.%d', loc.path, st.size, st.mtime.sec, st.mtime.nsec)
  if reappeared_seen[key] then return end
  reappeared_seen[key] = true
  local raw = location.read_bytes(loc.path)
  if raw and journal.has_import(vim.fn.sha256(raw)) then
    journal.locked(loc, function()
      if uv.fs_stat(loc.path) then uv.fs_rename(loc.path, backup_name(loc.path)) end
    end)
    return
  end
  vim.notify(string.format('quickfix-review: %s reappeared next to the review journal %s; it is not read'
    .. ' (the journal is the review) and is left alone', loc.path, loc.events), vim.log.levels.WARN)
end

return M

-- The review a file belongs to, and running work in it.
--
-- A review is found from the global cwd (store/location.lua resolve): the
-- default store follows it, and the CLI keeps working on it. A file's own
-- review is the in-repo review of the git worktree holding the file,
-- wherever Neovim was started: opening a repo's file from outside the repo
-- comments in that repo, and two repos open side by side each keep their
-- own. A one-shot command (summary, clear, export, restore, history, load,
-- next/previous comment, ID completion) runs in the review of the buffer it
-- is invoked from: its file's, or the cwd's for a buffer with no file. The
-- pickers (:ReviewList, :ReviewTrash) are bound the same way, for as long as
-- they are open.
--
--   for_file(file)  the file's scope: the default (cwd) one, or the one of its
--                   worktree. A scope is { store } (store/state.lua): run(sc,
--                   fn) runs fn with that store current and its review pinned.
--   for_action(file) / capture(sc)  the scope, captured: it also holds the
--                   review it had then ({ store, loc }), and run() keeps to
--                   that journal even after the cwd has moved to another.
--                   The journal's store is the cwd's when the cwd is in that
--                   review now, else the review's own: one store per journal.
--   for_command()   the captured scope of the current buffer, for a one-shot
--                   command or a picker: its file's review, or the cwd's.
--   hold(sc)        keep a captured scope's review synced while a picker
--                   shows it (see sync_displayed).
--
-- The cwd's scope is used for: an explicit storage_file or storage_dir, a
-- buffer that is not a file, a file of the worktree the cwd is in, and a file
-- outside git whose parent directory is the cwd's own project root (it is the
-- same journal, so the same store: the cwd route and the file route always
-- agree). A file outside any git worktree (git said so) has the local review
-- of its parent directory (location.parent), wherever the cwd is: files in a
-- folder share a review, a subfolder has its own. When git gives no answer
-- for the file (nil, why) the file's review is unknown and nothing is
-- guessed: file actions warn (for_action), background work skips the file.
--
-- Property: each file operation stays in its selected review; each visible
-- file draws from its own review.
--
--   open comment editor in A -> enter B in another split -> save A's editor
--   edit event lands in A; B's journal and signs are unchanged
--
-- Rules that keep it:
--  * Capture: the scope is chosen where a file action starts (or a buffer
--    event fires, from the event's buffer), before anything is prompted or
--    deferred, and every later step (eligibility, snapshot IO, the write)
--    runs through run(sc, ...). A callback never reselects it from the
--    current window or cwd.
--  * Isolation: rendered state (tracking marks and the position cache, see
--    track.lua; the drawn-at cache, see signs.lua) is kept per review, and
--    a redraw prunes only the review it redraws. Displayed reviews are
--    synced on focus and idle (sync_displayed).
--  * Subscription: an open picker holds its captured scope (hold), so its
--    review is synced on focus and idle though no buffer shows it, and
--    subscribes to that journal's changes (store.subscribe by events dir),
--    wherever they are read: a change in another review never redraws it.
--    Closing the picker releases both; a redraw queued before it does
--    nothing (see picker_refresh.follow).
local M = {}

local config = require('review.config')
local location = require('review.store.location')
local state = require('review.store.state')
local store = require('review.store')
local sync = require('review.store.sync')
local utils = require('review.utils')

-- The scope of the cwd's review: the default store
M.cwd = { store = state.default() }

-- The store of each review other than the default store's, by its events dir
-- (scope.lua makes one on first use, kept for the session): a git worktree's
-- review the cwd is not in, or the review a captured scope (see capture) had
-- when the cwd has since moved. One store per journal, whoever asks.
local stores = {}

-- The scope of each git worktree's review the cwd is not in, by the
-- worktree's toplevel (a realpath)
local worktrees = {}

-- The scope of each parent directory's local review (files outside git), by
-- the parent (a realpath)
local parents = {}

-- The store on the review at `loc`: shown (its changes redraw the signs) and
-- given the process's own pid, as the default store has: a review is shared
-- with other Neovims, which judge its lock and temp files by the pid they
-- name (a made-up one would read as dead)
local function store_on(loc)
  local s = stores[loc.events]
  if not s then
    s = state.new({
      review = function() return loc end, shown = true, pid = function() return vim.uv.os_getpid() end,
    })
    stores[loc.events] = s
  end
  return s
end

-- Whether a storage option is set: the review is then one place, whatever
-- the file (see location.resolve)
local function explicit_storage()
  local opts = config.options
  if opts.storage_file ~= nil then return true end
  local dir = opts.storage_dir
  return type(dir) == 'function' or (type(dir) == 'string' and dir ~= '')
end

-- The directory git is asked about for `file`: its parent, resolved through
-- the file's own identity (utils.path_key) when the file exists, else the
-- resolved parent, else the parent in its normalized absolute form
local function git_dir(file)
  local key, resolved = utils.resolved_key(file)
  if resolved then return vim.fn.fnamemodify(key, ':h') end
  return utils.path_key(vim.fn.fnamemodify(key, ':h'))
end

-- The scope of `file`'s review.
-- Returns: the scope; or nil and why when git gave no definitive answer
-- (the review is unknown; retry later)
function M.for_file(file)
  if file == nil or file == '' or utils.is_unresolved(file) or explicit_storage() then
    return M.cwd
  end
  -- A name with a URL scheme (oil://, term://) is no path: nothing to ask git
  if file:match('^%a[%w+.-]*://') then return M.cwd end
  local parent = git_dir(file)
  local top, transient, why = utils.git_toplevel(parent)
  if transient then return nil, why end
  if not top then
    local loc = location.parent(parent)
    if M.cwd.store:run(location.resolve).events == loc.events then return M.cwd end
    local sc = parents[parent]
    if not sc then
      sc = { store = store_on(loc), root = parent }
      parents[parent] = sc
    end
    return sc
  end
  local root = utils.realpath(top)
  -- The cwd's review, as an operation in progress sees it (a pinned one)
  if M.cwd.store:run(location.resolve).events == root .. '/.review/events' then return M.cwd end
  local sc = worktrees[root]
  if not sc then
    sc = { store = store_on(location.worktree(root)), root = root }
    worktrees[root] = sc
  end
  return sc
end

-- The scope of the file shown in buffer `buf`. A buffer that is not a file
-- (a float, a scratch buffer) belongs to the cwd's.
-- Returns: the scope, and the file's name (see utils.get_real_filepath); or
-- nil when git gave no answer; or the cwd's scope and '' for a buffer with no
-- name
function M.for_buffer(buf)
  local name = utils.get_real_filepath(buf)
  if name == '' then return M.cwd, '' end
  local buftype = vim.bo[buf].buftype
  if buftype ~= '' and buftype ~= 'acwrite' and not utils.is_special_buffer(buf) then return M.cwd, name end
  local sc = M.for_file(name)
  if not sc then return nil end
  return sc, name
end

-- The warning for a file action on `file` whose review is unknown
function M.undetermined(file)
  return 'review: could not determine the review for ' .. vim.fn.fnamemodify(file, ':p')
    .. '; try again when Git responds'
end

-- The scope `sc` as it is now, for work that runs later: the same store and
-- the review it has now (`loc`), so run() keeps to that journal even if the
-- cwd has moved to another review by then (the cwd's scope follows the cwd).
function M.capture(sc)
  return { store = sc.store, root = sc.root, loc = sc.store:run(state.review) }
end

-- The scope of `file` for an interactive file action, captured (see
-- capture): nil, after the warning that its review could not be determined,
-- when git gave no answer
function M.for_action(file)
  local sc = M.for_file(file)
  if sc then return M.capture(sc) end
  vim.notify(M.undetermined(file), vim.log.levels.WARN)
  return nil
end

-- The scope of the current buffer for a one-shot command, captured (see
-- capture), chosen before the command asks or defers anything: nil, after
-- the warning that its review could not be determined, when git gave no
-- answer for its file
function M.for_command()
  local buf = vim.api.nvim_get_current_buf()
  local sc = M.for_buffer(buf)
  if sc then return M.capture(sc) end
  vim.notify(M.undetermined(utils.get_real_filepath(buf)), vim.log.levels.WARN)
  return nil
end

-- Call fn(...) in scope `sc`: its store current, its review resolved once
-- and pinned (store.with_location), so everything fn does (eligibility,
-- snapshots, syncs, changes) uses it, however long the cwd and the current
-- window change meanwhile. A captured scope runs in the store of the review
-- it captured: the cwd's store when the cwd has that review now (the cwd
-- moved into a worktree's review, or back to its own), else the review's own
-- store. One store per journal, so a write's render reaches the signs and
-- the pickers.
-- Returns: what fn returns
function M.run(sc, fn, ...)
  local args = vim.F.pack_len(...)
  local st = sc.store
  if sc.loc then
    st = M.cwd.store:run(location.resolve).events == sc.loc.events and M.cwd.store or store_on(sc.loc)
  end
  return st:run(location.with_location, function() return fn(unpack(args, 1, args.n)) end)
end

-- Inside run(sc, ...): bring the review's comments up to date without
-- rendering them (a redraw follows). The cwd's review is read by the
-- renders of its own changes and by store.all.
function M.load(sc)
  if sc ~= M.cwd then sync.sync_data() end
end

-- The scopes of the files in the loaded buffers, the cwd's first
function M.displayed()
  local out, seen = { M.cwd }, { [M.cwd] = true }
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      local sc = M.for_buffer(buf)
      if sc and not seen[sc] then
        seen[sc] = true
        table.insert(out, sc)
      end
    end
  end
  return out
end

-- The captured scopes held open (see hold), by their release token
local held = {}

-- Keep the review of captured scope `sc` synced (sync_displayed) though no
-- buffer shows it, as long as an open picker lists it.
-- Returns: a function that releases it
function M.hold(sc)
  local token = {}
  held[token] = sc
  return function() held[token] = nil end
end

-- Sync the review of the cwd, of every file shown and of every held scope
-- (opts: as for store.all). A change redraws the signs (see view.render).
function M.sync_displayed(opts)
  for _, sc in ipairs(M.displayed()) do
    M.run(sc, store.all, opts)
  end
  for _, sc in pairs(held) do
    M.run(sc, store.all, opts)
  end
end

return M

-- Sweeping the temp files crashed writers left behind.
--
-- Snapshots are never collected: one whose event never landed (a crash or a
-- failed append between snapshots.put and the append) stays as an orphan.
-- That only follows a failure, and costs one file's size.
local M = {}

local location = require('quickfix-review.store.location')
local log = require('quickfix-review.log')

local uv = vim.uv or vim.loop

-- Temp files (<name>.tmp.<pid>) a crashed writer left behind: those of
-- storage.atomic_write in snapshots/, of an older version's `.refs` writes in events/,
-- and the segment.create temps beside events/; in the repo, every temp file and adopt's staging
-- dirs (events.adopt-<pid>, events.replaced-<pid>) in local/tmp. Swept once
-- a session (no lock: a dead pid has no writer), when the writer's pid is
-- dead and the file is older than TMP_MAX_AGE; a live (or reused) pid's
-- file is kept, as another Neovim may be mid-write. In the review's own dir,
-- which may be a user's directory (storage_file, storage_dir), only the
-- exact names this plugin writes there are matched.
local TMP_MAX_AGE = 3600

function M.sweep_tmp(loc)
  local now = os.time()
  -- `dirs`: pid_of may also match staging dirs, removed whole
  local function sweep(dir, pid_of, dirs)
    local handle = uv.fs_scandir(dir)
    while handle do
      local name = uv.fs_scandir_next(handle)
      if not name then break end
      local pid = tonumber(pid_of(name))
      if pid then
        local path = dir .. '/' .. name
        local st = dirs and uv.fs_lstat(path) or uv.fs_stat(path)
        if st and (st.type == 'file' or (dirs and st.type == 'directory'))
            and now - st.mtime.sec > TMP_MAX_AGE and not log.pid_alive(pid) then
          if st.type == 'directory' then vim.fn.delete(path, 'rf') else os.remove(path) end
        end
      end
    end
  end
  local function any(name) return name:match('^.+%.tmp%.(%d+)$') end
  sweep(loc.snapshots, any)
  sweep(loc.events, any)
  local events_name = vim.fn.fnamemodify(loc.events, ':t')
  sweep(vim.fn.fnamemodify(loc.events, ':h'), function(name)
    local base, pid = name:match('^(.+)%.tmp%.(%d+)$')
    return base == events_name and pid or nil
  end)
  if loc.tmp then
    sweep(loc.tmp, function(name)
      return name:match('^.+%.tmp%.(%d+)$') or name:match('^events%.adopt%-(%d+)$')
        or name:match('^events%.replaced%-(%d+)$')
    end, true)
  end
end

-- Sweep the review's temp files once this session, 5s after startup (not
-- in the test suite, which sets vim.g._quickfix_review_no_startup_sweep)
function M.schedule_startup_sweep()
  if vim.g._quickfix_review_startup_sweep or vim.g._quickfix_review_no_startup_sweep then return end
  vim.g._quickfix_review_startup_sweep = true
  vim.defer_fn(function()
    local ok, err = pcall(M.sweep_tmp, location.resolve())
    if not ok then vim.notify('quickfix-review: temp file sweep failed: ' .. tostring(err), vim.log.levels.DEBUG) end
  end, 5000)
end

return M

-- Test initialization for quickfix-review
-- This file sets up the testing environment

-- Refuse non-hermetic runs: scripts/test.sh redirects XDG_DATA_HOME and the
-- working directory to throwaway dirs, so tests never touch real user data or
-- leave files in the repo. A test file run directly with nvim would not.
local function refuse(why)
  error('quickfix-review tests must run hermetically (' .. why
    .. '): use scripts/test.sh [test/test_x.lua ...]', 0)
end
if vim.env.QFR_TEST_HERMETIC ~= '1' then refuse('QFR_TEST_HERMETIC is not set') end
for _, var in ipairs({ 'QFR_TEST_ROOT', 'QFR_TEST_WORKDIR', 'XDG_DATA_HOME' }) do
  if (vim.env[var] or '') == '' then refuse(var .. ' is not set') end
end
if vim.env.HOME and vim.fs.normalize(vim.env.XDG_DATA_HOME)
    == vim.fs.normalize(vim.env.HOME .. '/.local/share') then
  refuse('XDG_DATA_HOME is the real data home')
end

-- Load this checkout, then work in the throwaway dir so relative writes
-- (test_file.txt) land there. The dir is fixed, so re-running this is harmless.
vim.opt.runtimepath:prepend(vim.env.QFR_TEST_ROOT)
vim.cmd.cd(vim.env.QFR_TEST_WORKDIR)

-- Clear every cached module of the plugin (store/* included), so each test
-- file starts from fresh module state
for name in pairs(package.loaded) do
  if name:match('^quickfix%-review') then package.loaded[name] = nil end
end

-- The 5s startup temp-file sweep must never fire mid-suite (tests plant
-- temp files); store.sweep_tmp is called directly instead
vim.g._quickfix_review_no_startup_sweep = true

-- Source plugin/ as Neovim's startup would have, had this checkout been on
-- the runtimepath then (--clean, and the rtp is only prepended above), so the
-- user commands (:ReviewReanchor, :ReviewHistory...) exist in every test file
-- run alone. The plugin's own guard makes it a no-op once sourced.
vim.cmd.runtime('plugin/quickfix-review.lua')

-- Load the plugin
local quickfix_review = require('quickfix-review')

-- Mock input function for testing
local original_input = vim.fn.input
vim.fn.input = function(prompt)
  return 'Test comment'
end

-- Test helper functions
local M = {}

-- The real vim.fn.input, for a test that drives the prompt with feedkeys
M.real_input = original_input

-- The repo root (cwd is the throwaway work dir)
M.root = vim.env.QFR_TEST_ROOT

-- Never touch the real review in stdpath('data')
M.storage_file = vim.fn.tempname() .. '-quickfix-review.json'

-- The journal (events) and the lock of a review kept in the explicit
-- storage file `file` (see store/location.lua), and where an older version
-- of the plugin kept its checkpoints
function M.events_path(file) return (file or M.storage_file) .. '.events' end
function M.checkpoints_path(file) return (file or M.storage_file) .. '.checkpoints' end
-- Segment `n` (default 1) of the journal of `file`
function M.segment_path(n, file) return string.format('%s/%06d.jsonl', M.events_path(file), n or 1) end
function M.lock_path(file) return (file or M.storage_file) .. '.lock' end
-- The flock'ed lock file (the lock path above is the mkdir fallback's)
function M.flock_path(file) return (file or M.storage_file) .. '.journal.lock' end

-- Every file a review in `file` (default: the test storage file) may leave:
-- a file at that path, the journal, the lock
function M.remove_storage(file)
  file = file or M.storage_file
  os.remove(file)
  -- Stale locks broken by renaming them aside
  for _, p in ipairs(vim.fn.glob(M.lock_path(file) .. '.stale-*', true, true)) do vim.fn.delete(p, 'rf') end
  vim.fn.delete(M.lock_path(file), 'rf')
  os.remove(M.flock_path(file))
  vim.fn.delete(file .. '.snapshots', 'rf')
  vim.fn.delete(M.events_path(file), 'rf')
  vim.fn.delete(M.checkpoints_path(file), 'rf')
  for _, p in ipairs(vim.fn.glob(M.events_path(file) .. '.tmp.*', true, true)) do os.remove(p) end
end

-- An add event of `rec` (a comment record table, or its raw JSON), as a
-- line of the journal, with eid seed-<n>
function M.add_line(rec, n)
  local json = type(rec) == 'string' and rec or vim.json.encode(rec)
  return string.format('{"op":"add","eid":"seed-%d","ts":%d,"comment":%s}', n or 1, n or 1, json)
end

-- Start the journal of `file` (default: the test storage file) as segment 1
-- holding a header and `lines` (raw JSON events, one per entry), as an
-- older version or another tool would have written it
function M.seed_journal(lines, file)
  vim.fn.mkdir(M.events_path(file), 'p')
  local fh = assert(io.open(M.segment_path(1, file), 'wb'))
  fh:write('{"op":"header","v":3,"journal_id":"00000000000000c1","seg":1}\n')
  for _, l in ipairs(lines) do fh:write(l .. '\n') end
  fh:close()
end

-- The segment paths of the journal `events` (an events dir), in order, as
-- { n, path }...; empty when there is none
function M.segments_of(events)
  local out = {}
  if vim.fn.isdirectory(events) == 0 then return out end
  for _, name in ipairs(vim.fn.readdir(events) or {}) do
    local n = name:match('^(%d+)%.jsonl$')
    if n then table.insert(out, { n = tonumber(n), path = events .. '/' .. name }) end
  end
  table.sort(out, function(a, b) return a.n < b.n end)
  return out
end

local function decode_lines(path, seg, out)
  for _, line in ipairs(vim.fn.readfile(path)) do
    local r = vim.json.decode(line, { luanil = { object = true, array = true } })
    table.insert(out, seg and { seg = seg, record = r } or r)
  end
end

-- The records of the journal `events` (an events dir, or one segment
-- file), in order, each segment's header included
function M.log_records(events)
  local records = {}
  local segs = M.segments_of(events)
  if #segs == 0 then segs = { { path = events } } end
  for _, s in ipairs(segs) do decode_lines(s.path, nil, records) end
  return records
end

-- The records of the journal `events` whose op is `op`
function M.log_ops(events, op)
  local found = {}
  for _, r in ipairs(M.log_records(events)) do
    if r.op == op then table.insert(found, r) end
  end
  return found
end

-- The live comments on disk: the journal `events` (default: the test
-- storage file's) replayed, as logged records
function M.saved(events)
  local reduce = require('quickfix-review.reduce')
  local state = reduce.new()
  for _, r in ipairs(M.log_records(events or M.events_path())) do reduce.apply(state, r) end
  return state.comments
end

-- Plant the checkpoint files an older version of the plugin left in `dir`
-- for the journal `events` (an events dir), as of its bytes now: a valid
-- one at the end of its last segment (the replayed state, real content
-- hashes and refs), one of a stale state_v, a corrupt one and a writer's
-- temp file. Built by hand, in the format such a version wrote
-- (STATE_VERSION 4), so nothing of this plugin is needed to make them.
-- Returns: { valid, stale, corrupt, tmp } (their paths)
function M.plant_checkpoints(dir, events)
  local segs = M.segments_of(events)
  local last = segs[#segs]
  local function bytes(path)
    local fh = assert(io.open(path, 'rb'))
    local data = fh:read('*a')
    fh:close()
    return data
  end
  local data = bytes(last.path)
  local sealed = {}
  for i = 1, #segs - 1 do
    local b = bytes(segs[i].path)
    sealed[i] = { size = #b, sha = vim.fn.sha256(b) }
  end
  local refs, seen = {}, {}
  local nl = data:find('\n', 1, true)
  for sha in data:sub(nl + 1):gmatch('%f[%x]' .. ('%x'):rep(64) .. '%f[^%x]') do
    if not seen[sha:lower()] then
      seen[sha:lower()] = true
      table.insert(refs, sha:lower())
    end
  end
  local reduce = require('quickfix-review.reduce')
  local state = reduce.new()
  for _, r in ipairs(M.log_records(events)) do reduce.apply(state, r) end
  local header = vim.json.decode(data:sub(1, nl - 1))
  local _, lines = data:gsub('\n', '')
  local function doc(state_v)
    return vim.json.encode({
      v = 3, state_v = state_v, journal_id = header.journal_id, seg = last.n, offset = #data, lines = lines,
      state = { comments = state.comments, trash = vim.empty_dict(), removed = {} }, imports = {}, refs = refs,
      prefix_sha = vim.fn.sha256(data), sealed = sealed,
    })
  end
  vim.fn.mkdir(dir, 'p')
  local function put(name, content)
    local path = dir .. '/' .. name
    local fh = assert(io.open(path, 'wb'))
    fh:write(content)
    fh:close()
    return path
  end
  local name = string.format('%06d-%012d.json', last.n, #data)
  return {
    valid = put(name, doc(4)),
    stale = put(string.format('%06d-%012d.json', last.n, #data - 1), doc(3)),
    corrupt = put(string.format('%06d-%012d.json', last.n + 1, 1), '{not json'),
    tmp = put(name .. '.tmp.4194303', 'x'),
  }
end

function M.setup_test_environment()
  -- Setup the plugin with test configuration
  quickfix_review.setup({
    storage_file = M.storage_file,
    comment_types = {
      issue = { sign = '!', highlight = 'DiagnosticError', description = 'Problems' },
      suggestion = { sign = 'S', highlight = 'DiagnosticWarn', description = 'Improvements' },
      note = { sign = 'N', highlight = 'DiagnosticInfo', description = 'Observations' },
      praise = { sign = '+', highlight = 'DiagnosticHint', description = 'Positive' },
      question = { sign = 'Q', highlight = 'DiagnosticInfo', description = 'Questions' },
      insight = { sign = 'I', highlight = 'DiagnosticHint', description = 'Insights' }
    },
    keymaps = {
      add_issue = false,
      add_suggestion = false,
      add_note = false,
      add_praise = false,
      delete_comment = false,
      export = false,
      clear = false,
      summary = false,
      load = false,
      open_list = false,
      next_comment = false,
      prev_comment = false,
      goto_real_file = false,
      view = false,
      edit = false,
      cycle_preview = false,
    }
  })

  return quickfix_review
end

-- A stand-in for Telescope for the review picker. Its picker lists the
-- finder's entries in finder order, keeping those the sorter's
-- scoring_function, if any, does not score -1, else those whose ordinal
-- holds the prompt as a plain substring, selects the first after each sort and then
-- runs the completion callbacks, as Telescope does. It records the maps
-- attach_mappings makes, per mode, and builds buffer previewers as their
-- spec. body(state) runs with it loaded; state.picker is the last picker
-- made and state.made counts them.
local TELESCOPE_MODS = { 'telescope', 'telescope.pickers', 'telescope.finders', 'telescope.sorters',
  'telescope.config', 'telescope.actions', 'telescope.actions.state', 'telescope.previewers' }
function M.with_telescope(body)
  local state = { made = 0 }
  local Picker = {}
  Picker.__index = Picker
  local function sort(p)
    p.results = {}
    local sorter = p.spec.sorter
    for _, r in ipairs(p.finder.results) do
      local e = p.finder.entry_maker(r)
      local keep
      if sorter.scoring_function then
        keep = sorter:scoring_function(p.prompt, e.ordinal, e) ~= -1
      else
        keep = e.ordinal:find(p.prompt, 1, true) ~= nil
      end
      if keep then table.insert(p.results, e) end
    end
    p.sel = math.min(1, #p.results)
    for _, cb in ipairs(p.callbacks) do cb(p) end
  end
  function Picker:find()
    self.bufnr = vim.api.nvim_create_buf(false, true)
    self.spec.attach_mappings(self.bufnr, function(modes, lhs, fn)
      for _, mode in ipairs(type(modes) == 'table' and modes or { modes }) do
        self.maps[mode] = self.maps[mode] or {}
        self.maps[mode][vim.api.nvim_replace_termcodes(lhs, true, true, true)] = fn
      end
    end)
    sort(self)
  end
  function Picker:refresh(finder, opts)
    assert(opts and opts.reset_prompt == false, 'refresh keeps the prompt')
    self.finder = finder
    sort(self)
  end
  -- Rows as Telescope numbers them, descending: index i is row max_results - i;
  -- set_selection wraps an out-of-range row to the other end (cycle scroller)
  function Picker:get_selection() return self.results[self.sel] end
  function Picker:get_selection_row() return self.max_results - self.sel end
  function Picker:get_index(row) return self.max_results - row end
  function Picker:get_row(index) return self.max_results - index end
  function Picker:set_selection(row)
    local shown = math.min(#self.results, self.max_results)
    local i = self.max_results - row
    if i > shown then i = 1 elseif i < 1 then i = shown end
    self.sel = i
  end
  function Picker:register_completion_callback(cb) table.insert(self.callbacks, cb) end
  -- Test controls
  function Picker:type(s) self.prompt = s sort(self) end
  function Picker:select(id)
    for i, e in ipairs(self.results) do if e.value.id == id then self.sel = i return end end
    error('no row for ' .. id)
  end
  function Picker:ids() return vim.tbl_map(function(e) return e.value.id end, self.results) end
  function Picker:selected_id() local e = self:get_selection() return e and e.value.id end
  function Picker:is_open() return vim.api.nvim_buf_is_valid(self.bufnr) end
  function Picker:has_map(lhs, mode)
    return (self.maps[mode or 'n'] or {})[vim.api.nvim_replace_termcodes(lhs, true, true, true)] ~= nil
  end
  function Picker:press(lhs)
    local fn = (self.maps.n or {})[vim.api.nvim_replace_termcodes(lhs, true, true, true)]
    assert(fn, 'no picker map for ' .. lhs)
    fn(self.bufnr)
  end
  -- The lines buffer previewer `index` (of spec.previewer) shows for the
  -- selected entry in a preview window `width` cells wide, and its
  -- prompt-word marks, { { row, start_col, end_col } } (0-based, end
  -- exclusive)
  function Picker:preview(index, width)
    local bufnr = vim.api.nvim_create_buf(false, true)
    local winid = vim.api.nvim_open_win(bufnr, false,
      { relative = 'editor', row = 0, col = 0, width = width, height = 10 })
    local ok, err = pcall(self.spec.previewer[index].define_preview,
      { state = { bufnr = bufnr, winid = winid } }, self:get_selection(), { picker = self })
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local marks = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, -1, 0, -1, { details = true })) do
      if m[4].hl_group == 'TelescopeMatching' then table.insert(marks, { m[2], m[3], m[4].end_col }) end
    end
    vim.api.nvim_win_close(winid, true)
    vim.api.nvim_buf_delete(bufnr, { force = true })
    if not ok then error(err, 0) end
    return lines, marks
  end
  function Picker:_get_prompt() return self.prompt end

  local stubs = {
    telescope = {},
    ['telescope.pickers'] = { new = function(_, spec)
      state.made = state.made + 1
      local p = setmetatable({ spec = spec, finder = spec.finder, prompt = '', results = {}, sel = 0,
        callbacks = {}, maps = {}, max_results = state.max_results or 100 }, Picker)
      p.manager = { iter = function()
        local i = 0
        return function() i = i + 1 return p.results[i] end
      end }
      state.picker = p
      return p
    end },
    ['telescope.finders'] = { new_table = function(t) return t end },
    ['telescope.sorters'] = { Sorter = { new = function(_, opts) return opts end } },
    ['telescope.config'] = { values = {
      generic_sorter = function() return {} end,
      grep_previewer = function() return { grep = true } end,
    } },
    ['telescope.actions'] = {
      select_default = { replace = function(_, fn) state.picker.on_enter = fn end },
      close = function(bufnr) vim.api.nvim_buf_delete(bufnr, { force = true }) end,
    },
    ['telescope.actions.state'] = { get_selected_entry = function() return state.picker:get_selection() end },
    ['telescope.previewers'] = { new_buffer_previewer = function(spec) return spec end },
  }
  for _, m in ipairs(TELESCOPE_MODS) do package.loaded[m] = stubs[m] end
  local ok, err = pcall(body, state)
  if state.picker and state.picker.bufnr and vim.api.nvim_buf_is_valid(state.picker.bufnr) then
    vim.api.nvim_buf_delete(state.picker.bufnr, { force = true })
  end
  for _, m in ipairs(TELESCOPE_MODS) do package.loaded[m] = nil end
  if not ok then error(err, 0) end
end

-- The review picker's rows, in order: { text =, lnum =, end_lnum =,
-- filename =, id = }. Through the loaded module, so a test that reloads the
-- plugin sees its picker.
function M.picker_rows()
  local rows
  M.with_telescope(function(state)
    require('quickfix-review').pick()
    local store = require('quickfix-review.store')
    rows = vim.tbl_map(function(e)
      local _, end_lnum = store.range(e.value)
      return { text = e.display, lnum = e.lnum, end_lnum = end_lnum, filename = e.filename, id = e.value.id }
    end, state.picker.results)
  end)
  return rows
end

function M.cleanup_test_environment()
  -- Restore original input function
  vim.fn.input = original_input

  -- Clear the review
  quickfix_review.clear_review()
  M.remove_storage()

  -- Remove extmarks (signs and tracking marks) from all buffers
  local utils = require('quickfix-review.utils')
  local track = require('quickfix-review.track')
  track._reset()
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_clear_namespace(bufnr, utils.get_ns_id(), 0, -1)
      vim.api.nvim_buf_clear_namespace(bufnr, track.ns(), 0, -1)
    end
  end

  -- Clean up test files
  os.remove('test_file.txt')
end

function M.create_test_file(content)
  local test_file = 'test_file.txt'
  local file = io.open(test_file, 'w')
  if file then
    file:write(content)
    file:close()
    vim.cmd('edit ' .. test_file)
    return test_file
  end
  return nil
end

-- Replace `file`'s whole content with `bytes` in place: the file is opened
-- (never created), truncated and written, so it keeps its inode number and
-- gets a new size, mtime and ctime. Raises on failure.
local function rewrite_in_place(file, bytes)
  local uv = vim.uv or vim.loop
  local function fail(err)
    error('rewrite_before: could not rewrite ' .. file .. ': ' .. tostring(err), 0)
  end
  local fd, err = uv.fs_open(file, 'r+', 438)
  if not fd then fail(err) end
  local ok
  ok, err = uv.fs_ftruncate(fd, 0)
  if ok then
    local written
    written, err = uv.fs_write(fd, bytes, 0)
    ok = written == #bytes
    if written and not ok then err = 'short write' end
  end
  uv.fs_close(fd)
  if not ok then fail(err) end
end

-- Wrap mod[name] (a loaded module's function) so that its `nth` call (default
-- 1) whose first argument equals `on` (an absolute path) first rewrites
-- `file` in place with `bytes` (rewrite_in_place), then runs as usual. Every
-- call returns all of the original's results. One-shot: later calls never
-- rewrite. Returns a handle: handle.fired is true once the rewrite happened;
-- handle.restore() puts the original back (safe to call twice).
-- Install it after any restart that clears package.loaded: a fresh module
-- table would not carry the wrapper.
function M.rewrite_before(mod, name, on, file, bytes, nth)
  nth = nth or 1
  local original = mod[name]
  local count = 0
  local handle = { fired = false }
  mod[name] = function(...)
    if select(1, ...) == on and not handle.fired then
      count = count + 1
      if count == nth then
        rewrite_in_place(file, bytes)
        handle.fired = true
      end
    end
    return original(...)
  end
  function handle.restore() mod[name] = original end
  return handle
end

function M.print_comments()
  local list = quickfix_review.comments()
  print('Review (' .. #list .. ' comments):')
  for i, item in ipairs(list) do
    print(string.format('  %d. %s:%d-%d - %s',
      i, vim.fn.fnamemodify(item.filename, ':.'), item.lnum, item.end_lnum or item.lnum, require('quickfix-review.store').headline(item)))
  end
end

return M

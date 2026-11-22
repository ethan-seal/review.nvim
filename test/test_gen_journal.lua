-- Tests for the seeded generator of journal histories (test/gen_journal.lua)
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')

print('\nRunning journal history generator tests...')

local NEOVIM = gen.KINDS.neovim

-- A fresh events dir path (not created)
local function fresh_events()
  return vim.fn.tempname() .. '-gen.events'
end

local function cleanup(events)
  vim.fn.delete(events, 'rf')
  for _, p in ipairs(vim.fn.glob(events .. '.tmp.*', true, true)) do os.remove(p) end
end

local function run_history(steps, events)
  for _, step in ipairs(steps) do step.run(events) end
end

local function describes(steps)
  local out = {}
  for i, s in ipairs(steps) do out[i] = s.describe end
  return out
end

local function read(path)
  local fh = io.open(path, 'rb')
  local data = fh:read('*a')
  fh:close()
  return data
end

-- { [name] = bytes } of every file in the events dir
local function files_of(events)
  local out = {}
  for name in vim.fs.dir(events) do out[name] = read(events .. '/' .. name) end
  return out
end

-- Run fn with QFR_SEED set to `value` (nil: unset), restoring it after
local function with_seed_env(value, fn)
  local saved = vim.env.QFR_SEED
  vim.env.QFR_SEED = value
  local ok, err = pcall(fn)
  vim.env.QFR_SEED = saved
  if not ok then error(err, 0) end
end

assert.run_test('the same seed gives the same history', function()
  local a, b = gen.history(7), gen.history(7)
  assert.equals(vim.inspect(describes(a)), vim.inspect(describes(b)), 'the same describe lines')
  assert.not_equals(vim.inspect(describes(a)), vim.inspect(describes(gen.history(8))), 'another seed differs')
  local ea, eb = fresh_events(), fresh_events()
  run_history(a, ea)
  run_history(b, eb)
  local fa, fb = files_of(ea), files_of(eb)
  assert.truthy(next(fa), 'the history wrote segments')
  local ka, kb = vim.tbl_keys(fa), vim.tbl_keys(fb)
  table.sort(ka)
  table.sort(kb)
  assert.equals(vim.inspect(ka), vim.inspect(kb), 'the same files')
  for name, bytes in pairs(fa) do
    assert.equals(fb[name], bytes, 'the same bytes in ' .. name)
  end
  cleanup(ea)
  cleanup(eb)
end)

assert.run_test('every kind is drawn', function()
  local seen = {}
  for seed = 1, 200 do
    for _, s in ipairs(gen.history(seed)) do seen[s.kind] = (seen[s.kind] or 0) + 1 end
  end
  for _, by in ipairs({ 'neovim', 'git' }) do
    for _, k in ipairs(gen.KINDS[by]) do
      assert.truthy(seen[k], 'kind ' .. k .. ' drawn: ' .. vim.inspect(seen))
    end
  end
  for seed = 1, 200 do
    for _, s in ipairs(gen.history(seed, { kinds = NEOVIM })) do
      assert.equals(s.by, 'neovim', 'seed ' .. seed .. ' with Neovim kinds only: ' .. s.describe)
    end
  end
end)

assert.run_test('every default comment type is drawn', function()
  local config = require('quickfix-review.config')
  local seen = {}
  for seed = 1, gen.SEEDS do
    local events = fresh_events()
    run_history(gen.history(seed), events)
    for _, data in pairs(files_of(events)) do
      for line in data:gmatch('([^\n]*)\n') do
        local ok, ev = pcall(vim.json.decode, line)
        if ok and type(ev) == 'table' and ev.op == 'add' and type(ev.comment) == 'table' then
          seen[ev.comment.kind or ''] = true
        end
      end
    end
    cleanup(events)
  end
  for _, name in ipairs(config.type_order(config.default_comment_types)) do
    assert.truthy(seen[name], 'comment type ' .. name .. ' drawn: ' .. vim.inspect(seen))
  end
end)

assert.run_test('no seal while a line is torn', function()
  for seed = 1, gen.SEEDS do
    local open -- the segment of the open torn line, from the describe lines
    for i, s in ipairs(gen.history(seed)) do
      if s.kind == 'torn' then
        open = s.describe:match('(%d+%.jsonl)$')
      elseif s.kind == 'complete' then
        open = nil
      elseif s.kind == 'add' or s.kind == 'update' or s.kind == 'delete' then
        -- a whole-line append to the torn line's segment closes it
        if s.describe:match('(%d+%.jsonl)$') == open then open = nil end
      elseif s.kind == 'replace_current' then
        if s.describe:match('(%d+%.jsonl)') == open then open = nil end
      elseif s.kind == 'seal' then
        assert.equals(open, nil, string.format('seed %d step %d: %s', seed, i, s.describe))
      end
    end
  end
end)

assert.run_test('every history ends complete', function()
  for seed = 1, 200 do
    local events = fresh_events()
    run_history(gen.history(seed), events)
    local segs = test_helper.segments_of(events)
    assert.truthy(#segs > 0, 'seed ' .. seed .. ' wrote segments')
    for i, s in ipairs(segs) do
      assert.equals(s.n, i, 'seed ' .. seed .. ': segments numbered with no gap')
      local data = read(s.path)
      local first = data:match('^([^\n]*)\n')
      local ok, h = pcall(vim.json.decode, first or '')
      assert.truthy(ok and type(h) == 'table' and h.op == 'header' and h.seg == s.n,
        string.format('seed %d: %06d.jsonl starts with its header: %s', seed, s.n, tostring(first)))
      assert.equals(data:sub(-1), '\n', string.format('seed %d: %06d.jsonl ends with a newline', seed, s.n))
    end
    cleanup(events)
  end
end)

assert.run_test('the oracle reads what was written', function()
  local deletes = 0
  for seed = 1, 20 do
    local steps = gen.history(seed, { kinds = { 'add', 'update', 'delete' } })
    -- The expected comments, folded from the events the steps wrote
    local by_id, order = {}, {}
    for _, s in ipairs(steps) do
      local ev = s.event
      if ev and ev.op == 'add' then
        by_id[ev.comment.id] = vim.deepcopy(ev.comment)
        table.insert(order, ev.comment.id)
      elseif ev and ev.op == 'update' then
        for k, v in pairs(ev.set or {}) do by_id[ev.id][k] = v end
        for _, k in ipairs(ev.unset or {}) do by_id[ev.id][k] = nil end
      elseif ev and ev.op == 'delete' then
        by_id[ev.id] = nil
        deletes = deletes + 1
      end
    end
    local expected = {}
    for _, id in ipairs(order) do
      if by_id[id] then table.insert(expected, by_id[id]) end
    end
    local events = fresh_events()
    run_history(steps, events)
    assert.equals(vim.inspect(gen.oracle(events)), vim.inspect(expected), 'seed ' .. seed .. ': the live comments')
    -- A torn tail line is not read
    local segs = test_helper.segments_of(events)
    local fh = io.open(segs[#segs].path, 'ab')
    fh:write('{"op":"add","eid":"x","ts":1,"comment":{"id":"torn"}}')
    fh:close()
    assert.equals(vim.inspect(gen.oracle(events)), vim.inspect(expected), 'seed ' .. seed .. ': a torn tail ignored')
    cleanup(events)
  end
  assert.truthy(deletes > 0, 'some comment was deleted')
end)

assert.run_test('a failure names its seed', function()
  with_seed_env(nil, function()
    local opts = { kinds = NEOVIM }
    local ok, err = pcall(gen.check, 'only three', function(seed)
      if seed == 3 then error('boom on three', 0) end
    end, opts)
    assert.falsy(ok, 'the property failed')
    local prefix = 'only three: failed on seed 3 (QFR_SEED=3 replays it)\n'
    assert.equals(err:sub(1, #prefix), prefix, 'starts with the name and the seed')
    for _, d in ipairs(describes(gen.history(3, opts))) do
      assert.truthy(err:find(d, 1, true), 'lists the step ' .. d)
    end
    assert.equals(err:sub(-#'boom on three'), 'boom on three', 'ends with the error')
  end)
end)

assert.run_test('the seed variable picks the run', function()
  local calls
  local function count(seed) table.insert(calls, seed) end
  with_seed_env(nil, function()
    calls = {}
    gen.check('counts', count)
    local distinct = {}
    for _, s in ipairs(calls) do distinct[s] = true end
    assert.length(calls, 200, '200 calls')
    assert.length(vim.tbl_keys(distinct), 200, 'on 200 distinct seeds')
  end)
  with_seed_env('3', function()
    calls = {}
    gen.check('counts', count)
    assert.equals(vim.inspect(calls), vim.inspect({ 3 }), 'one call, on seed 3')
  end)
end)

return assert

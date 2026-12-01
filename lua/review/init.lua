-- Code Review System using Signs
-- Supports regular files and diff buffers (diffview, fugitive, codediff)
local M = {}

local config = require('review.config')
local scope = require('review.scope')
local utils = require('review.utils')
local store = require('review.store')
local export = require('review.export')
local track = require('review.track')
local signs = require('review.signs')
local edit = require('review.edit')
local history_view = require('review.history_view')
local buffer_sync = require('review.buffer_sync')
local navigate = require('review.navigate')
local notify = require('review.notify')
local commands = require('review.commands')

-- The comment flows (edit.lua), the history view (history_view.lua) and
-- navigation (navigate.lua).
-- Assigned at load, before setup(): the keymaps bind these by value.
M.cycle_next_comment_type = edit.cycle_next_comment_type
M.cycle_previous_comment_type = edit.cycle_previous_comment_type
M.add_comment_cycle = edit.add_comment_cycle
M.add_comment = edit.add_comment
M.add_comment_visual = edit.add_comment_visual
M.view_comment = edit.view_comment
M.delete_comment = edit.delete_comment
M.delete_comment_visual = edit.delete_comment_visual
M.edit_comment = edit.edit_comment
M.edit_by_id = edit.edit_by_id
M.delete_one = edit.delete_one
M.approve = edit.approve
M.reply = edit.reply
M.fix = edit.fix
M.history_rows = history_view.history_rows
M.history = history_view.history
M.jump_comment = navigate.jump_comment
M.reanchor = navigate.reanchor

-- Jump to real file from diff buffer
function M.goto_real_file()
  if not utils.is_special_buffer() then
    print('Already in a regular file')
    return
  end

  local real_file = utils.get_real_filepath()
  local line = vim.fn.line('.')

  if utils.is_unresolved(real_file) then
    print('Error: Cannot determine real file from buffer')
    return
  end

  vim.cmd('edit +' .. line .. ' ' .. vim.fn.fnameescape(real_file))
  print('Jumped to ' .. vim.fn.fnamemodify(real_file, ':.') .. ':' .. line)
end

-- Run fn(...) in the review of the current buffer's file, or of the cwd's for
-- a buffer with no file (see scope.lua), chosen before fn asks or defers
-- anything. Does nothing, after the warning, when git gave no answer for the
-- file.
-- Returns: what fn returns
local function in_review(fn, ...)
  local sc = scope.for_command()
  if not sc then return nil end
  return scope.run(sc, fn, ...)
end

-- Export the review of the current file (see scope.lua) to markdown
local function export_here()
  local comments = vim.list_extend(vim.list_slice(store.all()), store.unplaced())

  if #comments == 0 then
    print('No comments to export')
    return
  end

  local content, err = export.to_markdown(comments, config.options)
  if not content then
    print(err or 'Export failed')
    return
  end

  local success, message = export.to_clipboard_and_file(content, config.options.export_file)
  if success then
    print(message .. ' (' .. #comments .. ' comments)')
  else
    print(message)
  end
end

function M.export_review()
  in_review(export_here)
end

-- Clear all comments of the review of the current file (see scope.lua).
-- With opts.confirm, ask first (default No); the review is chosen before the
-- question.
function M.clear_review(opts)
  local sc = scope.for_command()
  if not sc then return end
  if opts and opts.confirm
      and vim.fn.confirm('Clear all review comments?', '&Yes\n&No', 2) ~= 1 then
    return
  end
  if scope.run(sc, store.clear) then
    print('Review cleared')
  end
end

-- The Telescope modules the pickers use, or nil (after warning) when
-- Telescope is not installed
local function telescope()
  if not pcall(require, 'telescope') then
    vim.notify('review: Telescope is not installed', vim.log.levels.WARN)
    return nil
  end
  return {
    pickers = require('telescope.pickers'),
    finders = require('telescope.finders'),
    sorters = require('telescope.sorters'),
    conf = require('telescope.config').values,
    actions = require('telescope.actions'),
    action_state = require('telescope.actions.state'),
  }
end

-- Restore deleted comments in the current scope's review (see scope.lua),
-- as the trash picker's Enter does (in the scope it opened on). With an id,
-- that comment; without one, the most recently deleted comment, or every
-- comment of the last :ReviewClear if that was the last removal (asking
-- first when it is more than one).
local function restore_here(id)
  local ids
  if id and id ~= '' then
    ids = { id }
  else
    local last = store.last_removal()
    if not last then
      print('Nothing to restore: the review trash is empty')
      return
    end
    ids = last.ids
    if #ids > 1 and vim.fn.confirm(string.format('Restore %d comments from the last clear?', #ids),
        '&Yes\n&No', 2) ~= 1 then
      return
    end
  end
  local res = store.restore(ids)
  if not res then return end
  if res.restored > 0 then
    print(string.format('Restored %d comment(s)', res.restored))
  elseif res.live[1] then
    print('Comment ' .. res.live[1] .. ' is already live')
  elseif res.unknown[1] then
    print('No deleted comment ' .. res.unknown[1])
  end
end

-- Restore deleted comments in the review of the current file (see
-- scope.lua); the scope is chosen before the question of a restore of many.
-- With an id, that comment; without one, the most recently deleted comment,
-- or every comment of the last :ReviewClear if that was the last removal
-- (asking first when it is more than one).
function M.restore_comment(id)
  in_review(restore_here, id)
end

-- Show the deleted comments of the review of the current file (the cwd's
-- from a buffer with no file), newest first, in a Telescope picker titled
-- "Review trash" (see trash.pick); Enter restores the selected one in that
-- review, which the picker keeps until it closes (see scope.lua).
function M.show_trash()
  local sc = scope.for_command()
  if not sc then return end
  local list = scope.run(sc, store.trash_list)
  if #list == 0 then
    print('The review trash is empty')
    return
  end
  local t = telescope()
  if not t then return end
  require('review.trash').pick(t, sc, list, restore_here)
end

-- The ids in the trash of the current scope, matching `lead`
local function trash_ids_here(lead)
  local out = {}
  for id in pairs(store.trash()) do
    if id:sub(1, #lead) == lead then table.insert(out, id) end
  end
  table.sort(out)
  return out
end

-- Completion for :ReviewRestore: the ids in the trash of the review of the
-- current file (see scope.lua), matching `lead`. Quiet: no warning when git
-- gives no answer, just no ids.
function M.complete_trash_ids(lead)
  local sc = scope.for_buffer(vim.api.nvim_get_current_buf())
  if not sc then return {} end
  return scope.run(sc, trash_ids_here, lead)
end

-- Completion for :ReviewHistory: live and deleted ids of the review of the
-- current file (see scope.lua), matching `lead`; quiet as complete_trash_ids
function M.complete_ids(lead)
  local sc = scope.for_buffer(vim.api.nvim_get_current_buf())
  if not sc then return {} end
  return scope.run(sc, function()
    local out = trash_ids_here(lead)
    for _, c in ipairs(store.all()) do
      if c.id:sub(1, #lead) == lead then table.insert(out, c.id) end
    end
    table.sort(out)
    return out
  end)
end

-- All review comments, in creation order: copies, each with its current
-- `pos` (see track.pos), so no caller holds shared position state
function M.comments()
  local out = {}
  for i, c in ipairs(store.all()) do
    local copy = {}
    for k, v in pairs(c) do copy[k] = v end
    -- Its own anchor: the live one is what track.pos relocates from
    copy.anchor = c.anchor and vim.deepcopy(c.anchor)
    copy.pos = store.pos(c)
    out[i] = copy
  end
  return out
end

-- Replay the whole journal of the review of the current file (see scope.lua)
function M.load_review()
  in_review(function()
    local _, message = store.reload()
    print(message)
  end)
end

-- List the review comments in a Telescope picker. The review is the one of
-- the current buffer's file (the cwd's for a buffer with no file), chosen
-- when the picker opens (see scope.lua) and kept until it closes.
--
-- Property: the picker acts only on the journal it opened.
--
--   open the list in A -> change cwd to B -> delete a row, then edit it
--   only A's comments change; the picker still lists A's comments
--
-- Rules that keep it:
--  * Capture: the rows, the previews, and every action (delete, edit,
--    open) read and write through scope.run(sc, ...) with the scope chosen
--    here; no callback chooses it again from the current buffer or cwd.
--  * Subscription: while open, the picker holds its review for background
--    sync and refreshes on changes to that journal (picker_refresh.follow),
--    and on no other review's; closing it releases both and a queued
--    refresh then does nothing.
--
-- Enter opens the comment
-- where it is now (as ]r would), never through a quickfix list, so no list
-- is made, switched or reordered. Telescope's own split and tab selections
-- keep Telescope's behaviour. The preview shows the comment's thread and
-- the code around it; keymaps.cycle_preview (both modes) switches it to
-- the whole file, then the thread alone (see picker_preview). In normal
-- mode, dd and keymaps.delete_comment delete the selected comment and keep
-- the picker open; keymaps.edit closes it and edits the selected comment.
-- The prompt matches each comment's whole thread and may hold filters
-- such as type:bug or is:approved (see picker_search).
function M.pick()
  local t = telescope()
  if not t then return end
  local sc = scope.for_command()
  if not sc then return end
  local pickers, finders, conf = t.pickers, t.finders, t.conf
  local actions, action_state = t.actions, t.action_state
  local view = require('review.store.view')
  local search = require('review.picker_search')
  local picker, refresh

  -- The store's own records: a copy with a stale anchor would make the
  -- tracker forget the comment's live position. Read in the picker's scope.
  local function rows()
    local results = {}
    for _, c in ipairs(store.all()) do
      local p = store.pos(c)
      local lnum, end_lnum = store.range(c)
      local text = view.row_text(c, p)
      table.insert(results, {
        c = c, text = text, ordinal = search.ordinal(c, text), facets = search.facets(c, p),
        lnum = lnum, end_lnum = end_lnum,
      })
    end
    return results
  end

  local function finder()
    local results = scope.run(sc, rows)
    return finders.new_table({
      results = results,
      entry_maker = function(r)
        return {
          value = r.c,
          display = r.text,
          ordinal = r.ordinal,
          facets = r.facets,
          filename = r.c.filename,
          lnum = r.lnum,
          lnend = r.end_lnum,
        }
      end,
    })
  end

  -- The selected comment's id, read before any store call: a store call
  -- syncs, and another Neovim's change may reorder the rows
  local function selected_id()
    local entry = action_state.get_selected_entry()
    return entry and entry.value.id
  end

  local function delete_selected()
    local id = selected_id()
    if not id then return end
    scope.run(sc, edit.delete_one, id)
    refresh(finder())
  end

  local function edit_selected(prompt_bufnr)
    local id = selected_id()
    actions.close(prompt_bufnr)
    if id then edit.edit_by_id(id, sc) end
  end

  picker = pickers.new({}, {
    prompt_title = 'Review comments',
    finder = finder(),
    sorter = search.sorter(t.sorters),
    tiebreak = search.keep_order,
    previewer = require('review.picker_preview').previewers(conf, sc),
    attach_mappings = function(prompt_bufnr, map)
      require('review.picker_refresh').follow(sc, prompt_bufnr, function() refresh(finder()) end)
      actions.select_default:replace(function()
        local entry = action_state.get_selected_entry()
        actions.close(prompt_bufnr)
        if not entry then return end
        local c = entry.value
        -- Only the real file c is on is opened in place; a diff buffer of
        -- it or another file opens the real file
        local here = not utils.is_special_buffer(0)
          and utils.files_match(vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':p'), c.filename)
        navigate.open_comment(c, (scope.run(sc, store.range, c)), not here)
      end)
      local keymaps = config.options.keymaps
      map('n', 'dd', delete_selected)
      if keymaps.delete_comment and keymaps.delete_comment ~= 'dd' then
        map('n', keymaps.delete_comment, delete_selected)
      end
      if keymaps.edit then
        map('n', keymaps.edit, edit_selected)
      end
      if keymaps.cycle_preview then
        map({ 'i', 'n' }, keymaps.cycle_preview, actions.cycle_previewers_next)
      end
      return true
    end,
  })
  -- After a delete or a change, select the row now at the old one's place
  -- (the next one), or the last shown row when it was the last
  refresh = require('review.picker_refresh').bind(picker)
  picker:find()
end

-- Comment counts for the review: { total = n, by_type = { { name, count }, ... },
-- approval = { approved = n, awaiting = n } }
-- by_type lists every configured type (lowercase name), in utils.get_comment_types() order
-- approval counts the approved comments and those awaiting approval (see
-- store.awaits_approval)
local function summary_data_here()
  local comments = store.all()
  local counts = {}
  local approval = { approved = 0, awaiting = 0 }
  for _, item in ipairs(comments) do
    counts[item.kind] = (counts[item.kind] or 0) + 1
    if store.is_approved(item) then
      approval.approved = approval.approved + 1
    elseif store.awaits_approval(item) then
      approval.awaiting = approval.awaiting + 1
    end
  end

  local by_type = {}
  for _, name in ipairs(utils.get_comment_types()) do
    table.insert(by_type, { name, counts[name] or 0 })
  end
  return { total = #comments, by_type = by_type, approval = approval }
end

-- The comment counts of the review of the current file, or of the cwd's for
-- a buffer with no file (see scope.lua); nil when its review is unknown
function M.summary_data()
  return in_review(summary_data_here)
end

-- The review's summary in the current scope
local function summary_here()
  local data = summary_data_here()

  if data.total == 0 then
    print('No review comments')
    return
  end

  local parts = {}
  for _, entry in ipairs(data.by_type) do
    table.insert(parts, string.format('%d %s', entry[2], entry[1]))
  end
  print(string.format('Review: %d total (%s)', data.total, table.concat(parts, ', ')))
  local approval = data.approval
  print(string.format('Approved: %d/%d (%d awaiting approval)',
    approval.approved, approval.approved + approval.awaiting, approval.awaiting))
end

-- Show summary of the review of the current file (see scope.lua)
function M.summary()
  in_review(summary_here)
end

-- Setup keymaps based on configuration. Every map's desc ends in the
-- commands.lua marker, so a re-run can first delete the maps an earlier run
-- made (a key now disabled, a type now dropped) without touching the user's
-- own maps. Read back from Neovim, not tracked here: the module may be
-- reloaded between setup() calls.
local function setup_keymaps()
  local keymaps = config.options.keymaps
  local marker = commands.MARKER

  for _, mode in ipairs({ 'n', 'v' }) do
    for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
      if type(map.desc) == 'string' and vim.endswith(map.desc, marker) then
        pcall(vim.keymap.del, mode, map.lhs)
      end
    end
  end

  local function map(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { desc = desc .. marker })
  end

  -- Dynamically set up keymaps for each comment type
  for type_name, _ in pairs(config.options.comment_types) do
    local keymap_key = 'add_' .. type_name
    local keymap = keymaps[keymap_key]
    if keymap then
      local type_upper = type_name:upper()
      map('n', keymap, function() M.add_comment(type_upper) end, 'Add ' .. type_upper .. ' comment')
      map('v', keymap, function() M.add_comment_visual(type_upper) end,
        'Add ' .. type_upper .. ' comment for selection')
    end
  end

  -- Add keymaps for comment type cycling
  if keymaps.add_comment_cycle then
    map('n', keymaps.add_comment_cycle, M.add_comment_cycle, 'Add comment of the current cycle type')
    map('v', keymaps.add_comment_cycle, function() M.add_comment_visual(edit.current_cycle_type()) end,
      'Add comment of the current cycle type for selection')
  end

  if keymaps.cycle_next then
    map('n', keymaps.cycle_next, M.cycle_next_comment_type, 'Cycle to next comment type')
  end

  if keymaps.cycle_previous then
    map('n', keymaps.cycle_previous, M.cycle_previous_comment_type, 'Cycle to previous comment type')
  end

  -- Add keymaps for comment deletion
  if keymaps.delete_comment then
    map('n', keymaps.delete_comment, function() M.delete_comment() end, 'Delete comment at current line (pick one when several)')
    map('v', keymaps.delete_comment, M.delete_comment_visual, 'Delete comments in selection')
  end

  if keymaps.export then
    map('n', keymaps.export, M.export_review, 'Export review to markdown')
  end
  if keymaps.clear then
    map('n', keymaps.clear, function() M.clear_review({ confirm = true }) end, 'Clear all review comments')
  end
  if keymaps.summary then
    map('n', keymaps.summary, M.summary, 'Show review summary')
  end

  if keymaps.load then
    map('n', keymaps.load, M.load_review, 'Load review from disk')
  end

  if keymaps.open_list then
    map('n', keymaps.open_list, M.pick, 'Open the review comments picker')
  end
  if keymaps.next_comment then
    map('n', keymaps.next_comment, function() M.jump_comment(1) end, 'Next review comment')
  end
  if keymaps.prev_comment then
    map('n', keymaps.prev_comment, function() M.jump_comment(-1) end, 'Previous review comment')
  end

  if keymaps.goto_real_file then
    map('n', keymaps.goto_real_file, M.goto_real_file, 'Go to real file from diff')
  end

  if keymaps.view then
    map('n', keymaps.view, M.view_comment, 'View comment on current line')
  end
  if keymaps.edit then
    map('n', keymaps.edit, M.edit_comment, 'Edit review comment')
  end

  if keymaps.approve then
    map('n', keymaps.approve, M.approve, 'Approve or unapprove the comment on current line')
  end

  if keymaps.reply then
    map('n', keymaps.reply, function() M.reply() end, 'Reply to the comment on current line')
  end

  if keymaps.reanchor then
    map('n', keymaps.reanchor, M.reanchor, 'Re-anchor the outdated comment on current line')
  end

  if keymaps.fix then
    map('n', keymaps.fix, M.fix, 'Open the fix commit of the comment on current line')
  end
end

-- Setup the plugin
function M.setup(opts)
  -- Options first: they are validated there, so a bad option cannot throw
  -- after the old autocmds are gone and leave the plugin half set up
  config.setup(opts)

  -- Clearing the group makes setup() safe to call more than once
  local augroup = vim.api.nvim_create_augroup('Review', { clear = true })
  edit.sync_cycle_state()
  utils.init_signs(config.options)
  setup_keymaps()
  commands.create()

  -- Load the saved review now, so it's in place before any change is made
  store.set_on_change(function() signs.refresh_all() end)
  store.all()
  signs.refresh_all()
  -- Crashed writers' temp files are swept once a session, in the background
  store.schedule_startup_sweep()

  -- The project follows the global cwd: after :cd, re-read the review from the
  -- new project's storage dir (signs and pickers refresh on change).
  -- 'autochdir' changes it too ('auto'); :lcd and :tcd leave the project alone.
  vim.api.nvim_create_autocmd('DirChanged', {
    group = augroup,
    pattern = { 'global', 'auto' },
    callback = function()
      track.forget_paths()
      store.all()
    end,
  })

  -- Pick up changes another Neovim logged when coming back to this one or
  -- idling, in the review of the cwd and of every file shown. Reading a
  -- review is a stat and a header read when nothing was logged; a change
  -- refreshes every buffer's signs and any open picker (on_change).
  -- CursorHold is debounced (see store.all); FocusGained, a return to this
  -- Neovim, always reads.
  vim.api.nvim_create_autocmd('FocusGained', {
    group = augroup,
    callback = function() scope.sync_displayed() end,
  })
  vim.api.nvim_create_autocmd('CursorHold', {
    group = augroup,
    callback = function() scope.sync_displayed({ debounce = true }) end,
  })

  -- Read the review on entering any buffer, and draw signs for a file.
  -- Reading may pick up changes another Neovim logged (which redraws every
  -- buffer); otherwise only a buffer that changed since its signs were drawn
  -- is redrawn.
  vim.api.nvim_create_autocmd('BufEnter', {
    group = augroup,
    callback = function(args)
      local file = utils.get_real_filepath(args.buf)
      if file == '' then
        -- Still sync: another Neovim's change is picked up on any BufEnter
        store.all({ debounce = true })
        return
      end
      signs.on_buf_enter(args.buf, file, { debounce = true })
    end
  })

  -- Redraw a changed buffer's signs once edits pause. Deleting a commented
  -- line (dd) slides its sign onto the next line, while the comment is now
  -- outdated at the line before the gap: until redrawn, the sign and the
  -- view disagree, and the sign's line says there is no comment on it.
  vim.api.nvim_create_autocmd('TextChanged', {
    group = augroup,
    callback = function(args) signs.schedule_redraw(args.buf) end,
  })

  -- Relocate a file's comments when it is read, and when it is reloaded
  -- after changing on disk
  vim.api.nvim_create_autocmd({ 'BufReadPost', 'FileChangedShellPost' }, {
    group = augroup,
    callback = function(args) buffer_sync.relocate_buffer(args.buf) end,
  })
  -- Redraw signs after a filter (':%!cmd'), which fires no TextChanged here.
  -- The filtered buffer is the current one (<abuf> isn't documented to be it).
  vim.api.nvim_create_autocmd('ShellFilterPost', {
    group = augroup,
    callback = function()
      local buf = vim.api.nvim_get_current_buf()
      local file = utils.get_real_filepath(buf)
      if file ~= '' then signs.draw_file(buf, file) end
    end,
  })
  -- Write the anchors of a saved file's comments back to the log. Only on
  -- a write: unsaved edits never change a stored anchor.
  vim.api.nvim_create_autocmd('BufWritePost', {
    group = augroup,
    callback = function(args) buffer_sync.write_back(args.buf, args.file) end,
  })
  -- A colorscheme clears every highlight group: define the plugin's again
  vim.api.nvim_create_autocmd('ColorScheme', {
    group = augroup,
    callback = function() utils.init_highlights() end,
  })
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = augroup,
    callback = function(args)
      signs.forget(args.buf)
      utils.forget_buffer(args.buf)
      track.forget_buffer(args.buf)
    end,
  })

  if config.options.prompt_on_file_change then
    notify.once('prompt_on_file_change', 'prompt_on_file_change is deprecated and does nothing:'
      .. ' comments now follow the file when it changes on disk', vim.log.levels.WARN)
  end
end

-- Export config for external access
M.config = config

return M

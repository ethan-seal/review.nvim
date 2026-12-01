-- Comment add, view, edit and delete flows, and the comment type cycle.
-- Reached through the thin re-exports in init.lua (require('review')).
local M = {}

local config = require('review.config')
local scope = require('review.scope')
local utils = require('review.utils')
local store = require('review.store')
local context = require('review.context')
local jump = require('review.jump')
local fixes = require('review.fixes')
local compose = require('review.compose')

-- State for comment type cycling
local cycle_state = {
  current_index = 1,
  comment_types = nil
}

-- Reset cycle state based on current configuration
local function reset_cycle_state()
  cycle_state.comment_types = utils.get_comment_types()
  cycle_state.current_index = 1
end

-- Re-read the configured types after setup(): keep the current type when it
-- is still configured, otherwise fall back to the first one
local function sync_cycle_state()
  if not cycle_state.comment_types then return end
  local current = cycle_state.comment_types[cycle_state.current_index]
  reset_cycle_state()
  for i, name in ipairs(cycle_state.comment_types) do
    if name == current then
      cycle_state.current_index = i
      break
    end
  end
end

-- Get current comment type for cycling
local function get_current_cycle_type()
  if not cycle_state.comment_types then
    reset_cycle_state()
  end
  return cycle_state.comment_types[cycle_state.current_index]
end

-- Cycle to next comment type
function M.cycle_next_comment_type()
  if not cycle_state.comment_types then
    reset_cycle_state()
  end
  
  cycle_state.current_index = cycle_state.current_index + 1
  if cycle_state.current_index > #cycle_state.comment_types then
    cycle_state.current_index = 1
  end
  
  local current_type = get_current_cycle_type()
  print('Comment type: ' .. current_type:upper() .. ' (' .. (config.options.comment_types[current_type].description or '') .. ')')
  return current_type
end

-- Cycle to previous comment type
function M.cycle_previous_comment_type()
  if not cycle_state.comment_types then
    reset_cycle_state()
  end
  
  cycle_state.current_index = cycle_state.current_index - 1
  if cycle_state.current_index < 1 then
    cycle_state.current_index = #cycle_state.comment_types
  end
  
  local current_type = get_current_cycle_type()
  print('Comment type: ' .. current_type:upper() .. ' (' .. (config.options.comment_types[current_type].description or '') .. ')')
  return current_type
end

-- Add comment using current cycle type
function M.add_comment_cycle()
  local current_type = get_current_cycle_type()
  M.add_comment(current_type)
end

-- The compose buffer name of a new comment on `file` lines start_line..end_line;
-- the draft of text typed there and not added is kept under it (see compose)
local NEW_PREFIX = 'review://new/'

local function new_name(file, start_line, end_line)
  return NEW_PREFIX .. utils.path_key(file) .. ':' .. start_line .. '-' .. end_line
end

-- Store a new comment of `comment_type` with body `text` on `selection` (as
-- context.selection read it) of `file`, in the review of scope `sc` (chosen
-- when the float opened, never the current window's or cwd's now). One
-- location for the anchor's snapshot and the add event naming it. The
-- snapshot is stored only now, so a comment never added leaves none.
-- Returns: 'saved' and the '<TYPE> added to <file>:<line>' message; or nil
-- and the reason it was refused (a string, when one is known)
local function write_new(sc, file, comment_type, selection, text)
  local added, err = scope.run(sc, function()
    local snap, snap_err = context.snapshot_lines(selection.lines)
    if snap_err then
      vim.notify('review: snapshot not saved, the comment is anchored by its lines only: '
        .. tostring(snap_err), vim.log.levels.WARN)
    end
    return store.add({
      filename = file,
      kind = comment_type:lower(),
      body = text,
      lnum = selection.start_line,
      end_lnum = selection.end_line,
      anchor = context.anchor(selection.start_line, selection.end_line, snap),
      context = selection.context,
      created_at = os.time(),
    })
  end)
  if not added then return nil, err end
  local where = vim.fn.fnamemodify(file, ':.') .. ':' .. selection.start_line
  if selection.start_line ~= selection.end_line then where = where .. '-' .. selection.end_line end
  return 'saved', comment_type:upper() .. ' added to ' .. where
end

-- The compose target for a new comment of `comment_type` on `selection` (as
-- context.selection read it) of `file`, in the review of scope `sc`. Its
-- write stores the text on that selection, in that review, never on
-- whatever buffer is current when the float saves.
local function new_target(sc, file, comment_type, selection)
  local range = ''
  if selection.start_line ~= selection.end_line then
    range = ' (L' .. selection.start_line .. '-' .. selection.end_line .. ')'
  end
  return {
    name = new_name(file, selection.start_line, selection.end_line),
    kind = comment_type:lower(),
    title = function(kind) return ' ' .. kind:upper() .. ' comment' .. range .. ' ' end,
    subject = function(kind) return kind:upper() .. ' comment' end,
    verb = 'added',
    draft = true,
    write = function(text, kind) return write_new(sc, file, kind, selection, text) end,
  }
end

-- Add comment to quickfix and place sign. `range` ({ start_line, end_line })
-- is optional, for multiline comments. `text`, when given, is the comment's
-- body, added at once with no float; blank text adds nothing.
function M.add_comment(comment_type, range, text)
  local type_config = utils.get_comment_type_config(comment_type)
  if not type_config then
    print('Error: Unknown comment type: ' .. comment_type)
    return
  end

  -- Only files (and the diff buffers that map to one) can carry a comment
  local file = utils.get_real_filepath()
  local buftype = vim.bo.buftype
  if file == '' or (buftype ~= '' and buftype ~= 'acwrite' and not utils.is_special_buffer()) then
    vim.notify('review: cannot add a comment here: this buffer is not a file',
      vim.log.levels.WARN)
    return
  end
  -- A diff-plugin buffer that shows no file (a panel, diffview://null, a
  -- fugitive summary or commit): its name did not map to a path
  if utils.is_unresolved(file) then
    vim.notify('review: cannot add a comment here: this buffer does not show a file',
      vim.log.levels.WARN)
    return
  end
  -- The file's own review (see scope.lua), chosen once here: the float and
  -- the write after it stay in it, whatever buffer or directory is current
  -- by then
  local sc = scope.for_action(file)
  if not sc then return end
  -- A review in the repo is committed: no snapshots of ignored files
  local committable, refusal = scope.run(sc, store.commentable, file)
  if not committable then
    ---@cast refusal string
    vim.notify(refusal, vim.log.levels.WARN)
    return
  end

  local start_line, end_line

  if range then
    start_line = range[1]
    end_line = range[2]
    -- Ensure start_line is less than or equal to end_line
    if start_line > end_line then
      start_line, end_line = end_line, start_line
    end
  else
    start_line = vim.fn.line('.')
    end_line = start_line
  end

  -- The commented lines and their git context as they are now, before the
  -- float opens: a git failure stops the add before anything is typed, and
  -- the comment points at these lines whatever the code does meanwhile
  local bufnr = vim.api.nvim_get_current_buf()
  local selection, git_err = context.selection(file, start_line, end_line, bufnr)
  if not selection then
    vim.notify('review: cannot add a comment here: ' .. git_err, vim.log.levels.ERROR)
    return
  end

  local target = new_target(sc, file, comment_type, selection)
  if text == nil then
    compose.open(target)
  elseif not text:match('^%s*$') then
    compose.submit(target, text, target.kind)
  end
end

-- Add comment from visual selection
function M.add_comment_visual(comment_type)
  -- Exit visual mode first to set the '< and '> marks
  vim.cmd('normal! \27')  -- ESC to exit visual mode

  local start_line = vim.fn.line("'<")
  local end_line = vim.fn.line("'>")

  -- Ensure start_line is less than or equal to end_line
  if start_line > end_line then
    start_line, end_line = end_line, start_line
  end

  M.add_comment(comment_type, { start_line, end_line })
end

-- Split `line` into pieces at most `width` display cells wide, breaking at the
-- last whitespace that fits (kept on the piece) or else hard-cutting. Widths
-- are measured in cells and cuts fall on character boundaries, so multibyte
-- and double-width text wraps without splitting a character.
local function wrap_line(line, width)
  local out = {}
  while vim.fn.strdisplaywidth(line) > width do
    -- The longest character prefix that fits in width cells
    local nchars, n, cells = vim.fn.strchars(line), 0, 0
    while n < nchars do
      local w = vim.fn.strdisplaywidth(vim.fn.strcharpart(line, n, 1))
      if cells + w > width then break end
      cells, n = cells + w, n + 1
    end
    -- A single character wider than the float still makes progress
    if n == 0 then n = 1 end
    local head = vim.fn.strcharpart(line, 0, n)
    -- %s only matches ASCII bytes, so a cut after one is a character boundary
    local cut = head:match('.*()%s') or #head
    table.insert(out, line:sub(1, cut))
    line = line:sub(cut + 1):gsub('^%s+', '')
  end
  table.insert(out, line)
  return out
end

-- The note shown above an outdated comment's thread
M.OUTDATED_NOTE = 'outdated — code changed since comment'

-- What the user has read, in memory only: comment id -> store.fingerprint of
-- the comment as its thread was last drawn, or as an approve or withdraw of
-- the user's own left it. An entry stays until replaced: one that no longer
-- matches the comment is harmless, and the store refuses the approve.
local seen = {}

-- Record that the thread of comment `c` is being drawn now (the float or
-- the list preview), from the very table drawn. Approving needs this, and
-- the thread and code unchanged since.
function M.mark_seen(c)
  seen[c.id] = store.fingerprint(c)
end

-- Comment `c`'s thread as display lines at most `width` cells wide (a longer
-- word is cut): its headline, then each turn after a blank line. Bodies and
-- responses may contain newlines (Lua API, external tools, imports); buffer
-- lines cannot, so each is split before wrapping.
function M.thread_lines(c, width)
  local out = {}
  local function add(text)
    for _, part in ipairs(vim.split(text, '\n', { plain = true })) do
      vim.list_extend(out, wrap_line(part, width))
    end
  end
  add(store.headline(c))
  for _, t in ipairs(store.turns(c)) do
    table.insert(out, '')
    add(store.turn_line(t))
  end
  return out
end

-- Every comment whose range (as shown in the current buffer) covers the
-- cursor line, sorted by start line. Run in the scope of the buffer's file
-- (scope.run): it reads that review.
local function comments_on_line()
  local file = utils.get_real_filepath()
  local line = vim.fn.line('.')
  local comments = {}
  local start_of = {}
  local bufnr = vim.api.nvim_get_current_buf()
  store.all()
  if file == '' then return comments end
  for _, item in ipairs(store.in_file(utils.path_key(file))) do
    local lnum, end_lnum = utils.range_in(item, bufnr)
    if lnum and lnum <= line and end_lnum >= line then
      table.insert(comments, item)
      start_of[item] = lnum
    end
  end
  table.sort(comments, function(a, b) return start_of[a] < start_of[b] end)
  return comments
end

local DIFF_MISS = 'No comment on this line (diff buffer shows another revision)'

-- Whether diff buffer `bufnr` hides some comment on `file`: one with no
-- anchor snapshot, or anchored to another revision than the buffer holds
local function hidden_in_diff_buffer(bufnr, file)
  if not utils.is_special_buffer(bufnr) then return false end
  for _, item in ipairs(store.all()) do
    if utils.files_match(item.filename, file) and utils.range_in(item, bufnr) == nil then
      return true
    end
  end
  return false
end

-- The message for a line with no comment in the current buffer
local function no_comment_message()
  if hidden_in_diff_buffer(vim.api.nvim_get_current_buf(), utils.get_real_filepath()) then
    return DIFF_MISS
  end
  return 'No comment on this line'
end

-- Show every comment whose range covers the current line, in line order, of
-- the review of the buffer's file (see scope.lua)
function M.view_comment()
  local sc = scope.for_action(utils.get_real_filepath())
  if not sc then return end
  local width = math.min(80, vim.o.columns - 4)
  local wrapped, none = scope.run(sc, function()
    local comments = comments_on_line()
    if #comments == 0 then return nil, no_comment_message() end

    -- A diff buffer shows a comment only where it holds the anchor's own
    -- snapshot, so the comment is current there: its working-file state is
    -- left out, as it is from the sign
    local special = utils.is_special_buffer(vim.api.nvim_get_current_buf())

    local lines = {}
    for i, c in ipairs(comments) do
      if i > 1 then table.insert(lines, '') end
      if not special and store.is_outdated(c) then
        vim.list_extend(lines, wrap_line(M.OUTDATED_NOTE, width))
      end
      M.mark_seen(c)
      vim.list_extend(lines, M.thread_lines(c, width))
    end
    return lines
  end)

  if not wrapped then
    print(none)
    return
  end

  -- One float at a time: replace any float still open
  jump.close_float()

  local height = math.min(#wrapped, 20)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, wrapped)
  vim.bo[buf].modifiable = false

  local win = vim.api.nvim_open_win(buf, false, {
    relative = 'cursor', row = 1, col = 0,
    width = width, height = height,
    style = 'minimal', border = 'rounded',
  })
  vim.wo[win].wrap = true

  -- Close on cursor move or leaving the buffer (the jump module's handler,
  -- in the ReviewFloat group, which removes itself on close)
  jump.float_opened(win)
end

-- Remove the comment with this id, warning when the review could not be
-- changed and saying so when the comment is already gone (store.remove
-- re-resolves the id, so a stale id removes nothing).
-- Returns: true when the comment was removed
local function delete_one(id)
  local removed, failure = store.remove(id)
  if removed == nil and failure == 'partial' then
    vim.notify('review: the change was only partly written; the comment may not have been deleted',
      vim.log.levels.WARN)
  elseif removed == nil then
    vim.notify('review: the review could not be changed; the comment was not deleted',
      vim.log.levels.WARN)
  elseif removed == 0 then
    print('Comment no longer exists')
  else
    return true
  end
  return false
end
M.delete_one = delete_one

-- Which comment on the cursor line? None prints a message, one is taken at
-- once, several are offered in a picker (cancelling it takes none).
-- opts.prompt: the picker's title
-- opts.format_item: optional function(comment, headline) giving a comment's
--   picker row; by default the first line of its headline
-- opts.none: optional function giving the message for no comment; by default
--   no_comment_message
-- on_pick(comment, headline, sc): called at most once, in the review of the
--   buffer's file (scope `sc`, see scope.lua: chosen here, before any
--   picker opened, so a callback never takes the review of whatever buffer or
--   directory is current by then; run later work in it with scope.run), with
--   a copy of the comment and its headline as read before any picker opened,
--   since vim.ui.select may return after the review has changed: act on
--   comment.id, and do not look the cursor line up again
local function pick_at_cursor(opts, on_pick)
  local sc = scope.for_action(utils.get_real_filepath())
  if not sc then return end
  local matches = scope.run(sc, function()
    local found = {}
    for _, c in ipairs(comments_on_line()) do
      table.insert(found, { comment = vim.deepcopy(c), headline = store.headline(c) })
    end
    return found
  end)
  if #matches == 0 then
    print(scope.run(sc, opts.none or no_comment_message))
  elseif #matches == 1 then
    scope.run(sc, on_pick, matches[1].comment, matches[1].headline, sc)
  else
    -- First line only: a multi-line body would break the picker row
    local format_item = opts.format_item or function(_, headline) return (headline:match('^[^\n]*')) end
    vim.ui.select(matches, {
      prompt = opts.prompt,
      format_item = function(m) return format_item(m.comment, m.headline) end,
    }, function(m)
      if m then scope.run(sc, on_pick, m.comment, m.headline, sc) end
    end)
  end
end

-- Delete the comment covering the cursor line; when several do, ask which
local function delete_at_cursor()
  local file = utils.get_real_filepath()
  local line = vim.fn.line('.')
  local display_file = vim.fn.fnamemodify(file, ':.')
  pick_at_cursor({
    prompt = 'Delete which comment?',
    none = function()
      if hidden_in_diff_buffer(vim.api.nvim_get_current_buf(), file) then return DIFF_MISS end
      return string.format('No comments found in %s:%d', display_file, line)
    end,
  }, function(comment)
    if delete_one(comment.id) then
      print(string.format('Deleted 1 comment(s) from %s:%d', display_file, line))
    end
  end)
end

-- Delete the comment at the current line (a choice is offered when several
-- cover it), or every comment overlapping `range` ({start_line, end_line})
function M.delete_comment(range)
  if not range then
    delete_at_cursor()
    return
  end

  local file = utils.get_real_filepath()
  local sc = scope.for_action(file)
  if not sc then return end
  local start_line = range[1]
  local end_line = range[2]
  -- Ensure start_line is less than or equal to end_line
  if start_line > end_line then
    start_line, end_line = end_line, start_line
  end

  -- Remove comments overlapping the specified range, from the review of the
  -- buffer's file
  local bufnr = vim.api.nvim_get_current_buf()
  scope.run(sc, function()
    local comments_deleted, failure = store.remove_if(function(item)
      local item_start, item_end = utils.range_in(item, bufnr)
      return item_start ~= nil and utils.files_match(item.filename, file) and
             item_start <= end_line and item_end >= start_line
    end)

    if comments_deleted == nil and failure == 'partial' then
      vim.notify('review: the change was only partly written; some comments may not have been deleted',
        vim.log.levels.WARN)
    elseif comments_deleted == nil then
      vim.notify('review: the review could not be changed; no comment was deleted',
        vim.log.levels.WARN)
    elseif comments_deleted > 0 then
      local display_file = vim.fn.fnamemodify(file, ':.')
      if start_line ~= end_line then
        print(string.format('Deleted %d comment(s) from %s:%d-%d', comments_deleted, display_file, start_line, end_line))
      else
        print(string.format('Deleted %d comment(s) from %s:%d', comments_deleted, display_file, start_line))
      end
    elseif hidden_in_diff_buffer(bufnr, file) then
      print(DIFF_MISS)
    else
      local display_file = vim.fn.fnamemodify(file, ':.')
      if start_line ~= end_line then
        print(string.format('No comments found in %s:%d-%d', display_file, start_line, end_line))
      else
        print(string.format('No comments found in %s:%d', display_file, start_line))
      end
    end
  end)
end

-- Delete comment from visual selection
function M.delete_comment_visual()
  -- Exit visual mode first to set the '< and '> marks
  vim.cmd('normal! \27')  -- ESC to exit visual mode

  local start_line = vim.fn.line("'<")
  local end_line = vim.fn.line("'>")

  -- Ensure start_line is less than or equal to end_line
  if start_line > end_line then
    start_line, end_line = end_line, start_line
  end

  M.delete_comment({ start_line, end_line })
end

-- The name of the editor buffer for the comment with this id
local EDITOR_PREFIX = 'review://edit/'

-- The name of the float for comment `id` of the review of captured scope
-- `sc`: prefix, id, and a short digest of the review's events dir. compose
-- reuses an open float of the same name, so the digest keeps two reviews that
-- hold the same id (worktrees or clones sharing committed .review events)
-- from sharing a float, and with it the write closure of the first.
local function float_name(prefix, sc, id)
  return prefix .. id .. '@' .. vim.fn.sha256(sc.loc.events):sub(1, 8)
end

-- Edit the comment with this id (`comment` as read before opening: its body
-- and kind) of the review of scope `sc` in the compose float holding its
-- body. <CR> or :w saves the text and the type the float's title shows (one
-- update, nothing when neither changed), in that review. A failed save
-- keeps the float open.
local function open_editor(sc, id, comment)
  compose.open({
    name = float_name(EDITOR_PREFIX, sc, id),
    lines = vim.split(comment.body or '', '\n', { plain = true }),
    kind = comment.kind,
    subject = 'the comment',
    verb = 'edited',
    write = function(text, kind)
      local result, err = scope.run(sc, store.edit, id, text, kind)
      if result == 'edited' then return 'saved', 'Comment edited' end
      if result == 'missing' then return 'gone' end
      if result == nil then return nil, err end
      return result
    end,
  })
end

-- Edit the text and type of a comment: the one covering the cursor line
-- (a choice is offered when several do), in an editor float (see
-- open_editor). Ids, bodies and kinds are taken before any prompt, since
-- vim.ui prompts may return after the review has changed.
function M.edit_comment()
  pick_at_cursor({ prompt = 'Edit which comment?' }, function(comment, _, sc)
    open_editor(sc, comment.id, comment)
  end)
end

-- Open the editor float on the comment with this id of the review of scope
-- `sc` (a captured one, see scope.lua; default the cwd's), or say it is gone
function M.edit_by_id(id, sc)
  sc = sc or scope.capture(scope.cwd)
  local c = scope.run(sc, store.get, id)
  if not c then
    print('Comment no longer exists')
    return
  end
  open_editor(sc, id, c)
end

-- The compose target for a user reply to the comment with this id of the
-- review of scope `sc`
local REPLY_PREFIX = 'review://reply/'

local function reply_target(sc, id)
  return {
    name = float_name(REPLY_PREFIX, sc, id),
    title = ' Reply ',
    subject = 'the reply',
    verb = 'saved',
    write = function(text)
      local result, err = scope.run(sc, store.reply, id, 'user', 'reply', text)
      if result == 'replied' then return 'saved', 'replied' end
      if result == 'missing' then return 'gone' end
      return nil, err
    end,
  }
end

-- Reply to the comment covering the cursor line (a choice is offered when
-- several do), as the user: a user reply turn, never an agent one. A
-- non-blank `text` is saved at once; otherwise the compose float opens. Only
-- the id is kept from the pick: the cursor may move before the float saves.
function M.reply(text)
  pick_at_cursor({ prompt = 'Reply to which comment?' }, function(comment, _, sc)
    local target = reply_target(sc, comment.id)
    if text and vim.trim(text) ~= '' then
      compose.submit(target, vim.trim(text))
    else
      compose.open(target)
    end
  end)
end

-- A comment's approval state, as the approve picker shows it
local function approval_state(c)
  if store.is_approved(c) then return 'approved' end
  local turns = store.turns(c)
  local last = turns[#turns]
  if last and last.author == 'agent' then return 'awaiting approval' end
  return 'no reply'
end

-- Approve the agent's last reply to the comment covering the cursor line,
-- or take the approval back when it is approved (a choice is offered when
-- several cover it). The direction comes from the state the comment had when
-- the command ran, the one a picker row showed, never from the comment as it
-- is when the picker answers: a row that showed approved must not approve a
-- reply that came in since, which the user has not read. The store checks
-- the turns as they are then and refuses a toggle that no longer applies.
-- Approving also needs the comment opened (see M.mark_seen) and unchanged
-- since: the store refuses an approve whose fingerprint no longer matches.
function M.approve()
  pick_at_cursor({
    prompt = 'Approve/unapprove which comment?',
    format_item = function(comment, headline)
      return headline:match('^[^\n]*') .. ' (' .. approval_state(comment) .. ')'
    end,
  }, function(comment)
    local on = approval_state(comment) ~= 'approved'
    local id = comment.id
    if on and not seen[id] then
      vim.notify('review: open the comment (:ReviewView) to read it before approving', vim.log.levels.WARN)
      return
    end
    local result, after = store.set_approve(id, on, seen[id])
    if result == 'replied' then
      if after then seen[id] = after end
      vim.notify(on and 'approved' or 'unapproved')
    elseif result == 'no_reply' then
      vim.notify('no reply to approve')
    elseif result == 'changed' then
      vim.notify('review: the comment changed since you opened it; open it again to approve', vim.log.levels.WARN)
    else
      vim.notify('review: the approval was not changed', vim.log.levels.WARN)
    end
  end)
end

local FIX_PREFIX = 'review://fix/'

-- Open the commit `sha` as `git show --stat --patch` output in a read-only
-- scratch buffer in a split, named FIX_PREFIX .. its first 7 characters.
-- A commit already shown in a window is focused instead. When git show
-- fails, warns and opens nothing.
local function open_fix(sha)
  local short = sha:sub(1, 7)
  local name = FIX_PREFIX .. short
  -- By exact name: bufnr() would also take a unique partial match
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b) == name then
      local win = vim.fn.bufwinid(b)
      if win ~= -1 then
        vim.api.nvim_set_current_win(win)
        return
      end
      vim.api.nvim_buf_delete(b, { force = true })
      break
    end
  end

  local root = store.root()
  local lines = root and utils.git(root, { 'show', '--stat', '--patch', sha })
  if not lines then
    vim.notify('review: could not show ' .. short .. ': git show failed', vim.log.levels.WARN)
    return
  end

  vim.cmd('split')
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].buftype = 'nofile'
  vim.api.nvim_buf_set_name(buf, name)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = 'git'
  vim.bo[buf].modifiable = false
  vim.api.nvim_win_set_buf(0, buf)
end

-- Open the fix commit of the comment covering the cursor line (a choice is
-- offered when several cover it): the commit whose Review-Comment trailer
-- names it, near when the comment was made (see fixes.commits). Several are
-- offered newest first. Fixes are looked up only here, never on a redraw.
function M.fix()
  pick_at_cursor({ prompt = 'Fix for which comment?' }, function(comment, _, sc)
    local list, err = fixes.commits(comment.id, { at = comment.created_at })
    if not list then
      vim.notify('review: could not look up fixes: ' .. err, vim.log.levels.WARN)
    elseif #list == 0 then
      vim.notify('no commit names this comment (Review-Comment: ' .. comment.id .. ')')
    elseif #list == 1 then
      open_fix(list[1].sha)
    else
      vim.ui.select(list, {
        prompt = 'Which fix commit?',
        format_item = function(c) return c.sha:sub(1, 7) .. ' ' .. c.subject end,
      }, function(c)
        if c then scope.run(sc, open_fix, c.sha) end
      end)
    end
  end)
end

-- Re-read the configured types after setup() (see sync_cycle_state)
M.sync_cycle_state = sync_cycle_state

-- The comment type the cycle is on
M.current_cycle_type = get_current_cycle_type

return M

-- Auto-load file for review.nvim
-- Defines user commands

if vim.g.loaded_review then
  return
end
vim.g.loaded_review = 1

-- Create user commands
-- :ReviewAdd {type} and :ReviewAdd<Type> for each comment type (setup()
-- recreates them for the configured types)
require('review.commands').create()

vim.api.nvim_create_user_command('ReviewExport', function()
  require('review').export_review()
end, { desc = 'Export review to markdown and clipboard' })

vim.api.nvim_create_user_command('ReviewClear', function(o)
  require('review').clear_review({ confirm = not o.bang })
end, { bang = true, desc = 'Clear all review comments (asks first; ! skips the question)' })

vim.api.nvim_create_user_command('ReviewList', function()
  require('review').pick()
end, { desc = 'List the review comments in a Telescope picker' })

vim.api.nvim_create_user_command('ReviewTrash', function()
  require('review').show_trash()
end, { desc = 'List deleted review comments (newest first) in a Telescope picker' })

vim.api.nvim_create_user_command('ReviewRestore', function(o)
  require('review').restore_comment(o.args)
end, {
  nargs = '?',
  complete = function(lead) return require('review').complete_trash_ids(lead) end,
  desc = 'Restore a deleted comment (default: the last deletion or clear)',
})

vim.api.nvim_create_user_command('ReviewHistory', function(o)
  require('review').history(o.args)
end, {
  nargs = '?',
  complete = function(lead) return require('review').complete_ids(lead) end,
  desc = 'Show the event history of a comment, or the last 50 events',
})

vim.api.nvim_create_user_command('ReviewReanchor', function()
  require('review').reanchor()
end, { desc = 'Re-anchor the outdated comment on current line to its current lines' })

vim.api.nvim_create_user_command('ReviewFix', function()
  require('review').fix()
end, { desc = 'Open the fix commit of the comment on current line' })

vim.api.nvim_create_user_command('ReviewLoad', function()
  require('review').load_review()
end, { desc = 'Reload the review from its journal' })

vim.api.nvim_create_user_command('ReviewSummary', function()
  require('review').summary()
end, { desc = 'Show review summary' })

vim.api.nvim_create_user_command('ReviewGoto', function()
  require('review').goto_real_file()
end, { desc = 'Go to real file from diff buffer' })

vim.api.nvim_create_user_command('ReviewView', function()
  require('review').view_comment()
end, { desc = 'View comment on current line' })

vim.api.nvim_create_user_command('ReviewEdit', function()
  require('review').edit_comment()
end, { desc = 'Edit comment at current line' })

vim.api.nvim_create_user_command('ReviewApprove', function()
  require('review').approve()
end, { desc = 'Approve or unapprove the comment on current line' })

vim.api.nvim_create_user_command('ReviewReply', function(o)
  require('review').reply(o.args)
end, { nargs = '?', desc = 'Reply to the comment on current line' })

vim.api.nvim_create_user_command('ReviewDelete', function(o)
  require('review').delete_comment(require('review.commands').range_of(o))
end, { range = true, desc = 'Delete comment(s) at current line or range' })

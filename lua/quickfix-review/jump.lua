-- The comment float's lifetime: the float edit.view_comment opens closes on
-- the next CursorMoved or BufLeave.
local M = {}

-- The open comment float: { win, autocmd }
local float

-- Close the comment float (if still open) and remove its close handler
function M.close_float()
  if not float then return end
  pcall(vim.api.nvim_win_close, float.win, true)
  pcall(vim.api.nvim_del_autocmd, float.autocmd)
  float = nil
end

-- `win` is the float view_comment just opened (it closed any old one
-- first): record it with one close handler (augroup QuickfixReviewFloat,
-- over CursorMoved and BufLeave; test_setup.lua counts them). Closing the
-- window wipes its buffer (bufhidden=wipe).
function M.float_opened(win)
  local group = vim.api.nvim_create_augroup('QuickfixReviewFloat', { clear = false })
  float = { win = win }
  float.autocmd = vim.api.nvim_create_autocmd({ 'CursorMoved', 'BufLeave' }, {
    group = group,
    callback = function() M.close_float() end,
  })
end

return M

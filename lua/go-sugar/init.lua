local lambda = require("go-sugar.lambda")
local pipeline = require("go-sugar.pipeline")
local tables = require("go-sugar.tables")
local view = require("go-sugar.view")
local hl = require("go-sugar.hl")

local M = {}

local ns = vim.api.nvim_create_namespace("go-sugar")
local config = {
  arrow = "=>",
  hl = "Special",
  pipeline = { prefix = "_x", op = "|>", op_hl = "Special", text_hl = "Normal" },
  tables = { keyword = "table", keyword_hl = "@keyword.go", header_hl = "Special", text_hl = "Normal" },
}
local enabled = true
local attached = {} ---@type table<integer, integer> buf -> last rendered cursor row

-- Operators and Visual mode act on real lines, hidden ones included, so the
-- sugar is dropped while one is in use.
local function suspended()
  local mode = vim.api.nvim_get_mode().mode
  return mode:match("^no") ~= nil or mode:match("^[vV\22]") ~= nil
end

local function cursor_row(buf)
  if vim.api.nvim_get_current_buf() == buf then
    return vim.api.nvim_win_get_cursor(0)[1] - 1
  end
end

function M.render(buf)
  buf = (buf == nil or buf == 0) and vim.api.nvim_get_current_buf() or buf
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if not enabled or suspended() then
    return
  end

  local ok, parser = pcall(vim.treesitter.get_parser, buf, "go")
  if not ok or not parser then
    return
  end
  local tree = parser:parse()[1]
  if not tree then
    return
  end

  hl.reset()
  local skip_row = cursor_row(buf)
  lambda.render(buf, ns, tree:root(), config, skip_row)
  local views = pipeline.views(buf, tree:root(), config)
  vim.list_extend(views, tables.views(buf, tree:root(), config))
  view.place(buf, ns, views, skip_row)

  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if vim.wo[win].conceallevel < 2 then
      vim.wo[win].conceallevel = 2
    end
  end
  attached[buf] = skip_row or -1
end

function M.attach(buf)
  buf = (buf == nil or buf == 0) and vim.api.nvim_get_current_buf() or buf
  local group = vim.api.nvim_create_augroup("go-sugar-" .. buf, { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "TextChanged", "InsertLeave" }, {
    group = group,
    buffer = buf,
    callback = function()
      M.render(buf)
    end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = buf,
    callback = function()
      if cursor_row(buf) ~= attached[buf] then
        M.render(buf)
      end
    end,
  })
  local was_suspended = false
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = group,
    buffer = buf,
    callback = function()
      if suspended() ~= was_suspended then
        was_suspended = not was_suspended
        M.render(buf)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = buf,
    callback = function()
      attached[buf] = nil
      pcall(vim.api.nvim_del_augroup_by_id, group)
    end,
  })
  M.render(buf)
end

function M.toggle()
  enabled = not enabled
  for buf in pairs(attached) do
    M.render(buf)
  end
  return enabled
end

function M.setup(opts)
  config = vim.tbl_deep_extend("force", config, opts or {})
  vim.api.nvim_create_autocmd("FileType", {
    group = vim.api.nvim_create_augroup("go-sugar", { clear = true }),
    pattern = "go",
    callback = function(ev)
      M.attach(ev.buf)
    end,
  })
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == "go" then
      M.attach(buf)
    end
  end
end

return M

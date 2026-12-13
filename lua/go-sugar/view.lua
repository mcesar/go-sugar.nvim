-- Shared placement of views: source rows hidden with conceal_lines, shown as virt_lines.
local M = {}

---@class go_sugar.View
---@field sr integer first hidden row
---@field er integer last hidden row
---@field lines table[] virt_lines chunks

--- Leading whitespace of `row` as spaces, so virtual lines keep its indentation.
function M.indent_of(buf, row)
  local ws = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]:match("^%s*")
  local ts = vim.bo[buf].tabstop
  local width = 0
  for c in ws:gmatch(".") do
    width = c == "\t" and (math.floor(width / ts) + 1) * ts or width + 1
  end
  return string.rep(" ", width)
end

--- Views that hold `skip_row` are dropped, so the code under the cursor stays real.
---@param views go_sugar.View[]
function M.place(buf, ns, views, skip_row)
  views = vim.tbl_filter(function(v)
    return not (skip_row and skip_row >= v.sr and skip_row <= v.er)
  end, views)
  table.sort(views, function(a, b)
    return a.sr < b.sr
  end)

  local hidden = {}
  for _, v in ipairs(views) do
    for row = v.sr, v.er do
      hidden[row] = true
    end
  end

  -- virt_lines on a concealed row are not drawn, so each view goes on the nearest
  -- visible row: above the next one, else below the previous one.
  local line_count = vim.api.nvim_buf_line_count(buf)
  local anchors, order = {}, {}
  for _, v in ipairs(views) do
    local row, above = v.er + 1, true
    while row < line_count and hidden[row] do
      row = row + 1
    end
    if row >= line_count then
      row, above = v.sr - 1, false
      while row >= 0 and hidden[row] do
        row = row - 1
      end
    end
    if row >= 0 then
      local key = row .. (above and "a" or "b")
      if not anchors[key] then
        anchors[key] = { row = row, above = above, lines = {} }
        order[#order + 1] = key
      end
      vim.list_extend(anchors[key].lines, v.lines)
      vim.api.nvim_buf_set_extmark(buf, ns, v.sr, 0, { end_row = v.er, conceal_lines = "" })
    end
  end
  for _, key in ipairs(order) do
    local a = anchors[key]
    vim.api.nvim_buf_set_extmark(buf, ns, a.row, 0, { virt_lines = a.lines, virt_lines_above = a.above })
  end
end

return M

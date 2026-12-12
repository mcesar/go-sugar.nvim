-- One-line Go func literals with a single return, shown as `(x, y) => x + y`.
local M = {}

local query ---@type vim.treesitter.Query?

local function get_query()
  query = query or vim.treesitter.query.parse("go", "(func_literal) @lambda")
  return query
end

function M.is_code(node)
  return node:named() and node:type() ~= "comment"
end

-- Newer tree-sitter-go wraps block statements in a statement_list; older versions do not.
function M.statements(node)
  local stmts = {}
  for child in node:iter_children() do
    if M.is_code(child) then
      if child:type() == "statement_list" then
        for stmt in child:iter_children() do
          if M.is_code(stmt) then
            stmts[#stmts + 1] = stmt
          end
        end
      else
        stmts[#stmts + 1] = child
      end
    end
  end
  return stmts
end

local function param_names(params, buf)
  local names = {}
  for decl in params:iter_children() do
    local t = decl:type()
    if t == "parameter_declaration" or t == "variadic_parameter_declaration" then
      for _, name in ipairs(decl:field("name")) do
        names[#names + 1] = vim.treesitter.get_node_text(name, buf)
      end
    end
  end
  return names
end

---@return string? text the short form, or nil if the literal does not qualify
local function short_form(node, buf, config)
  local params = node:field("parameters")[1]
  local body = node:field("body")[1]
  if not (params and body) then
    return nil
  end
  local stmts = M.statements(body)
  if #stmts ~= 1 or stmts[1]:type() ~= "return_statement" then
    return nil
  end
  local expr
  for child in stmts[1]:iter_children() do
    if M.is_code(child) then
      expr = child
      break
    end
  end
  if not expr then
    return nil
  end
  local names = table.concat(param_names(params, buf), ", ")
  return ("(%s) %s %s"):format(names, config.arrow, vim.treesitter.get_node_text(expr, buf))
end

---@class go_sugar.Lambda
---@field row integer
---@field sc integer
---@field ec integer
---@field text string

--- Outermost one-line literals under `root` that have a short form, in source order.
---@return go_sugar.Lambda[]
function M.collect(root, buf, config, skip_row)
  local found = {}
  local rs, _, re = root:range()
  for _, node in get_query():iter_captures(root, buf, rs, re + 1) do
    local sr, sc, er, ec = node:range()
    if sr == er and sr ~= skip_row then
      local nested = false
      for _, f in ipairs(found) do
        if f.row == sr and sc >= f.sc and ec <= f.ec then
          nested = true
          break
        end
      end
      local text = not nested and short_form(node, buf, config)
      if text then
        found[#found + 1] = { row = sr, sc = sc, ec = ec, text = text }
      end
    end
  end
  return found
end

--- Source text of a one-line node, with its lambdas in short form.
function M.sugar_text(node, buf, config)
  local _, nsc = node:start()
  local text = vim.treesitter.get_node_text(node, buf)
  local found = M.collect(node, buf, config)
  for i = #found, 1, -1 do
    local f = found[i]
    text = text:sub(1, f.sc - nsc) .. f.text .. text:sub(f.ec - nsc + 1)
  end
  return text
end

function M.render(buf, ns, root, config, skip_row)
  for _, f in ipairs(M.collect(root, buf, config, skip_row)) do
    vim.api.nvim_buf_set_extmark(buf, ns, f.row, f.sc, {
      end_row = f.row,
      end_col = f.ec,
      conceal = "",
      virt_text = { { f.text, config.hl } },
      virt_text_pos = "inline",
    })
  end
end

return M

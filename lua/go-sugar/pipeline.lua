-- Chains of `_x<N> := ...` temporaries, shown as a `|>` pipeline in virtual lines.
local lambda = require("go-sugar.lambda")
local view = require("go-sugar.view")
local hl = require("go-sugar.hl")

local M = {}

local list_query ---@type vim.treesitter.Query?
local id_query ---@type vim.treesitter.Query?

local function get_list_query()
  if not list_query then
    local ok, q = pcall(vim.treesitter.query.parse, "go", "(statement_list) @list")
    list_query = ok and q or vim.treesitter.query.parse("go", "(block) @list")
  end
  return list_query
end

local function get_id_query()
  id_query = id_query or vim.treesitter.query.parse("go", "(identifier) @id")
  return id_query
end

local function text(node, buf)
  return vim.treesitter.get_node_text(node, buf)
end

local function code_children(node)
  local out = {}
  for child in node:iter_children() do
    if lambda.is_code(child) then
      out[#out + 1] = child
    end
  end
  return out
end

local function only_child(node)
  local children = node and code_children(node) or {}
  return #children == 1 and children[1] or nil
end

--- `name := expr`, alone on its line. Returns the name, the expression node and the name node.
local function simple_decl(stmt, buf)
  if stmt:type() ~= "short_var_declaration" then
    return nil
  end
  local sr, _, er = stmt:range()
  if sr ~= er then
    return nil
  end
  local line = vim.api.nvim_buf_get_lines(buf, sr, sr + 1, false)[1]
  if vim.trim(line) ~= text(stmt, buf) then
    return nil
  end
  local name = only_child(stmt:field("left")[1])
  local expr = only_child(stmt:field("right")[1])
  if not (name and expr) or name:type() ~= "identifier" then
    return nil
  end
  return text(name, buf), expr, name
end

--- The call with the piped value taken out of its first argument, or nil if
--- `temp` is not there. A value nested deeper in the first argument shows as `...`.
local function step_chunks(call, temp, buf, config)
  if call:type() ~= "call_expression" then
    return nil
  end
  local args_node = call:field("arguments")[1]
  if not args_node then
    return nil
  end
  local args = code_children(args_node)
  local first = args[1]
  if not first then
    return nil
  end
  local parts = {}
  if first:type() == "identifier" and text(first, buf) == temp then
    -- the piped value itself: drop it
  elseif step_chunks(first, temp, buf, config) then
    parts[1] = hl.plain("...", config.pipeline.text_hl)
  else
    return nil
  end
  local fallback = config.pipeline.text_hl
  for i = 2, #args do
    parts[#parts + 1] = lambda.sugar_chunks(args[i], buf, config, fallback)
  end
  local row, csc = call:start()
  local _, asc = args_node:start()
  local chunks = hl.concat(hl.range(buf, row, csc, asc, fallback), hl.plain("(", "@punctuation.bracket.go"))
  for i, part in ipairs(parts) do
    if i > 1 then
      vim.list_extend(chunks, hl.concat(hl.plain(",", "@punctuation.delimiter.go"), hl.plain(" ", fallback)))
    end
    vim.list_extend(chunks, part)
  end
  return hl.concat(chunks, hl.plain(")", "@punctuation.bracket.go"))
end

local function count_ids(scope, buf, is_temp)
  local counts = {}
  local sr, _, er = scope:range()
  for _, node in get_id_query():iter_captures(scope, buf, sr, er + 1) do
    local name = text(node, buf)
    if is_temp(name) then
      counts[name] = (counts[name] or 0) + 1
    end
  end
  return counts
end

---@class go_sugar.Chain
---@field sr integer first row
---@field er integer last row
---@field steps table[][] head expression, then each call, as chunks
---@field result table[] chunks

local function try_chain(stmts, i, ctx)
  local buf, config = ctx.buf, ctx.config
  local name, expr = simple_decl(stmts[i], buf)
  if not name or not ctx.is_temp(name) or next(count_ids(expr, buf, ctx.is_temp)) then
    -- a head that reads another temp belongs to a broken chain
    return nil
  end
  local steps = { lambda.sugar_chunks(expr, buf, config, config.pipeline.text_hl) }
  local j = i
  while stmts[j + 1] do
    local nxt = stmts[j + 1]
    if nxt:start() ~= stmts[j]:start() + 1 then
      return nil
    end
    local next_name, next_expr, name_node = simple_decl(nxt, buf)
    local result = next_name and hl.node(buf, name_node, config.pipeline.text_hl)
    if not next_name then
      return nil
    end
    if ctx.counts()[name] ~= 2 then
      return nil
    end
    j = j + 1
    local final = not ctx.is_temp(next_name)
    if final and next_expr:type() == "identifier" and text(next_expr, buf) == name then
      -- `evens := _x1` only names the result
      return { last = j, sr = stmts[i]:start(), er = nxt:start(), steps = steps, result = result }
    end
    local step = step_chunks(next_expr, name, buf, config)
    if not step then
      return nil
    end
    steps[#steps + 1] = step
    if final then
      return { last = j, sr = stmts[i]:start(), er = nxt:start(), steps = steps, result = result }
    end
    name = next_name
  end
end

---@return go_sugar.Chain[]
function M.find(root, buf, config)
  local pattern = "^" .. vim.pesc(config.pipeline.prefix) .. "%d+$"
  local function is_temp(name)
    return name:match(pattern) ~= nil
  end
  local chains = {}
  for _, list in get_list_query():iter_captures(root, buf) do
    local counts
    local ctx = {
      buf = buf,
      config = config,
      is_temp = is_temp,
      counts = function()
        -- A temp lives in this statement list, so every use of it is inside it.
        counts = counts or count_ids(list, buf, is_temp)
        return counts
      end,
    }
    local stmts = lambda.statements(list)
    local i = 1
    while i <= #stmts do
      local chain = try_chain(stmts, i, ctx)
      if chain then
        chains[#chains + 1] = chain
        i = chain.last + 1
      else
        i = i + 1
      end
    end
  end
  table.sort(chains, function(a, b)
    return a.sr < b.sr
  end)
  return chains
end

local function virt_lines(chain, buf, config)
  local p = config.pipeline
  local indent = view.indent_of(buf, chain.sr)
  local lines = { hl.concat({ { indent } }, chain.steps[1]) }
  for i = 2, #chain.steps do
    lines[#lines + 1] = hl.concat({ { indent } }, hl.plain(p.op .. " ", p.op_hl), chain.steps[i])
  end
  lines[#lines + 1] = hl.concat({ { indent } }, hl.plain(p.op .. " ", p.op_hl), chain.result)
  return lines
end

---@return go_sugar.View[]
function M.views(buf, root, config)
  local views = {}
  for _, c in ipairs(M.find(root, buf, config)) do
    views[#views + 1] = { sr = c.sr, er = c.er, lines = virt_lines(c, buf, config) }
  end
  return views
end

return M

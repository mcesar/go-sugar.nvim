-- Table-driven test cases (`name := []struct{...}{...}`), shown as an aligned table.
local lambda = require("go-sugar.lambda")
local view = require("go-sugar.view")
local hl = require("go-sugar.hl")

local M = {}

local query ---@type vim.treesitter.Query?
local comment_query ---@type vim.treesitter.Query?

local function get_query()
  query = query
    or vim.treesitter.query.parse(
      "go",
      "(short_var_declaration right: (expression_list (composite_literal type: (slice_type element: (struct_type))))) @decl"
    )
  return query
end

local function get_comment_query()
  comment_query = comment_query or vim.treesitter.query.parse("go", "(comment) @c")
  return comment_query
end

local function text(node, buf)
  return vim.treesitter.get_node_text(node, buf)
end

local function line(buf, row)
  return vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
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

local function first_descendant(node, type)
  for child in node:iter_children() do
    if child:type() == type then
      return child
    end
  end
end

--- Field names in order, or nil if a field is embedded.
local function field_names(struct, buf)
  local list = first_descendant(struct, "field_declaration_list")
  if not list then
    return nil
  end
  local names = {}
  for _, decl in ipairs(code_children(list)) do
    local decl_names = decl:field("name")
    if decl:type() ~= "field_declaration" or #decl_names == 0 then
      return nil
    end
    for _, name in ipairs(decl_names) do
      names[#names + 1] = text(name, buf)
    end
  end
  return #names > 0 and names or nil
end

--- The cells of one case, in field order, or nil if the case does not qualify.
local function case_cells(elem, fields, index, buf, config)
  local value = code_children(elem)[1]
  if not value or value:type() ~= "literal_value" then
    return nil
  end
  local items = code_children(value)
  if #items == 0 then
    return nil
  end
  local keyed = items[1]:type() == "keyed_element"
  local cells = {}
  for i, item in ipairs(items) do
    if (item:type() == "keyed_element") ~= keyed then
      return nil
    end
    local key, val
    if keyed then
      local parts = code_children(item)
      key, val = parts[1] and text(parts[1], buf), parts[2]
    else
      key, val = fields[i], item
    end
    if not (key and val and index[key]) or cells[index[key]] then
      return nil
    end
    if val:type() == "literal_element" then
      val = code_children(val)[1] or val
    end
    cells[index[key]] = lambda.sugar_chunks(val, buf, config, config.tables.text_hl)
  end
  if not keyed and #items ~= #fields then
    return nil
  end
  for i = 1, #fields do
    cells[i] = cells[i] or {}
  end
  return cells
end

--- Narrowest window that shows `buf`, or nil if none does.
local function text_width(buf)
  local width
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local info = vim.fn.getwininfo(win)[1]
    local w = info.width - info.textoff
    width = width and math.min(width, w) or w
  end
  return width
end

local function try_table(decl, buf, config)
  local sr, _, er = decl:range()
  local name = code_children(decl:field("left")[1])
  local lit = code_children(decl:field("right")[1])
  if #name ~= 1 or name[1]:type() ~= "identifier" or #lit ~= 1 then
    return nil
  end
  lit = lit[1]
  local struct = lit:field("type")[1]:field("element")[1]
  local body = lit:field("body")[1]
  local fields = struct and field_names(struct, buf)
  if not (fields and body) then
    return nil
  end
  -- Nothing else on the first or last line, and no comment that the view would drop.
  if vim.trim(line(buf, sr)) ~= text(decl, buf):match("^[^\n]*") or vim.trim(line(buf, er)) ~= "}" then
    return nil
  end
  if get_comment_query():iter_captures(decl, buf, sr, er + 1)() then
    return nil
  end

  local index = {}
  for i, f in ipairs(fields) do
    index[f] = i
  end
  local elems = code_children(body)
  local body_sr = body:start()
  if #elems == 0 or body_sr == er then
    return nil
  end
  local rows = {}
  for i, elem in ipairs(elems) do
    local esr, _, eer = elem:range()
    -- one case per line, on consecutive lines right after `}{`
    if esr ~= eer or esr ~= body_sr + i or vim.trim(line(buf, esr)):gsub(",$", "") ~= text(elem, buf) then
      return nil
    end
    rows[i] = case_cells(elem, fields, index, buf, config)
    if not rows[i] then
      return nil
    end
  end
  if body_sr + #elems + 1 ~= er then
    return nil
  end

  local t = config.tables
  local header = {}
  for c, f in ipairs(fields) do
    header[c] = hl.plain(f, t.header_hl)
  end
  local widths = {}
  for c in ipairs(fields) do
    widths[c] = hl.width(header[c])
    for _, r in ipairs(rows) do
      widths[c] = math.max(widths[c], hl.width(r[c]))
    end
  end
  local indent, inner = view.indent_of(buf, sr), view.indent_of(buf, body_sr + 1)
  local widest = 0
  -- one virtual line: cells padded to their column width, empty cells at the end dropped
  local function format(cells)
    local last = #cells
    while last > 0 and #cells[last] == 0 do
      last = last - 1
    end
    local chunks = { { inner } }
    for c = 1, last do
      vim.list_extend(chunks, cells[c])
      if c < last then
        chunks[#chunks + 1] = { string.rep(" ", widths[c] - hl.width(cells[c]) + 2) }
      end
    end
    widest = math.max(widest, hl.width(chunks))
    return chunks
  end

  local lines = {
    hl.concat(
      { { indent } },
      hl.node(buf, name[1], t.text_hl),
      hl.plain(" := ", t.text_hl),
      hl.plain(t.keyword, t.keyword_hl),
      hl.plain(" {", t.text_hl)
    ),
    format(header),
  }
  for _, r in ipairs(rows) do
    lines[#lines + 1] = format(r)
  end
  lines[#lines + 1] = hl.concat({ { view.indent_of(buf, er) } }, hl.plain("}", t.text_hl))

  local width = text_width(buf)
  if width and widest > width then
    return nil
  end
  return { sr = sr, er = er, lines = lines }
end

---@return go_sugar.View[]
function M.views(buf, root, config)
  local views = {}
  local rs, _, re = root:range()
  for _, decl in get_query():iter_captures(root, buf, rs, re + 1) do
    local v = try_table(decl, buf, config)
    if v then
      views[#views + 1] = v
    end
  end
  return views
end

return M

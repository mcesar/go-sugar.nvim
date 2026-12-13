-- Virtual text with the source's syntax colors: lists of { text, hl } chunks.
local M = {}

local cache = {} ---@type table<string, table<integer, string>>

--- Call once per render: the highlight of each row is read again after edits.
function M.reset()
  cache = {}
end

--- Tree-sitter highlight group of each byte of `row` (1-based keys).
local function row_groups(buf, row)
  local key = buf .. ":" .. row
  if cache[key] then
    return cache[key]
  end
  local groups, prios = {}, {}
  cache[key] = groups
  local ok, parser = pcall(vim.treesitter.get_parser, buf, "go")
  local query = ok and parser and vim.treesitter.query.get("go", "highlights")
  local tree = query and parser:trees()[1]
  if not tree then
    return groups
  end
  local len = #vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
  for id, node, metadata in query:iter_captures(tree:root(), buf, row, row + 1) do
    local name = query.captures[id]
    if name:sub(1, 1) ~= "_" and name ~= "spell" and name ~= "nospell" and name ~= "conceal" then
      local sr, sc, er, ec = node:range()
      local prio = tonumber(metadata.priority or (metadata[id] and metadata[id].priority)) or 100
      for b = (sr < row and 0 or sc) + 1, (er > row and len or ec) do
        if prio >= (prios[b] or 0) then
          groups[b], prios[b] = "@" .. name .. ".go", prio
        end
      end
    end
  end
  return groups
end

--- Source text of `row` from byte `sc` to `ec` (exclusive), in its syntax colors.
--- Text with no syntax group gets `fallback`.
function M.range(buf, row, sc, ec, fallback)
  local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
  local groups = row_groups(buf, row)
  local chunks = {}
  for b = sc + 1, ec do
    local group = groups[b] or fallback
    local last = chunks[#chunks]
    if last and last[2] == group then
      last[1] = last[1] .. line:sub(b, b)
    else
      chunks[#chunks + 1] = { line:sub(b, b), group }
    end
  end
  return chunks
end

--- A one-line node in its syntax colors.
function M.node(buf, node, fallback)
  local sr, sc, _, ec = node:range()
  return M.range(buf, sr, sc, ec, fallback)
end

function M.plain(text, group)
  return { { text, group } }
end

--- All chunk lists in one, in order.
function M.concat(...)
  local out = {}
  for _, chunks in ipairs({ ... }) do
    vim.list_extend(out, chunks)
  end
  return out
end

function M.text(chunks)
  local parts = {}
  for i, c in ipairs(chunks) do
    parts[i] = c[1]
  end
  return table.concat(parts)
end

function M.width(chunks)
  return vim.fn.strdisplaywidth(M.text(chunks))
end

return M

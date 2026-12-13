-- Headless tests. Run from anywhere:
--   nvim --headless --clean -u NONE -l ~/.config/nvim/local/go-sugar.nvim/tests/run.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)
vim.opt.rtp:append(vim.fn.stdpath("data") .. "/site") -- tree-sitter go parser
vim.o.columns, vim.o.lines = 100, 40
vim.o.swapfile = false

local sugar = require("go-sugar")
sugar.setup({})

local T = "        " -- one tab at tabstop 8
local failures, passed = {}, 0

local function screen()
  vim.cmd("redraw!")
  local rows = {}
  for r = 1, vim.o.lines - 2 do
    local cells = {}
    for c = 1, vim.o.columns do
      cells[#cells + 1] = vim.fn.screenstring(r, c)
    end
    local line = table.concat(cells):gsub("%s+$", "")
    if line == "~" then
      break
    end
    rows[#rows + 1] = line
  end
  return rows
end

local function open(lines, cursor_row)
  vim.cmd("enew!")
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = "go"
  vim.api.nvim_win_set_cursor(0, { cursor_row or 1, 0 })
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
  return buf
end

local function move(row)
  vim.api.nvim_win_set_cursor(0, { row, 0 })
  vim.api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
end

local function eq(expected, actual, what)
  if not vim.deep_equal(expected, actual) then
    error(("%s\nexpected: %s\nactual:   %s"):format(what or "mismatch", vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function test(name, fn)
  vim.v.errmsg = ""
  local ok, err = xpcall(fn, debug.traceback)
  if ok and vim.v.errmsg ~= "" then
    ok, err = false, "v:errmsg: " .. vim.v.errmsg
  end
  if ok then
    passed = passed + 1
    print("ok   " .. name)
  else
    failures[#failures + 1] = name
    print("FAIL " .. name .. "\n" .. err)
  end
end

local function go(body)
  local lines = { "package main", "", "func main() {" }
  vim.list_extend(lines, body)
  lines[#lines + 1] = "}"
  return lines
end

local example = go({
  "\t_x0 := []int{1, 2, 3}",
  "\t_x1 := lo.Filter(_x0, pred)",
  "\todds := slices.Collect(slices.Values(_x1))",
  "\tfmt.Println(odds)",
})

test("lambda: short form, cursor line skipped", function()
  open(go({
    "\tadd := func(x, y int) int { return x + y }",
    "\tmul := func(x, y int) int { return x * y }",
  }), 5)
  eq({
    "package main", "", "func main() {",
    T .. "add := (x, y) => x + y",
    T .. "mul := func(x, y int) int { return x * y }",
    "}",
  }, screen())
end)

test("pipeline: the example", function()
  open(example, 1)
  eq({
    "package main", "", "func main() {",
    T .. "[]int{1, 2, 3}",
    T .. "|> lo.Filter(pred)",
    T .. "|> slices.Collect(...)",
    T .. "|> odds",
    T .. "fmt.Println(odds)",
    "}",
  }, screen())
end)

test("pipeline: chain can end by naming the last temp", function()
  open({
    "package main",
    "func main() {",
    "  even := func(x int) bool { return x % 2 == 0 }",
    "  _x0 := []int {1,2,3}",
    "  _x1 := lo.Filter(_x0, even)",
    "  evens := _x1",
    "}",
  }, 1)
  eq({
    "package main", "func main() {",
    "  even := (x) => x % 2 == 0",
    "  []int {1,2,3}",
    "  |> lo.Filter(even)",
    "  |> evens",
    "}",
  }, screen())
end)

test("pipeline: lambdas inside steps use the short form", function()
  open(go({
    "\t_x0 := []int{1, 2, 3}",
    "\t_x1 := lo.Filter(_x0, func(v int) bool { return v%2 == 1 })",
    "\tout := lo.Map(_x1, func(v int, _ int) string { return fmt.Sprint(v) })",
    "\tuse(out)",
  }), 1)
  eq({
    "package main", "", "func main() {",
    T .. "[]int{1, 2, 3}",
    T .. "|> lo.Filter((v) => v%2 == 1)",
    T .. "|> lo.Map((v, _) => fmt.Sprint(v))",
    T .. "|> out",
    T .. "use(out)",
    "}",
  }, screen())
end)

test("pipeline: cursor in chain shows the original code, leaving restores", function()
  open(example, 5)
  eq(vim.tbl_map(function(l)
    return (l:gsub("\t", T))
  end, example), screen(), "cursor on _x1 line")
  move(7) -- fmt.Println line, outside the chain
  eq(T .. "|> odds", screen()[7], "after leaving the chain")
  move(4) -- first line of the chain
  eq(T .. "_x0 := []int{1, 2, 3}", screen()[4], "cursor on the head line")
end)

test("pipeline: chain broken by another use stays as code", function()
  local lines = go({
    "\t_x0 := []int{1, 2, 3}",
    "\t_x1 := lo.Filter(_x0, pred)",
    "\todds := slices.Collect(slices.Values(_x1))",
    "\tfmt.Println(len(_x0), odds)",
  })
  open(lines, 1)
  local rows = screen()
  eq(#lines, #rows, "no hidden or added lines")
  eq(T .. "_x0 := []int{1, 2, 3}", rows[4])
  eq(0, #vim.tbl_filter(function(r) return r:find("|>", 1, true) ~= nil end, rows), "no pipeline lines")
end)

test("pipeline: ambiguous shapes are skipped", function()
  local cases = {
    { "\t_x0 := a()", "\t_x1 := f(_x0)", "\tuse(_x1)" }, -- no normal name at the end
    { "\t_x0 := a()", "\tout := f(b, _x0)", "\tuse(out)" }, -- not the first argument
    { "\t_x0 := a()", "\tout := _x0.Map(f)", "\tuse(out)" }, -- method receiver
    { "\t_x0 := a()", "\tout, err := f(_x0)", "\tuse(out, err)" }, -- two names
    { "\t_x0 := a()", "\tout := f(_x0) // note", "\tuse(out)" }, -- comment on the line
    { "\t_x0 := a()", "", "\tout := f(_x0)", "\tuse(out)" }, -- not consecutive
    { "\t_x0 := a()", "\tout := f(_x0, func() int {", "\t\treturn 1", "\t})", "\tuse(out)" }, -- multi-line
    { "\t_x0 := a()", "\tout := f(_x0, func() int { return len(_x0) })", "\tuse(out)" }, -- used twice
    { "\t_xa := a()", "\tout := f(_xa)", "\tuse(out)" }, -- not prefix + digits
  }
  for i, body in ipairs(cases) do
    local lines = go(body)
    open(lines, 1)
    local rows = screen()
    eq(#lines, #rows, "case " .. i .. ": line count")
    eq(0, #vim.tbl_filter(function(r) return r:find("|>", 1, true) ~= nil end, rows), "case " .. i .. ": no pipeline")
  end
end)

test("pipeline: back-to-back chains, nested block, custom prefix", function()
  open(go({
    "\t_x0 := a()",
    "\tfirst := f(_x0)",
    "\t_x1 := b()",
    "\tsecond := g(_x1, 2)",
    "\tif ok {",
    "\t\t_x2 := c()",
    "\t\tthird := h(_x2)",
    "\t}",
  }), 1)
  eq({
    "package main", "", "func main() {",
    T .. "a()", T .. "|> f()", T .. "|> first",
    T .. "b()", T .. "|> g(2)", T .. "|> second",
    T .. "if ok {",
    T .. T .. "c()", T .. T .. "|> h()", T .. T .. "|> third",
    T .. "}",
    "}",
  }, screen())

  -- a nested block that reuses the name hides the outer chain
  open(go({ "\t_x0 := a()", "\tfirst := f(_x0)", "\tif ok {", "\t\t_x0 := c()", "\t\tthird := h(_x0)", "\t}" }), 1)
  eq({
    "package main", "", "func main() {",
    T .. "_x0 := a()", T .. "first := f(_x0)",
    T .. "if ok {", T .. T .. "c()", T .. T .. "|> h()", T .. T .. "|> third", T .. "}",
    "}",
  }, screen(), "shadowed temp")

  sugar.setup({ pipeline = { prefix = "tmp_" } })
  open(go({ "\ttmp_1 := a()", "\tout := f(tmp_1)", "\t_x0 := b()", "\tother := g(_x0)" }), 1)
  local rows = screen()
  sugar.setup({ pipeline = { prefix = "_x" } })
  eq({
    "package main", "", "func main() {",
    T .. "a()", T .. "|> f()", T .. "|> out",
    T .. "_x0 := b()", T .. "other := g(_x0)",
    "}",
  }, rows)
end)

test("toggle hides and restores both features", function()
  local lines = go({
    "\tadd := func(x, y int) int { return x + y }",
    "\t_x0 := []int{1, 2, 3}",
    "\todds := lo.Filter(_x0, pred)",
  })
  open(lines, 1)
  local on = screen()
  eq(T .. "add := (x, y) => x + y", on[4])
  eq(T .. "|> odds", on[7])
  eq(false, sugar.toggle())
  eq(vim.tbl_map(function(l)
    return (l:gsub("\t", T))
  end, lines), screen(), "toggled off")
  eq(true, sugar.toggle())
  eq(on, screen(), "toggled on")
end)

test("edits re-render without errors", function()
  local buf = open(example, 1)
  vim.api.nvim_buf_set_lines(buf, 4, 5, false, { "\t_x1 := lo.Filter(_x0, pred, _x0)" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
  eq(#example, #screen(), "broken chain shows as code")
  vim.api.nvim_buf_set_lines(buf, 4, 5, false, { "\t_x1 := lo.Filter(_x0, pred)" })
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
  eq(T .. "|> odds", screen()[7])
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "package main", "func (" }) -- broken syntax
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
  screen()
end)

local cases = go({
  "\ttests := []struct {",
  "\t\tname string",
  "\t\tin, want []int",
  "\t}{",
  '\t\t{name: "empty", in: nil, want: nil},',
  '\t\t{"odds", []int{1, 2, 3}, []int{1, 3}},',
  '\t\t{name: "filter", in: []int{4, 5}, want: lo.Filter(x, func(v int, _ int) bool { return v > 4 })},',
  '\t\t{name: "ação", want: []int{}},',
  "\t}",
  "\t_ = tests",
})
local cases_view = {
  "package main",
  "",
  "func main() {",
  T .. "tests := table {",
  T .. T .. "name      in              want",
  T .. T .. '"empty"   nil             nil',
  T .. T .. '"odds"    []int{1, 2, 3}  []int{1, 3}',
  T .. T .. '"filter"  []int{4, 5}     lo.Filter(x, (v, _) => v > 4)',
  T .. T .. '"ação"                    []int{}',
  T .. "}",
  T .. "_ = tests",
  "}",
}

-- The long case wraps when shown as code, so check for the struct type instead of counting lines.
local function shows_code(what)
  if not vim.tbl_contains(screen(), T .. "tests := []struct {") then
    error(what .. ": expected the original code", 2)
  end
end

test("tables: cases show as an aligned table", function()
  open(cases, 1)
  eq(cases_view, screen())
  sugar.toggle()
  shows_code("toggled off")
  sugar.toggle()
  eq(cases_view, screen(), "toggled on")
end)

test("tables: cursor in the table shows the original code", function()
  open(cases, 9)
  shows_code("cursor on a case")
  move(5)
  shows_code("cursor on the struct type")
  move(1)
  eq(cases_view, screen(), "cursor left")
  move(13)
  eq(cases_view, screen(), "cursor below")
end)

test("tables: ambiguous shapes are skipped", function()
  local function table_of(header, body)
    local lines = { "\ttests := []struct {" }
    vim.list_extend(lines, header or { "\t\tname string", "\t\tn    int" })
    lines[#lines + 1] = "\t}{"
    vim.list_extend(lines, body or { '\t\t{"a", 1},', '\t\t{"b", 2},' })
    vim.list_extend(lines, { "\t}", "\t_ = tests" })
    return go(lines)
  end
  local shapes = {
    ["comment in the type"] = table_of({ "\t\tname string // label", "\t\tn    int" }),
    ["comment between cases"] = table_of(nil, { '\t\t{"a", 1},', "\t\t// next", '\t\t{"b", 2},' }),
    ["embedded field"] = table_of({ "\t\tname string", "\t\ttesting.TB" }),
    ["multi-line case"] = table_of(nil, { '\t\t{"a",', "\t\t\t1},", '\t\t{"b", 2},' }),
    ["two cases on a line"] = table_of(nil, { '\t\t{"a", 1}, {"b", 2},' }),
    ["blank line between cases"] = table_of(nil, { '\t\t{"a", 1},', "", '\t\t{"b", 2},' }),
    ["unknown key"] = table_of(nil, { '\t\t{name: "a", m: 1},' }),
    ["too few positional values"] = table_of(nil, { '\t\t{"a"},' }),
    ["trailing comment"] = (function()
      local l = table_of()
      l[#l - 2] = "\t} // cases"
      return l
    end)(),
    ["named case type"] = go({ "\ttests := []tc{", '\t\t{"a", 1},', "\t}", "\t_ = tests" }),
    ["wider than the window"] = table_of(nil, { '\t\t{"' .. string.rep("a", 120) .. '", 1},' }),
  }
  open(table_of(), 1)
  eq(T .. "tests := table {", screen()[4], "the base shape renders")
  for name, lines in pairs(shapes) do
    open(lines, 1)
    for _, row in ipairs(screen()) do
      if row:find(":= table", 1, true) then
        error(name .. ": rendered as a table")
      end
    end
  end
end)

test("tables: next to a pipeline, custom keyword", function()
  sugar.setup({ tables = { keyword = "cases" } })
  local lines = go({
    "\t_x0 := []int{1, 2, 3}",
    "\todds := _x0",
    "\ttests := []struct {",
    "\t\tn int",
    "\t}{",
    "\t\t{1},",
    "\t}",
    "\t_ = tests",
  })
  open(lines, 1)
  eq({
    "package main",
    "",
    "func main() {",
    T .. "[]int{1, 2, 3}",
    T .. "|> odds",
    T .. "tests := cases {",
    T .. T .. "n",
    T .. T .. "1",
    T .. "}",
    T .. "_ = tests",
    "}",
  }, screen())
  sugar.setup({ tables = { keyword = "table" } })
end)

test("views keep the syntax colors of the code", function()
  local buf = open(go({
    "\t_x0 := []int{1, 2, 3}",
    '\t_x1 := lo.Filter(_x0, func(v string, _ int) bool { return v > "a" })',
    "\todds := _x1",
    '\tf := func(x int) string { return "b" }',
    "\ttests := []struct {",
    "\t\tname string",
    "\t}{",
    '\t\t{"c"},',
    "\t}",
  }), 1)
  local groups = {} -- text -> highlight groups it is drawn with
  local function add(chunks)
    for _, c in ipairs(chunks) do
      groups[c[1]] = groups[c[1]] or {}
      groups[c[1]][c[2] or "none"] = true
    end
  end
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
    for _, l in ipairs(m[4].virt_lines or {}) do
      add(l)
    end
    add(m[4].virt_text or {})
  end
  local function has(text, group)
    if not (groups[text] and groups[text][group]) then
      error(("%s is not drawn with %s: %s"):format(text, group, vim.inspect(groups[text])), 2)
    end
  end
  has('"a"', "@string.go") -- lambda inside a pipeline step
  has('"b"', "@string.go") -- inline lambda
  has('"c"', "@string.go") -- table cell
  has("1", "@number.go") -- pipeline head
  has("Filter", "@function.method.call.go")
  has("v", "@variable.parameter.go")
  has("=>", "Special")
  has("|> ", "Special")
  has("table", "@keyword.go")
  has("name", "Special")
end)

test("operators and Visual mode show the original code", function()
  -- Keys are only read by a running nvim, so this test drives a child one.
  local ch = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "--clean", "-u", "NONE" }, { rpc = true })
  local function lua(code, ...)
    return vim.rpcrequest(ch, "nvim_exec_lua", code, { ... })
  end
  local function keys(k)
    vim.rpcrequest(ch, "nvim_input", k)
    vim.wait(20)
  end
  local function rows()
    return lua([[
      local out = {}
      for r = 4, 7 do
        local cells = {}
        for c = 1, 40 do
          cells[#cells + 1] = vim.fn.screenstring(r, c)
        end
        out[#out + 1] = (table.concat(cells):gsub("%s+$", ""))
      end
      return out
    ]])
  end
  lua([[
    local root, site, lines = ...
    vim.opt.rtp:prepend(root)
    vim.opt.rtp:append(site)
    vim.o.columns, vim.o.lines = 60, 14
    require("go-sugar").setup({})
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.bo.filetype = "go"
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    vim.cmd("redraw")
  ]], root, vim.fn.stdpath("data") .. "/site", go({
    "\tprintln(3)",
    "\t_x0 := []int{1, 2, 3}",
    "\t_x1 := lo.Filter(_x0, pred)",
    "\todds := _x1",
  }))
  local sugared = { T .. "println(3)", T .. "[]int{1, 2, 3}", T .. "|> lo.Filter(pred)", T .. "|> odds" }
  local code = { T .. "println(3)", T .. "_x0 := []int{1, 2, 3}", T .. "_x1 := lo.Filter(_x0, pred)", T .. "odds := _x1" }
  local ok, err = pcall(function()
    eq(sugared, rows(), "normal mode")
    keys("d")
    eq("no", vim.rpcrequest(ch, "nvim_get_mode").mode, "operator pending")
    eq(code, rows(), "operator pending")
    keys("<Esc>")
    eq(sugared, rows(), "after the operator")
    keys("V")
    eq(code, rows(), "Visual mode")
    keys("<Esc>")
    eq(sugared, rows(), "after Visual mode")
    eq("", lua("return vim.v.errmsg"), "child errors")
  end)
  vim.fn.jobstop(ch)
  if not ok then
    error(err, 0)
  end
end)

print(("\n%d passed, %d failed"):format(passed, #failures))
vim.cmd(#failures == 0 and "qa!" or "cquit 1")

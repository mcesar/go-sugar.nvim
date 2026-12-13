# go-sugar.nvim

Display-only syntax sugar for Go in Neovim. The buffer text never changes:
the plugin draws a shorter view on top of the code with extmarks.

![go-sugar.nvim demo](assets/go-sugar.gif)

## Features

### Short lambdas

A one-line func literal whose body is a single `return` shows as an arrow
function:

```go
add := func(x, y int) int { return x + y }
```

shows as

```
add := (x, y) => x + y
```

### Pipelines

A run of consecutive statements that pass temporaries (`_x0`, `_x1`, ...) from
one call to the next:

```go
_x0 := []int{1, 2, 3}
_x1 := lo.Filter(_x0, func(v int, _ int) bool { return v%2 == 1 })
_x2 := lo.Map(_x1, func(v int, _ int) int { return v * v })
oddSquares := _x2
```

shows as

```
[]int{1, 2, 3}
|> lo.Filter((v, _) => v%2 == 1)
|> lo.Map((v, _) => v * v)
|> oddSquares
```

The original lines are hidden with `conceal_lines` and the pipeline is drawn
with `virt_lines`, at the same indentation.

A chain qualifies only when all of these are true:

- Each statement is `name := expr`, alone on one line, with no comment.
- The statements are on consecutive lines in the same block.
- Each temporary (the prefix followed by digits) is used exactly once after its
  declaration, as the first argument of the next call. When the temporary is
  nested inside that first argument, the argument shows as `...`.
- The chain ends with a normal name: `odds := f(_x1)`, or `odds := _x1`.

Anything else, such as a temporary used twice, a temporary reused in a nested
block, or a method call on a temporary, stays as plain code.

### Tables

The cases of a table-driven test show as a table, with the field names as a
header:

```go
tests := []struct {
	name string
	in   []int
	want []int
}{
	{name: "empty", in: nil, want: nil},
	{"odds", []int{1, 2, 3}, []int{1, 3}},
	{name: "evens", in: []int{2, 4}},
}
```

shows as

```
tests := table {
	name     in              want
	"empty"  nil             nil
	"odds"   []int{1, 2, 3}  []int{1, 3}
	"evens"  []int{2, 4}
}
```

A table qualifies only when all of these are true:

- It is `name := []struct{...}{...}`, with the struct type written in place.
- The struct has no embedded fields.
- Each case is on its own line, right after the one before, with no blank
  line between them.
- Each case is keyed (`name: "a"`) or positional (`"a"`), with known keys. A
  key that is not set shows as an empty cell.
- There are no comments in the statement, and nothing else on its first or
  last line.
- The table fits in the window.

### Cursor

The line under the cursor always shows the real code. When the cursor is on
any line of a pipeline or a table, all of it shows the real code.

Operators and Visual mode act on real lines, hidden ones included. So while an
operator waits for its motion (after `d`, `y`, `c`, ...) and while Visual mode
is on, the whole buffer shows the real code. You always see the lines that
`dj` or `Vj` will reach.

## Requirements

- Neovim 0.11 or later (for `conceal_lines`). Tested with 0.13.
- The tree-sitter `go` parser.

## Installation

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "mcesar/go-sugar.nvim",
  ft = "go",
  opts = {},
  keys = {
    {
      "<leader>uL",
      function()
        require("go-sugar").toggle()
      end,
      ft = "go",
      desc = "Toggle Go Sugar Display",
    },
  },
}
```

## Configuration

Defaults:

```lua
require("go-sugar").setup({
  arrow = "=>",       -- arrow in short lambdas
  hl = "Special",     -- highlight of the arrow
  pipeline = {
    prefix = "_x",    -- temporaries are this prefix followed by digits
    op = "|>",        -- pipe operator
    op_hl = "Special",
    text_hl = "Normal", -- text with no syntax group
  },
  tables = {
    keyword = "table", -- word shown in place of the struct type
    keyword_hl = "@keyword.go",
    header_hl = "Special",
    text_hl = "Normal", -- text with no syntax group
  },
})
```

Code in the views keeps its tree-sitter syntax colors. Only the parts the
plugin adds (`=>`, `|>`, the table keyword and header) use the groups above.

The plugin sets `conceallevel` to 2 in windows that show a Go buffer, if it is
lower.

## API

- `require("go-sugar").toggle()`: turns all features on or off in all
  attached buffers. Returns the new state.
- `require("go-sugar").render(buf)`: draws a buffer again.

## Tests

The tests run headless and read the drawn screen. They need the `go` parser
in `stdpath("data") .. "/site"`, where nvim-treesitter installs it:

```sh
nvim --headless --clean -u NONE -l tests/run.lua
```

## Related

- [Go Arrow Functions](https://plugins.jetbrains.com/plugin/27297-go-arrow-functions)
  shows Go func literals as arrow functions in JetBrains IDEs. go-sugar.nvim
  brings a similar view to Neovim and adds the pipeline view.

## License

[MIT](LICENSE)

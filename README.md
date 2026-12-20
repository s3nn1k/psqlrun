# psqlrun

Neovim plugin: run SQL files and visual selections through `psql` into a
reusable bottom split.

- `require("psqlrun").run_file()` runs the current buffer as a file: the buffer
  must be a named file, and a modified buffer is saved first.
- `require("psqlrun").run_selection()` runs the visual selection; the buffer
  need not be a file.
- Telescope picker over pg services on every run: capture the query first, pick
  the connection, run psql; the choice is not cached.
- psql reads the picked service through `PGSERVICEFILE` set to the expanded
  `pg_service_path`; the rest of the environment is inherited and `pgpass` is
  left to libpq.
- Result buffer `psqlrun://result` shows service, source, timing, status; stderr
  and non-zero exits render as errors; a query killed by `timeout_ms` renders as
  `error (timeout)`; output is capped by `max_lines`; `q` closes the window and
  the next run reuses it. The buffer is read-only; `<C-s>` saves it to a file -
  next to the query file by default (`<query>.<service>.result.txt`),
  timestamped under `stdpath("data")/psqlrun` for selections; the path is
  editable in the prompt.

## Requirements

- Neovim >= 0.10

## Dependencies

- `psql` - query execution
- nvim-telescope/telescope.nvim - service picker
- plenary.nvim - tests only

## Setup

All `setup()` keys are optional:

- `pg_service_path` - `os.getenv("PGSERVICEFILE") or "~/.pg_service.conf"`
- `max_lines` - `2000`
- `timeout_ms` - `300000`; a query running longer is killed and the result shows
  `error (timeout)`; `<= 0` disables the kill timer
- `result_keymaps` - `{ close = "q", save = "<C-s>" }`; each field is a
  buffer-local key lhs string, or `false` to not create the map

## Installation

With `vim.pack`:

```lua
vim.pack.add({ "https://github.com/s3nn1k/psqlrun" })
require("psqlrun").setup()
```

With lazy.nvim:

```lua
{
	"s3nn1k/psqlrun",
	version = "*",
	ft = { "sql" },
	dependencies = { "nvim-telescope/telescope.nvim" },
}
```

## Keymaps

psqlrun creates no default keymaps. Example mappings:

```lua
vim.keymap.set("n", "<leader>X", function()
	require("psqlrun").run_file()
end, { desc = "psqlrun: run file" })
vim.keymap.set("x", "<leader>x", function()
	require("psqlrun").run_selection()
end, { desc = "psqlrun: run selection" })
```

## Events

Every run emits two `User` events: `PsqlrunRunStart` right after the service
is picked and `PsqlrunRunDone` when the run finishes - after the result is
rendered, or as soon as it fails. `vim.g.psqlrun_last_status` carries the done
status ("ok" or "error").

## Gates

- `make fmt` / `make lint` - stylua over `lua/` and `tests/`
- `make test` - plenary busted headless
- `make smoke` - headless `require("psqlrun")` check

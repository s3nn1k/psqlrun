local ini = require("psqlrun.ini")
local result = require("psqlrun.result")

local M = {}

local defaults = {
	pg_service_path = os.getenv("PGSERVICEFILE") or "~/.pg_service.conf",
	max_lines = 2000,
	timeout_ms = 300000,
	result_keymaps = result.default_keymaps,
}

local config = vim.deepcopy(defaults)
local running = false

local known_setup_keys = {}
for key, value in pairs(defaults) do
	known_setup_keys[key] = type(value)
end

local result_keymap_fields = { "close", "save" }

local function valid_keymap_lhs(value)
	return (type(value) == "string" and value ~= "") or value == false
end

local function notify_error(message)
	vim.notify("psqlrun: " .. message, vim.log.levels.ERROR)
end

local function fail_with_error(message)
	running = false
	vim.g.psqlrun_last_status = "error"
	vim.api.nvim_exec_autocmds("User", { pattern = "PsqlrunRunDone", modeline = false })
	notify_error(message)
end

local function expand_path(path)
	return vim.fs.normalize(vim.fn.expand(path))
end

function M.setup(opts)
	for key, value in pairs(opts or {}) do
		local expected_type = known_setup_keys[key]
		if expected_type then
			vim.validate(key, value, expected_type)
		else
			vim.notify_once("psqlrun: unknown setup key: " .. tostring(key), vim.log.levels.WARN)
		end
	end
	local keymaps = (opts or {}).result_keymaps
	if keymaps ~= nil then
		for _, field in ipairs(result_keymap_fields) do
			if keymaps[field] ~= nil then
				vim.validate("result_keymaps." .. field, keymaps[field], valid_keymap_lhs)
			end
		end
	end
	config = vim.tbl_deep_extend("force", defaults, opts or {})
end

local function service_names(pg_service)
	local names = vim.tbl_keys(pg_service or {})
	table.sort(names)
	return names
end

local function open_picker(names, handler)
	local finished = false
	local function finish(service)
		if finished then
			return
		end
		finished = true
		handler(service)
	end

	local ok, picker_err = pcall(function()
		local pickers = require("telescope.pickers")
		local actions = require("telescope.actions")
		local action_state = require("telescope.actions.state")
		local finders = require("telescope.finders")
		local conf = require("telescope.config").values

		pickers
			.new({}, {
				prompt_title = "SQL service",
				finder = finders.new_table({ results = names }),
				sorter = conf.generic_sorter({}),
				attach_mappings = function(prompt_bufnr, map)
					local function cancel()
						actions.close(prompt_bufnr)
						finish(nil)
						return true
					end
					for _, key in ipairs({ "<C-c>", "<esc>" }) do
						map("i", key, cancel)
						map("n", key, cancel)
					end
					map("n", "q", cancel)
					actions.select_default:replace(function()
						local entry = action_state.get_selected_entry()
						finish(entry and entry.value or nil)
						actions.close(prompt_bufnr)
					end)
					vim.api.nvim_create_autocmd("BufWipeout", {
						buffer = prompt_bufnr,
						callback = function()
							finish(nil)
						end,
					})
					return true
				end,
			})
			:find()
	end)
	if not ok then
		notify_error("service picker needs telescope.nvim: " .. tostring(picker_err))
		finish(nil)
	end
end

function M.pick_service(on_selected)
	local handler = on_selected or function() end
	local read_ok, pg_service = pcall(ini.read_pg_service, config.pg_service_path)
	if not read_ok then
		notify_error("cannot read pg_service: " .. tostring(pg_service))
		handler(nil)
		return
	end
	local names = service_names(pg_service)
	if #names == 0 then
		vim.notify("psqlrun: no pg services found", vim.log.levels.WARN)
		handler(nil)
		return
	end
	open_picker(names, handler)
end

local function visual_type()
	local mode = vim.fn.mode()
	if mode:find("^[VS]") then
		return "V"
	end
	if mode:find("^[\22\19]") then
		return "\22"
	end
	return "v"
end

local function visual_selection()
	local lines = vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = visual_type() })
	if not lines or #lines == 0 then
		return nil
	end
	return vim.trim(table.concat(lines, "\n"))
end

local function visual_mode_active()
	return vim.fn.mode():find("^[vV\22sS\19]") ~= nil
end

local function file_target()
	local path = expand_path(vim.api.nvim_buf_get_name(0))
	if path == "" or vim.fn.filereadable(path) ~= 1 then
		vim.notify("psqlrun: current buffer is not a file", vim.log.levels.WARN)
		return nil
	end
	if vim.bo.modified then
		local saved, save_err = pcall(vim.cmd.update)
		if not saved then
			notify_error("cannot save buffer: " .. tostring(save_err))
			return nil
		end
	end
	return { path = path, source = path }
end

local function selection_target()
	if not visual_mode_active() then
		vim.notify("psqlrun: visual selection is required", vim.log.levels.WARN)
		return nil
	end
	local text = visual_selection()
	if not text or text == "" then
		vim.notify("psqlrun: empty visual selection", vim.log.levels.WARN)
		return nil
	end
	return { text = text, source = "(selection)" }
end

local function psql_args(service, target, columns)
	local args = {
		"psql",
		"-X",
		"-w",
		"-v",
		"ON_ERROR_STOP=1",
		"-P",
		"pager=off",
		"-P",
		"columns=" .. tostring(columns),
		"service=" .. service,
	}
	if target.path then
		vim.list_extend(args, { "-f", target.path })
	else
		vim.list_extend(args, { "-c", target.text })
	end
	return args
end

local function execute(service, target)
	local win = result.open(config.result_keymaps)
	local columns = vim.api.nvim_win_get_width(win)
	result.show_running(service, target.source, config.result_keymaps)
	local started_at = vim.uv.hrtime()
	local timeout_timer = nil
	local timeout_hit = false
	local ok, spawn_or_err = pcall(
		vim.system,
		psql_args(service, target, columns),
		{ text = true, env = { PGSERVICEFILE = expand_path(config.pg_service_path) } },
		function(done)
			if timeout_timer ~= nil and not timeout_hit then
				timeout_timer:close()
			end
			running = false
			vim.schedule(function()
				result.show({
					service = service,
					source = target.source,
					elapsed_seconds = (vim.uv.hrtime() - started_at) / 1e9,
					code = done.code,
					stdout = done.stdout,
					stderr = done.stderr,
					timeout = timeout_hit or nil,
					max_lines = config.max_lines,
					result_keymaps = config.result_keymaps,
				})
				vim.g.psqlrun_last_status = done.code == 0 and "ok" or "error"
				vim.api.nvim_exec_autocmds("User", { pattern = "PsqlrunRunDone", modeline = false })
			end)
		end
	)
	if not ok then
		fail_with_error("cannot run psql: " .. tostring(spawn_or_err))
		return
	end
	if config.timeout_ms <= 0 then
		return
	end
	timeout_timer = vim.uv.new_timer()
	timeout_timer:start(config.timeout_ms, 0, function()
		timeout_hit = true
		timeout_timer:close()
		if running then
			spawn_or_err:kill(9)
		end
	end)
end

local function start_query(service, target)
	vim.api.nvim_exec_autocmds("User", { pattern = "PsqlrunRunStart", modeline = false })
	local pg_service = ini.read_pg_service(config.pg_service_path)
	if not pg_service or not pg_service[service] then
		fail_with_error("service " .. service .. " not found in pg_service")
		return
	end
	execute(service, target)
end

local function run_target(capture)
	if running then
		vim.notify("psqlrun: query already running", vim.log.levels.WARN)
		return
	end
	running = true
	local ok, target_or_err = pcall(capture)
	if not ok then
		running = false
		notify_error("cannot capture the query: " .. tostring(target_or_err))
		return
	end
	if not target_or_err then
		running = false
		return
	end
	local handler_called = false
	local picker_ok, picker_err = pcall(M.pick_service, function(chosen)
		handler_called = true
		if not chosen then
			running = false
			return
		end
		local started, start_err = pcall(start_query, chosen, target_or_err)
		if not started then
			fail_with_error("cannot start query: " .. tostring(start_err))
		end
	end)
	if not picker_ok then
		if not handler_called then
			running = false
		end
		notify_error("cannot open service picker: " .. tostring(picker_err))
	end
end

function M.run_file()
	run_target(file_target)
end

function M.run_selection()
	run_target(selection_target)
end

return M

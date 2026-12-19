local M = {}

local tables = require "khutulun.utils.tables"
local files = require "khutulun.utils.files"

local log_error = vim.log.levels.ERROR

local function get_filepath(filepath)
	return vim.fn.fnamemodify(filepath or vim.fn.expand "%", ":.")
end

local function find_buffer(filepath)
	local fullpath = vim.fn.fnamemodify(filepath, ":p")
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		if
			vim.api.nvim_buf_is_loaded(bufnr)
			and vim.api.nvim_buf_get_name(bufnr) == fullpath
		then
			return bufnr
		end
	end
end

local function update(filepath)
	local bufnr = find_buffer(filepath)
	if bufnr then
		vim.api.nvim_buf_call(bufnr, function()
			vim.cmd.update()
		end)
	end
end

local function edit(target)
	vim.cmd.edit { target, magic = { file = false } }
end

M.config = {
	create = edit,
	bdelete = function(bufnr)
		vim.cmd.bdelete(bufnr)
	end,
	move = function(_source, _target)
		error "'move' option is not configured"
	end,
	delete = function(target)
		os.remove(target)
	end,
	confirm_delete = true,
}

local function confirm(message, cb, needs_confirm)
	if needs_confirm then
		vim.api.nvim_echo({ { message } }, false, {})
		---@diagnostic disable-next-line: param-type-mismatch
		local choice = string.char(vim.fn.getchar())
		if choice == "y" then
			cb()
		end
	else
		cb()
	end
end

local function create_dir(target)
	if vim.fn.isdirectory(target) == 0 then
		local success, errormsg = pcall(vim.fn.mkdir, target, "p")
		if success then
			vim.notify(string.format("Created directory %q", target))
		else
			vim.notify("Could not create directory: " .. errormsg, log_error)
			return false
		end
	end
	return true
end

local function ensure_dir(target)
	local new_dir = vim.fn.fnamemodify(target, ":h")
	return create_dir(new_dir)
end

local function mv(source, target)
	source = vim.fn.fnamemodify(source, ":p")
	target = vim.fn.fnamemodify(target, ":p")
	if files.is_file(target) then
		vim.notify("Could not rename file: target already exists", log_error)
		return
	end
	M.config.move(source, target)
end

function M.move(source)
	source = get_filepath(source)
	if source == "" then
		return
	end
	update(source)
	local dirs
	if vim.fn.executable "fd" == 1 then
		local cmd = { "fd", "--type", "directory", "--strip-cwd-prefix" }
		dirs = vim.fn.systemlist(cmd)
		if vim.v.shell_error ~= 0 then
			error(table.concat(dirs, "\n"))
		end
		dirs = vim.tbl_map(function(dir)
			return (dir:gsub("/$", ""))
		end, dirs)
	elseif vim.fn.executable "find" == 1 then
		local cmd = { "find", "-type", "d" }
		dirs = vim.fn.systemlist(cmd)
		if vim.v.shell_error ~= 0 then
			error(table.concat(dirs, "\n"))
		end
		table.remove(dirs, 1)
		dirs = vim.tbl_map(function(dir)
			return dir:sub(3)
		end, dirs)
	else
		vim.notify("Move needs an executable fd or find command", log_error)
		return
	end

	local current_dir = vim.fn.fnamemodify(source, ":h")
	dirs = vim.tbl_filter(function(dir)
		return dir ~= current_dir
	end, dirs)
	if current_dir ~= "." then
		table.insert(dirs, 1, ".")
	end
	vim.ui.select(dirs, { prompt = "Move to" }, function(target)
		if target == nil then
			return
		end
		mv(source, vim.fs.joinpath(target, vim.fn.fnamemodify(source, ":t")))
	end)
end

local function file_op(opts)
	return function(source)
		source = get_filepath(source)
		if opts.source_required and source == "" then
			return
		end
		if opts.update then
			update(source)
		end
		local default
		if opts.full_name then
			default = source
		else
			local dirname = vim.fn.fnamemodify(source, ":h")
			default = dirname ~= "." and dirname .. "/" or ""
		end
		vim.ui.input({
			prompt = opts.prompt,
			default = default,
		}, function(target)
			if target == nil or target == "" then
				return
			end
			if
				vim.endswith(target, "/")
				or vim.endswith(target, "\\")
				or vim.fn.isdirectory(target) == 1
			then
				if opts.dir_action then
					return opts.dir_action(source, target)
				end
				target = vim.fs.joinpath(target, vim.fn.fnamemodify(source, ":t"))
			end
			if vim.fn.fnamemodify(target, ":p") == vim.fn.fnamemodify(source, ":p") then
				return
			end
			if not ensure_dir(target) then
				return
			end
			opts.action(source, target)
		end)
	end
end

M.rename = file_op {
	prompt = "rename",
	source_required = true,
	update = true,
	action = mv,
	full_name = true,
}

M.duplicate = file_op {
	prompt = "duplicate",
	source_required = true,
	update = true,
	action = function(source, target)
		local succ, errormsg = vim.uv.fs_copyfile(source, target, { excl = true })
		if succ then
			edit(target)
		else
			vim.notify("Could not duplicate file: " .. errormsg, log_error)
		end
	end,
}

M.create = file_op {
	prompt = "edit",
	update = true,
	action = function(_, target)
		M.config.create(target)
	end,
	dir_action = function(_, target)
		create_dir(target)
	end,
}

local function leave_visual_mode()
	-- https://github.com/neovim/neovim/issues/17735#issuecomment-1068525617
	local esc_key = vim.api.nvim_replace_termcodes("<Esc>", false, true, true)
	vim.api.nvim_feedkeys(esc_key, "nx", false)
end

M.create_from_selection = file_op {
	prompt = "create from selection",
	action = function(_, target)
		local prev_reg = vim.fn.getreg "z"
		leave_visual_mode()
		vim.cmd [['<,'>delete z]]
		edit(target)
		vim.cmd "0put z"
		vim.fn.setreg("z", prev_reg) -- restore register content
	end,
}

function M.delete(target)
	target = get_filepath(target)
	if target == "" then
		return
	end
	confirm(string.format("Delete %q (y/n)?", target), function()
		-- avoid deleting file if buffer has never been written to disk
		if vim.fn.filereadable(target) == 1 then
			local filename = vim.fn.fnamemodify(target, ":t")
			local directory = vim.fn.fnamemodify(target, ":p:h")
			local cwd = vim.fn.getcwd()
			M.config.delete(target)
			while directory ~= cwd and vim.fn.delete(directory, "d") == 0 do
				directory = vim.fn.fnamemodify(directory, ":h")
			end
			vim.notify(string.format("%q deleted.", filename))
		end
		local bufnr = find_buffer(target)
		if bufnr then
			M.config.bdelete(bufnr)
		end
	end, M.config.confirm_delete)
end

function M.chmod_x(target)
	target = get_filepath(target)
	if target == "" then
		return
	end
	update(target)
	local perm = vim.fn.getfperm(target)
	perm = perm:gsub("r(.)%-", "r%1x") -- add x to every group that has r
	vim.fn.setfperm(target, perm)
	local bufnr = find_buffer(target)
	if bufnr then
		vim.api.nvim_buf_call(bufnr, function()
			vim.cmd.edit()
		end)
	end
end

---Quote a path for the shell, only when it contains special characters
---@param path string
---@return string
local function shell_quote(path)
	if path:match "^[%w%%%+,%-%./:=@_][%w%%%+,%-%./:=@_~]*$" then
		return path
	end
	return "'" .. path:gsub("'", "'\\''") .. "'"
end

---Quote a path for the shell, keeping a leading `~/` unquoted so it still expands
---@param path string
---@return string
local function shell_quote_home(path)
	local rest = path:match "^~/(.+)$"
	if rest then
		return "~/" .. shell_quote(rest)
	end
	return shell_quote(path)
end

function M.yank(contents)
	vim.fn.setreg("0", contents)
	vim.fn.setreg('"', contents)
	local clipboard_opt = vim.opt.clipboard:get()
	if vim.tbl_contains(clipboard_opt, "unnamed") then
		vim.fn.setreg("*", contents)
	end
	if vim.tbl_contains(clipboard_opt, "unnamedplus") then
		vim.fn.setreg("+", contents)
	end
	vim.notify("Yanked: " .. contents)
end

---Copy relative path of current file
function M.yank_absolute_path(source)
	source = get_filepath(source)
	if source == "" then
		return
	end
	M.yank(shell_quote_home(vim.fn.fnamemodify(source, ":p:~")))
end

---Copy relative path of current file
function M.yank_relative_path(source)
	source = get_filepath(source)
	if source == "" then
		return
	end
	M.yank(shell_quote(vim.fn.fnamemodify(source, ":.")))
end

---Copy name of current file
function M.yank_filename(source)
	source = get_filepath(source)
	if source == "" then
		return
	end
	M.yank(shell_quote(vim.fn.fnamemodify(source, ":t")))
end

function M.setup(user_config)
	tables.deep_merge(M.config, user_config or {})
end

return M

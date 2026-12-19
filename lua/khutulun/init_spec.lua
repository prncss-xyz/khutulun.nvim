local M = require "khutulun"

describe("khutulun", function()
	local cwd, root, config, ui_input, ui_select

	before_each(function()
		cwd = vim.fn.getcwd()
		root = vim.fn.resolve(vim.fn.tempname())
		vim.fn.mkdir(root, "p")
		vim.cmd.cd(root)
		config = vim.deepcopy(M.config)
		ui_input = vim.ui.input
		ui_select = vim.ui.select
		M.setup { confirm_delete = false }
	end)

	after_each(function()
		vim.cmd "silent! %bwipeout!"
		vim.cmd.cd(cwd)
		vim.fn.delete(root, "rf")
		M.config = config
		vim.ui.input = ui_input
		vim.ui.select = ui_select
	end)

	local function write(path)
		vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
		vim.fn.writefile({ "contents" }, path)
	end

	local function answer_input(value)
		local prompt = {}
		vim.ui.input = function(opts, cb)
			prompt.default = opts.default
			cb(value)
		end
		return prompt
	end

	describe("delete", function()
		it("removes empty ancestors and preserves the working directory", function()
			write "parent/child/file.txt"
			vim.cmd.edit "parent/child/file.txt"
			local buffer = vim.api.nvim_get_current_buf()

			M.delete()

			assert.are.equal(0, vim.fn.filereadable "parent/child/file.txt")
			assert.are.equal(0, vim.fn.isdirectory "parent")
			assert.are.equal(1, vim.fn.isdirectory(root))
			assert.is_false(vim.api.nvim_buf_is_loaded(buffer))
		end)

		it("stops at an ancestor containing another file", function()
			write "parent/child/file.txt"
			write "parent/.keep"

			M.delete "parent/child/file.txt"

			assert.are.equal(0, vim.fn.isdirectory "parent/child")
			assert.are.same({ "contents" }, vim.fn.readfile "parent/.keep")
		end)

		it("preserves a sibling empty directory", function()
			write "parent/child/file.txt"
			vim.fn.mkdir "parent/sibling"

			M.delete(root .. "/parent/child/file.txt")

			assert.are.equal(0, vim.fn.isdirectory "parent/child")
			assert.are.equal(1, vim.fn.isdirectory "parent/sibling")
		end)

		it("leaves files and directories intact when deletion is declined", function()
			write "parent/child/file.txt"
			M.setup { confirm_delete = true }
			vim.api.nvim_feedkeys("n", "nt", false)

			M.delete "parent/child/file.txt"

			assert.are.same({ "contents" }, vim.fn.readfile "parent/child/file.txt")
		end)

		it("cleans up after a configured delete callback", function()
			write "parent/child/file.txt"
			M.setup {
				delete = function(target)
					assert(os.rename(target, root .. "/saved.txt"))
				end,
			}

			M.delete "parent/child/file.txt"

			assert.are.equal(0, vim.fn.isdirectory "parent")
			assert.are.same({ "contents" }, vim.fn.readfile "saved.txt")
		end)

		it(
			"preserves directories if the configured callback leaves the file",
			function()
				write "parent/child/file.txt"
				M.setup { delete = function() end }

				M.delete "parent/child/file.txt"

				assert.are.same({ "contents" }, vim.fn.readfile "parent/child/file.txt")
			end
		)

		it("preserves directories when deleting an unwritten buffer", function()
			vim.fn.mkdir("parent/child", "p")
			vim.cmd.edit "parent/child/file.txt"

			M.delete()

			assert.are.equal(1, vim.fn.isdirectory "parent/child")
		end)

		it("keeps the current buffer when deleting another file", function()
			write "current.txt"
			write "other.txt"
			vim.cmd.edit "current.txt"
			local buffer = vim.api.nvim_get_current_buf()

			M.delete "other.txt"

			assert.are.equal(0, vim.fn.filereadable "other.txt")
			assert.is_true(vim.api.nvim_buf_is_loaded(buffer))
		end)
	end)

	describe("duplicate", function()
		it("offers the source directory relative to the working directory", function()
			write "dir/file.txt"
			local prompt = answer_input(nil)

			M.duplicate(root .. "/dir/file.txt")

			assert.are.equal("dir/", prompt.default)
		end)

		it("keeps the file name when the target is a directory", function()
			write "dir/file.txt"
			vim.fn.mkdir "other"
			answer_input "other"

			M.duplicate(root .. "/dir/file.txt")

			assert.are.same({ "contents" }, vim.fn.readfile "other/file.txt")
			assert.are.equal(root .. "/other/file.txt", vim.api.nvim_buf_get_name(0))
		end)

		it("creates the missing target directory", function()
			write "dir/file.txt"
			answer_input "new/"

			M.duplicate "dir/file.txt"

			assert.are.same({ "contents" }, vim.fn.readfile "new/file.txt")
		end)

		it("writes the source buffer instead of the current one", function()
			write "source.txt"
			vim.cmd.edit "current.txt"
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "unsaved" })
			answer_input "copy.txt"

			M.duplicate "source.txt"

			assert.are.same({ "contents" }, vim.fn.readfile "source.txt")
			assert.are.same({ "contents" }, vim.fn.readfile "copy.txt")
		end)
	end)

	describe("rename", function()
		local moves

		before_each(function()
			moves = {}
			M.setup {
				move = function(source, target)
					table.insert(moves, { source, target })
				end,
			}
		end)

		it("offers the source path relative to the working directory", function()
			write "dir/file.txt"
			local prompt = answer_input(nil)

			M.rename(root .. "/dir/file.txt")

			assert.are.equal("dir/file.txt", prompt.default)
		end)

		it("moves into a directory with absolute paths", function()
			write "dir/file.txt"
			answer_input "other/"

			M.rename "dir/file.txt"

			assert.are.same(
				{ { root .. "/dir/file.txt", root .. "/other/file.txt" } },
				moves
			)
		end)

		it("ignores a target naming the source", function()
			write "dir/file.txt"
			answer_input "./dir/file.txt"

			M.rename(root .. "/dir/file.txt")

			assert.are.same({}, moves)
		end)

		it("refuses an existing target", function()
			write "dir/file.txt"
			write "taken.txt"
			answer_input "taken.txt"

			M.rename "dir/file.txt"

			assert.are.same({}, moves)
		end)
	end)

	describe("move", function()
		it("offers relative directories and moves with absolute paths", function()
			write "dir/file.txt"
			vim.fn.mkdir("other/nested", "p")
			local moves, items = {}, nil
			M.setup {
				move = function(source, target)
					table.insert(moves, { source, target })
				end,
			}
			vim.ui.select = function(choices, _, cb)
				items = choices
				cb "other/nested"
			end

			M.move(root .. "/dir/file.txt")

			table.sort(items)
			assert.are.same({ ".", "other", "other/nested" }, items)
			assert.are.same(
				{ { root .. "/dir/file.txt", root .. "/other/nested/file.txt" } },
				moves
			)
		end)
	end)

	describe("create", function()
		it("creates a directory for a target ending with a separator", function()
			answer_input "new/dir/"

			M.create()

			assert.are.equal(1, vim.fn.isdirectory "new/dir")
		end)
	end)
end)

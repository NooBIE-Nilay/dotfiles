return {
	"stevearc/conform.nvim",
	event = {
		"BufReadPre",
		"BufNewFile",
	},
	config = function()
		local conform = require("conform")

		conform.setup({
        formatters = {
    rubocop = {
      command = "bundle",
      args = {
        "exec",
        "rubocop",
        "--autocorrect",
        "--stdin",
        "$FILENAME",
        "--stderr",
        "--no-color",
      },
      stdin = true,
    }
    },
			formatters_by_ft = {
				javascript = { "prettier" },
				typescript = { "prettier" },
				javascriptreact = { "prettier" },
				typescriptreact = { "prettier" },
				ruby = { "rubocop" },
				eruby = { "erb_format" },
				css = { "prettier" },
				html = { "prettier" },
				json = { "prettier" },
				yaml = { "prettier" },
				markdown = { "prettier" },
				graphql = { "prettier" },
				liquid = { "prettier" },
				lua = { "stylua" },
				rust = { "rustfmt" },
				go = { "goimports" },
			},
			format_on_save = function(bufnr)
				-- must run before formatting: ts_ls answers from stale state for a moment after any edit
				local ts = vim.lsp.get_clients({ bufnr = bufnr, name = "ts_ls" })[1]
				if ts then
					require("noobie.util.ts_imports").add_missing(bufnr, ts)
				end
				return { lsp_fallback = true, async = false, timeout_ms = 1000 }
			end,
		})

		vim.keymap.set({ "n", "v" }, "<leader>mp", function()
			conform.format({
				lsp_fallback = true,
				async = false,
				timeout_ms = 1000,
			})
		end, { desc = "Format File or range (in VISUAL mode)" })
	end,
}

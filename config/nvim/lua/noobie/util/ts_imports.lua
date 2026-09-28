local M = {}

-- source actions ignore the range, so the cursor position is fine
function M.add_missing(bufnr, client)
	local params = vim.lsp.util.make_range_params(0, client.offset_encoding)
	params.context = { only = { "source.addMissingImports.ts" }, diagnostics = {} }
	local res = client:request_sync("textDocument/codeAction", params, 1000, bufnr)
	for _, action in ipairs(res and res.result or {}) do
		if action.kind == "source.addMissingImports.ts" then
			if not action.edit then
				local resolved = client:request_sync("codeAction/resolve", action, 1000, bufnr)
				action = resolved and resolved.result or action
			end
			if action.edit then
				vim.lsp.util.apply_workspace_edit(action.edit, client.offset_encoding)
			end
		end
	end
end

return M

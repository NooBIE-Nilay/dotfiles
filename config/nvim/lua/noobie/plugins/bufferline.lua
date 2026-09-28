return {
  "akinsho/bufferline.nvim",
  dependencies = { "nvim-tree/nvim-web-devicons" },
  version = "*",
  opts = {
    options = {
      mode = "tabs",
      separator_style = "slant",
      -- name tabs after their file, not the focused NvimTree window
      custom_filter = function(bufnr)
        return vim.bo[bufnr].filetype ~= "NvimTree"
      end,
    },
  },
}

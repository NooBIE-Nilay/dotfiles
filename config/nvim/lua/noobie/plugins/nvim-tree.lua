
return {
  "nvim-tree/nvim-tree.lua",
  dependencies = "nvim-tree/nvim-web-devicons",
  config = function ()
    local nvimtree = require("nvim-tree")
    --recommended settings for nvim-tree documentation
    vim.g.loaded_netrw = 1
    vim.g.loaded_netewPlugin = 1
    nvimtree.setup({
      view = {
        width = 35,
        relativenumber = true,
      },
      --change folder arrow icons
      renderer = {
        indent_markers = {
          enable = true,
        },
        icons = {
          glyphs = {
            folder = {
              arrow_closed = "",
              arrow_open = "",
            },
          },
        },
      },
      actions = {
        open_file ={
          window_picker = {
            enable=false,
          },
        },
      },
      update_focused_file = {
        enable = true,
      },
      filters = {
        custom = {".DS_Store"},
      },
      git = {
        ignore = false,
      },
    })
    local keymap = vim.keymap
    keymap.set("n", "<leader>ee", "<cmd>NvimTreeToggle<CR>", {desc = "Toggle File Explorer"})
    keymap.set("n", "<leader>ef", "<cmd>NvimTreeFindFileToggle<CR>", {desc = "Toggle file explorer on current file"})
    keymap.set("n", "<leader>ec", "<cmd>NvimTreeCollapse<CR>", {desc = "Collapse File Explorer"})
    keymap.set("n", "<leader>er", "<cmd>NvimTreeRefresh<CR>", {desc = "Refresh File Explorer"})
  end
}


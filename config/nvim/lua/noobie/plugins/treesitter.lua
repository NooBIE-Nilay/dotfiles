return {
'nvim-treesitter/nvim-treesitter',
   branch = 'master',
   build = ':tsupdate',
   main = 'nvim-treesitter.configs',
   config = function()
    local treesitter = require("nvim-treesitter.configs")

    treesitter.setup({
      highlight = {
        enable = true,
      },
      indent = {
        enable = true
      },
      autotag = {
        enable = true,
      },
      ensure_installed = {
        "json",
        "javascript",
        "typescript",
        "tsx",
        "yaml",
        "html",
        "css",
        "markdown",
        "markdown_inline",
        "svelte",
        "graphql",
        "bash",
        "lua",
        "vim",
        "dockerfile",
        "gitignore",
        "query",
        "vimdoc",
        "c",
        "toml",
        "regex",
        "rust",
        "go",
        "gomod",
        "gosum",
        "cpp",
        "ruby",
      },
      incremental_selection = {
        enable = true,
        keymaps = {
        init_selection = "<C-space>",
        node_incremental = "<C-space>",
        scope_incremental = false,
        node_decremental = "<bs>",
      },
    },
    })
  end,
}

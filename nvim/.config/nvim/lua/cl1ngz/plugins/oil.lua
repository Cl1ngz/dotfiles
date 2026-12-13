return {
  "stevearc/oil.nvim",
  dependencies = { "nvim-tree/nvim-web-devicons" },
  lazy = false,
  opts = {
    default_file_explorer = true, -- replaces netrw, so :Ex and `nvim .` open oil
    view_options = { show_hidden = true },
  },
  keys = {
    { "<leader>e", "<cmd>Oil<CR>", desc = "Oil (parent dir)" },
    { "<leader>E", "<cmd>Oil --float<CR>", desc = "Oil (float)" },
  },
}

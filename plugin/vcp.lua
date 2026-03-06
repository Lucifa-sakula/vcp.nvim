-- plugin/vcp.lua  ← Neovim 启动时自动执行
vim.api.nvim_create_autocmd("VimEnter", {
    once = true,
    callback = function()
        require("vcp").setup({})
    end,
})

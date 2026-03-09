-- lua/vcp/vcp-plugins/file_ops.lua
-- VCP 分布式工具节点：文件操作处理器
-- 双重职责：
--   1. WebSocket 节点：处理主服务器下发的 WriteFile / ReadFile 工具调用
--   2. Protocol handler：注册 subtask :set 类型（task-line 文件写入子任务）

local M = {}

function M.setup(websocket)
    -- ── WebSocket 工具处理器 ──────────────────────────────
    websocket.register_handler("WriteFile", function(params)
        local path    = params.filePath or params.path
        local content = params.content or ""
        if not path then
            return { success = false, error = "Missing filePath parameter" }
        end
        vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
        local fh = io.open(path, "w")
        if not fh then
            return { success = false, error = "Cannot open file for writing: " .. path }
        end
        fh:write(content)
        fh:close()
        vim.schedule(function()
            vim.notify("VCP: WriteFile → " .. path, vim.log.levels.INFO)
        end)
        return { success = true, path = path }
    end)

    websocket.register_handler("ReadFile", function(params)
        local path = params.filePath or params.path
        if not path then
            return { success = false, error = "Missing filePath parameter" }
        end
        if vim.fn.filereadable(path) ~= 1 then
            return { success = false, error = "File not readable: " .. path }
        end
        local content = table.concat(vim.fn.readfile(path), "\n")
        return { success = true, content = content }
    end)

    -- ── Protocol subtask handler：:set ────────────────────
    -- subtask 格式：
    --   [nvim-subtask:set:Agent] [path] /some/file [set] file content here
    local protocol = require("vcp.protocol")
    protocol.register("set", function(st, _ctx)
        if not st.path then
            return "❌ :set 缺少 [path] 字段"
        end
        local content = st.content or ""
        vim.fn.mkdir(vim.fn.fnamemodify(st.path, ":h"), "p")
        local fh = io.open(st.path, "w")
        if not fh then
            return "❌ 无法写入: " .. st.path
        end
        fh:write(content)
        fh:close()
        vim.schedule(function()
            vim.notify("VCP subtask:set → " .. st.path, vim.log.levels.INFO)
        end)
        return "✓ 已写入: " .. st.path
    end)
end

return M
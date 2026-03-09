-- lua/vcp/vcp-plugins/migrate.lua
-- VCP Protocol handler：subtask :migrate
-- 原子化工具链迁移，支持备份、回滚、状态持久化与中断恢复
--
-- subtask 语法：
--   [nvim-subtask:migrate:Agent] [steps] nvm use 20 | fnm install 20 | fnm use 20 [rollback] nvm use default

local M = {}

local function state_path()
    local data_home = vim.env.XDG_DATA_HOME or (vim.env.HOME .. "/.local/share")
    return data_home .. "/vcp-nvim/migrate_state.json"
end

local function load_state()
    local path = state_path()
    if vim.fn.filereadable(path) ~= 1 then return {} end
    local ok, data = pcall(vim.fn.json_decode, table.concat(vim.fn.readfile(path), "\n"))
    return ok and data or {}
end

local function save_state(data)
    local path = state_path()
    vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
    local fh = io.open(path, "w")
    if fh then fh:write(vim.fn.json_encode(data)); fh:close() end
end

local function clear_state()
    local path = state_path()
    if vim.fn.filereadable(path) == 1 then vim.fn.delete(path) end
end

local function run_step(cmd)
    local out = vim.fn.system(cmd)
    return vim.v.shell_error, out
end

local function do_rollback(rollback_cmd, log)
    if not rollback_cmd or rollback_cmd == "" then
        table.insert(log, "⚠ 无回滚命令，跳过"); return
    end
    table.insert(log, "↩ 执行回滚: " .. rollback_cmd)
    local code, out = run_step(rollback_cmd)
    if code == 0 then
        table.insert(log, "✓ 回滚成功")
    else
        table.insert(log, "❌ 回滚失败 (exit " .. code .. "): " .. vim.trim(out))
    end
end

function M.setup()
    local protocol = require("vcp.protocol")
    protocol.register("migrate", function(st, _ctx)
        local log = {}
        local steps = st.steps or {}
        if #steps == 0 and st.cmd then steps = { st.cmd } end
        if #steps == 0 then return "❌ :migrate 缺少 [steps] 或 [cmd] 字段" end

        local state = load_state()
        local start_idx = 1
        if state.status == "in_progress" and state.steps_key == table.concat(steps, "|") then
            start_idx = (state.completed_steps or 0) + 1
            table.insert(log, "⏭ 从断点恢复，跳过前 " .. (start_idx - 1) .. " 步")
        end

        save_state({
            status          = "in_progress",
            steps_key       = table.concat(steps, "|"),
            completed_steps = start_idx - 1,
            rollback        = st.rollback,
            started_at      = os.time(),
        })

        for idx = start_idx, #steps do
            local step = steps[idx]
            table.insert(log, string.format("[%d/%d] %s", idx, #steps, step))
            local code, out = run_step(step)
            local out_trim = vim.trim(out)
            if code ~= 0 then
                table.insert(log, "❌ 步骤失败 (exit " .. code .. ")")
                if out_trim ~= "" then table.insert(log, out_trim) end
                do_rollback(st.rollback, log)
                clear_state()
                return "[migrate] ✗ 失败于步骤 " .. idx .. "\n" .. table.concat(log, "\n")
            else
                if out_trim ~= "" then table.insert(log, "  " .. out_trim) end
                save_state({
                    status          = "in_progress",
                    steps_key       = table.concat(steps, "|"),
                    completed_steps = idx,
                    rollback        = st.rollback,
                    started_at      = os.time(),
                })
            end
            vim.schedule(function()
                vim.notify(string.format("VCP migrate [%d/%d]: %s", idx, #steps, step), vim.log.levels.INFO)
            end)
        end

        clear_state()
        return "[migrate] ✓ 全部步骤完成\n" .. table.concat(log, "\n")
    end)
end

return M

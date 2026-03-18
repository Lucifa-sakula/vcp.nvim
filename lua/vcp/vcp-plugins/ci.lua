-- lua/vcp/vcp-plugins/ci.lua
-- VCP Protocol handler：subtask :ci
-- 基于 Docker 的隔离 CI 执行环境（异步版）
--
-- subtask 语法：
--   [nvim-subtask:ci:Agent] [docker] node:20-alpine [path] /workspace [steps] npm install | npm test
--   [nvim-subtask:ci:Agent] [docker] python:3.12 [cmd] pytest tests/ [env] ENV=ci,DEBUG=0

local M = {}

local function steps_to_cmd(steps)
    return table.concat(steps, " && ")
end

local function build_docker_cmd(st)
    local image   = st.docker or "alpine:latest"
    local workdir = st.path   or "/workspace"
    local inner   = st.cmd
    if not inner and st.steps then
        inner = steps_to_cmd(st.steps)
    end
    inner = inner or "echo 'no command'"

    local env_flags = ""
    if st.env then
        for k, v in pairs(st.env) do
            env_flags = env_flags .. string.format(" -e %s=%s", k, v)
        end
    end

    return string.format(
        "docker run --rm -v %s:/workspace -w /workspace%s %s sh -c %s",
        vim.fn.shellescape(workdir),
        env_flags,
        image,
        vim.fn.shellescape(inner)
    )
end

local function compress_log(raw_output, exit_code)
    local lines = vim.split(raw_output, "\n", { plain = true })
    local key_lines = {}
    local patterns = {
        "[Ee]rror", "[Ww]arning", "FAIL", "PASS", "✓", "✗",
        "Exception", "Traceback", "assert", "npm ERR",
    }
    for _, l in ipairs(lines) do
        for _, p in ipairs(patterns) do
            if l:find(p) then
                table.insert(key_lines, vim.trim(l))
                break
            end
        end
    end
    local summary = exit_code == 0 and "[CI] ✓ 成功" or "[CI] ✗ 失败 (exit " .. exit_code .. ")"
    if #key_lines > 0 then
        local kept = vim.list_slice(key_lines, 1, math.min(10, #key_lines))
        summary = summary .. "\n" .. table.concat(kept, "\n")
    end
    return summary
end

-- 异步执行 docker 命令，完成后通过 on_done 回调返回结果
local function run_docker_async(docker_cmd, on_done)
    local stdout_buf = {}
    local stderr_buf = {}

    vim.fn.jobstart({ "sh", "-c", docker_cmd }, {
        stdout_buffered = false,
        stderr_buffered = false,
        on_stdout = function(_, data, _)
            for _, line in ipairs(data) do
                if vim.trim(line) ~= "" then
                    table.insert(stdout_buf, line)
                end
            end
        end,
        on_stderr = function(_, data, _)
            for _, line in ipairs(data) do
                if vim.trim(line) ~= "" then
                    table.insert(stderr_buf, "[stderr] " .. line)
                end
            end
        end,
        on_exit = function(_, exit_code, _)
            local all_lines = {}
            for _, l in ipairs(stdout_buf) do table.insert(all_lines, l) end
            for _, l in ipairs(stderr_buf) do table.insert(all_lines, l) end
            local raw = table.concat(all_lines, "\n")
            local result = compress_log(raw, exit_code)
            vim.schedule(function()
                on_done(result, exit_code)
            end)
        end,
    })
end

function M.setup()
    local protocol = require("vcp.protocol")
    protocol.register("ci", function(st, _ctx)
        local docker_cmd = build_docker_cmd(st)
        vim.schedule(function()
            vim.notify("VCP CI (async): " .. docker_cmd, vim.log.levels.INFO)
        end)

        -- 异步执行：不阻塞主线程，完成后自动回传日志给 Agent
        run_docker_async(docker_cmd, function(result, exit_code)
            vim.notify("VCP CI 完成: " .. (exit_code == 0 and "✓" or "✗"), vim.log.levels.INFO)
            -- 自动将结果注入对话，触发 Agent 的闭环修复
            local vcp = require("vcp")
            if vcp and vcp.inject_log_and_send then
                vcp.inject_log_and_send(result)
            end
        end)

        -- 立即返回"进行中"提示，不阻塞 task-line 执行流
        return "[CI] 🚀 已异步启动，结果将自动回传..."
    end)
end

return M
-- lua/vcp/vcp-plugins/ci.lua
-- VCP Protocol handler：subtask :ci
-- 基于 Docker 的隔离 CI 执行环境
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

function M.setup()
    local protocol = require("vcp.protocol")
    protocol.register("ci", function(st, _ctx)
        local docker_cmd = build_docker_cmd(st)
        vim.schedule(function()
            vim.notify("VCP CI: " .. docker_cmd, vim.log.levels.INFO)
        end)
        local raw = vim.fn.system(docker_cmd)
        local exit_code = vim.v.shell_error
        return compress_log(raw, exit_code)
    end)
end

return M

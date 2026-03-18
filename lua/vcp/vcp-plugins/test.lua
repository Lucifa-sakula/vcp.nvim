-- lua/vcp/vcp-plugins/test.lua
-- VCP Protocol handler：subtask :test
-- 通用测试执行器，框架无关的结构化结果解析
--
-- subtask 语法：
--   [nvim-subtask:test:Agent] [cmd] npm test -- --reporter=json
--   [nvim-subtask:test:Agent] [path] /project [cmd] pytest --tb=short -q
--   [nvim-subtask:test:Agent] [docker] node:20-alpine [path] /workspace [cmd] npx vitest run
--   [nvim-subtask:test:Agent] [cmd] go test ./... [env] CGO_ENABLED=0
--
-- 与 :ci 的区别：
--   :ci  → 通用构建/部署任务，关注 exit code
--   :test → 专注测试，解析结构化报告，提取失败用例 + 行号，支持闭环修复

local M = {}

-- ============================================================
-- 通用测试报告解析器（框架无关）
-- ============================================================

-- 从原始输出中提取结构化测试结果
local function parse_test_output(raw, exit_code)
    local result = {
        exit_code  = exit_code,
        passed     = 0,
        failed     = 0,
        skipped    = 0,
        total      = 0,
        duration   = nil,
        failures   = {},   -- { name, file, line, message }
        raw_lines  = vim.split(raw, "\n", { plain = true }),
    }

    -- ── 尝试 JSON 解析（Jest/Vitest --reporter=json 格式）──
    local ok, json_data = pcall(vim.fn.json_decode, raw)
    if ok and type(json_data) == "table" then
        -- Jest JSON 格式
        if json_data.numPassedTests ~= nil then
            result.passed  = json_data.numPassedTests  or 0
            result.failed  = json_data.numFailedTests  or 0
            result.skipped = json_data.numPendingTests or 0
            result.total   = json_data.numTotalTests   or 0
            -- 提取失败用例
            if json_data.testResults then
                for _, suite in ipairs(json_data.testResults) do
                    for _, test in ipairs(suite.testResults or {}) do
                        if test.status == "failed" then
                            local failure = {
                                name    = test.fullName or test.title or "unknown",
                                file    = suite.testFilePath or "",
                                line    = nil,
                                message = table.concat(test.failureMessages or {}, "\n"),
                            }
                            -- 从 message 中提取行号
                            local line_num = failure.message:match(":(%d+):%d+%)")
                                          or failure.message:match("line (%d+)")
                            if line_num then failure.line = tonumber(line_num) end
                            table.insert(result.failures, failure)
                        end
                    end
                end
            end
            return result
        end

        -- Vitest JSON 格式（testResults 结构略有不同）
        if json_data.testResults and json_data.success ~= nil then
            for _, suite in ipairs(json_data.testResults) do
                for _, test in ipairs(suite.assertionResults or {}) do
                    result.total = result.total + 1
                    if test.status == "passed" then
                        result.passed = result.passed + 1
                    elseif test.status == "failed" then
                        result.failed = result.failed + 1
                        table.insert(result.failures, {
                            name    = test.fullName or test.title or "unknown",
                            file    = suite.testFilePath or "",
                            line    = test.location and test.location.line or nil,
                            message = table.concat(test.failureMessages or {}, "\n"),
                        })
                    else
                        result.skipped = result.skipped + 1
                    end
                end
            end
            return result
        end
    end

    -- ── 文本模式匹配（pytest / go test / 通用）──
    for _, line in ipairs(result.raw_lines) do
        -- pytest: "5 passed, 2 failed, 1 warning in 3.14s"
        local p, f, s, dur = line:match("(%d+) passed,?%s*(%d*) failed?,?%s*(%d*) %a+ in ([\\.%d]+)s")
        if p then
            result.passed   = tonumber(p) or result.passed
            result.failed   = tonumber(f ~= "" and f or "0") or result.failed
            result.skipped  = tonumber(s ~= "" and s or "0") or result.skipped
            result.total    = result.passed + result.failed + result.skipped
            result.duration = dur
        end

        -- pytest: "FAILED tests/test_foo.py::test_bar - AssertionError"
        local fail_file, fail_test = line:match("^FAILED%s+([^:]+)::([^%s]+)")
        if fail_file then
            table.insert(result.failures, {
                name    = fail_test,
                file    = fail_file,
                line    = nil,
                message = line,
            })
        end

        -- go test: "--- FAIL: TestFoo (0.01s)"
        local go_test = line:match("^%-%-%- FAIL: (%S+)")
        if go_test then
            result.failed = result.failed + 1
            table.insert(result.failures, { name = go_test, file = "", line = nil, message = line })
        end

        -- go test: "ok  / FAIL" 汇总行
        if line:match("^ok%s+") then result.passed = result.passed + 1 end
        if line:match("^FAIL%s+") and not go_test then result.failed = result.failed + 1 end

        -- 通用行号提取："at file.ts:42:10"
        local file_line = line:match("at%s+(.+):(%d+):%d+")
        if file_line and #result.failures > 0 then
            local last = result.failures[#result.failures]
            if not last.line then
                last.line = tonumber(line:match(":(%d+):%d+$"))
            end
        end

        -- 时间提取（通用格式）
        if not result.duration then
            result.duration = line:match("(%d+%.%d+)%s*s$")
                           or line:match("Time:%s*([\\.%d]+)s")
        end
    end

    -- total 兜底
    if result.total == 0 then
        result.total = result.passed + result.failed + result.skipped
    end

    return result
end

-- 将解析结果格式化为 nvim-log 摘要
local function format_result(result)
    local lines = {}

    -- 状态行
    local status = result.exit_code == 0 and "✓ 测试通过" or "✗ 测试失败"
    local stats = string.format("通过:%d  失败:%d  跳过:%d  总计:%d",
        result.passed, result.failed, result.skipped, result.total)
    if result.duration then
        stats = stats .. string.format("  耗时:%ss", result.duration)
    end
    table.insert(lines, "[test] " .. status)
    table.insert(lines, stats)

    -- 失败用例详情
    if #result.failures > 0 then
        table.insert(lines, "")
        table.insert(lines, "── 失败用例 ──")
        for i, f in ipairs(result.failures) do
            if i > 8 then
                table.insert(lines, string.format("  ... 还有 %d 个失败用例", #result.failures - 8))
                break
            end
            local loc = f.file ~= "" and f.file or "?"
            if f.line then loc = loc .. ":" .. f.line end
            table.insert(lines, string.format("  ✗ %s", f.name))
            table.insert(lines, string.format("    @ %s", loc))
            -- 截取 message 前两行
            if f.message and f.message ~= "" then
                local msg_lines = vim.split(f.message, "\n", { plain = true })
                for j = 1, math.min(2, #msg_lines) do
                    local ml = vim.trim(msg_lines[j])
                    if ml ~= "" then
                        table.insert(lines, "    " .. ml)
                    end
                end
            end
        end
    end

    return table.concat(lines, "\n")
end

-- ============================================================
-- 执行器：支持本地命令 + Docker 容器
-- ============================================================

local function build_cmd(st)
    if st.docker then
        -- Docker 模式
        local image   = st.docker
        local workdir = st.path or "/workspace"
        local inner   = st.cmd or (st.steps and table.concat(st.steps, " && ")) or "echo 'no test command'"
        local env_flags = ""
        if st.env then
            for k, v in pairs(st.env) do
                env_flags = env_flags .. string.format(" -e %s=%s", k, v)
            end
        end
        return string.format(
            "docker run --rm -v %s:/workspace -w /workspace%s %s sh -c %s",
            vim.fn.shellescape(workdir), env_flags, image, vim.fn.shellescape(inner)
        )
    else
        -- 本地模式
        local cmd = st.cmd or (st.steps and table.concat(st.steps, " && ")) or ""
        if cmd == "" then return nil end
        if st.path then
            cmd = string.format("cd %s && %s", vim.fn.shellescape(st.path), cmd)
        end
        return cmd
    end
end

local function run_test_async(cmd, on_done)
    local stdout_buf = {}
    local stderr_buf = {}

    vim.fn.jobstart({ "sh", "-c", cmd }, {
        stdout_buffered = false,
        stderr_buffered = false,
        on_stdout = function(_, data, _)
            for _, line in ipairs(data) do
                if vim.trim(line) ~= "" then table.insert(stdout_buf, line) end
            end
        end,
        on_stderr = function(_, data, _)
            for _, line in ipairs(data) do
                if vim.trim(line) ~= "" then table.insert(stderr_buf, line) end
            end
        end,
        on_exit = function(_, exit_code, _)
            -- stdout 优先（大多数测试框架输出在 stdout）
            -- 若 stdout 为空则 fallback 到 stderr
            local raw_lines = #stdout_buf > 0 and stdout_buf or stderr_buf
            local raw = table.concat(raw_lines, "\n")
            vim.schedule(function()
                on_done(raw, exit_code)
            end)
        end,
    })
end

-- ============================================================
-- 注册 :test handler
-- ============================================================

function M.setup()
    local protocol = require("vcp.protocol")
    protocol.register("test", function(st, _ctx)
        local cmd = build_cmd(st)
        if not cmd then
            return "❌ :test 缺少 [cmd] 或 [steps] 字段"
        end

        vim.schedule(function()
            vim.notify("VCP Test (async): " .. cmd, vim.log.levels.INFO)
        end)

        run_test_async(cmd, function(raw, exit_code)
            local result  = parse_test_output(raw, exit_code)
            local summary = format_result(result)

            -- 通知状态
            local status_msg = result.exit_code == 0
                and string.format("VCP Test ✓ 通过 %d/%d", result.passed, result.total)
                or  string.format("VCP Test ✗ 失败 %d/%d", result.failed, result.total)
            vim.notify(status_msg, result.exit_code == 0 and vim.log.levels.INFO or vim.log.levels.WARN)

            -- 自动回传给 Agent，触发闭环修复
            local vcp = require("vcp")
            if vcp and vcp.inject_log_and_send then
                vcp.inject_log_and_send(summary)
            end
        end)

        return "[test] 🧪 已异步启动，结果将自动回传..."
    end)
end

return M
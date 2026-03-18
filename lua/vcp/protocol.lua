-- lua/vcp/protocol.lua
-- VCP 纯文本协议解析引擎（通用，依赖倒置）
--
-- 协议定稿标记归属原则：
--   自然上下文标记（无 Agent 标识）：[nvim-path] [nvim-view]
--   交互/任务标记（必需 Agent 标识）：[nvim-read:Agent] [nvim-log:Agent] [nvim-subtask:TYPE:Agent]
--
-- task-line / subtask 体系采用依赖倒置：
--   本模块只负责解析与分发，具体 TYPE 的执行逻辑由各 handler 自行注册。
--   新增子任务类型无需修改本文件，只需在 vcp-plugins/ 下注册即可。

local M = {}

-- ============================================================
-- Handler 注册表（TYPE -> fn(subtask, ctx) -> result_str|nil）
-- ============================================================
M._handlers = {}

--- 注册一个子任务类型处理器
--- @param type_name string  子任务类型，如 "set", "ci", "migrate"
--- @param fn function       handler(subtask_table, ctx_table) -> result_string|nil
function M.register(type_name, fn)
    M._handlers[type_name] = fn
end

-- ============================================================
-- 解析：从文本行序列中提取所有 task-line 块
-- ============================================================
-- task-line 语法（单行，可选 Agent）：
--   [nvim-task-line:AgentName]
--   [nvim-subtask:TYPE:AgentName] [path] /some/file [set] content...
--   [nvim-subtask:TYPE:AgentName] [cmd] shell command here
--   [nvim-subtask:TYPE:AgentName] [steps] step1 | step2 | step3
--   [nvim-task-line-end:AgentName]

--- 从行列表中解析出所有 task-line 块
--- @param lines string[]
--- @param agent_name string  当前会话 Agent 名，用于标识符匹配
--- @return table[]
function M.parse_task_lines(lines, agent_name)
    local blocks = {}
    local i = 1
    while i <= #lines do
        local line = lines[i]
        local tl_agent = line:match("^%[nvim%-task%-line:(.-)%]%s*$")
        if tl_agent then
            local block = {
                agent    = tl_agent,
                subtasks = {},
                start_ln = i,
                end_ln   = i,
            }
            i = i + 1
            while i <= #lines do
                local sl = lines[i]
                if sl:match("^%[nvim%-task%-line%-end:") then
                    block.end_ln = i
                    break
                end
                local st_type, st_agent, rest =
                    sl:match("^%[nvim%-subtask:([^:]+):([^%]]+)%]%s*(.*)$")
                if st_type then
                    local st = M.parse_subtask_fields(st_type, st_agent, rest)
                    st.line_no  = i
                    st.raw_line = sl
                    st.checked  = false
                    table.insert(block.subtasks, st)
                end
                i = i + 1
            end
            table.insert(blocks, block)
        end
        i = i + 1
    end
    return blocks
end

--- 解析单条 subtask 行的字段
function M.parse_subtask_fields(type_name, agent, rest)
    local st = {
        type     = type_name,
        agent    = agent,
        path     = nil,
        symbol   = nil,   -- 目标函数/类名，用于 LSP 精准替换
        content  = nil,
        cmd      = nil,
        steps    = nil,
        env      = nil,
        rollback = nil,
        docker   = nil,
    }

    local path_val = rest:match("%[path%]%s+([^%[]+)")
    if path_val then st.path = vim.trim(path_val) end

    local symbol_val = rest:match("%[symbol%]%s+([^%[]+)")
    if symbol_val then st.symbol = vim.trim(symbol_val) end

    local set_val = rest:match("%[set%]%s*(.*)")
    if set_val then
        local cut = set_val:find("%[")
        st.content = cut and vim.trim(set_val:sub(1, cut - 1)) or vim.trim(set_val)
    end

    local cmd_val = rest:match("%[cmd%]%s+([^%[]+)")
    if cmd_val then st.cmd = vim.trim(cmd_val) end

    local steps_val = rest:match("%[steps%]%s+([^%[]+)")
    if steps_val then
        st.steps = vim.tbl_map(vim.trim, vim.split(steps_val, "|", { plain = true }))
    end

    local env_val = rest:match("%[env%]%s+([^%[]+)")
    if env_val then
        st.env = {}
        for pair in vim.trim(env_val):gmatch("[^,]+") do
            local k, v = pair:match("^(.-)=(.*)$")
            if k then st.env[vim.trim(k)] = vim.trim(v) end
        end
    end

    local rb_val = rest:match("%[rollback%]%s+([^%[]+)")
    if rb_val then st.rollback = vim.trim(rb_val) end

    local docker_val = rest:match("%[docker%]%s+([^%[]+)")
    if docker_val then st.docker = vim.trim(docker_val) end

    return st
end

-- ============================================================
-- 执行：运行 task-line 块中被勾选的 subtask
-- ============================================================
function M.execute_block(block, ctx, on_result)
    for _, st in ipairs(block.subtasks) do
        if st.checked then
            local handler = M._handlers[st.type]
            if handler then
                local ok, result = pcall(handler, st, ctx)
                if ok then
                    if on_result then on_result(st, result or "✓") end
                else
                    if on_result then on_result(st, "❌ " .. tostring(result)) end
                end
            else
                if on_result then
                    on_result(st, "⚠ 未知子任务类型: " .. st.type)
                end
            end
        end
    end
end

-- ============================================================
-- 占位符替换：:current / :self → 实际 agent_name
-- ============================================================
function M.resolve_agent_placeholders(text, agent_name)
    if not agent_name or agent_name == "" then return text end
    text = text:gsub("%[nvim%-task%-line:current%]",      "[nvim-task-line:"     .. agent_name .. "]")
    text = text:gsub("%[nvim%-task%-line:self%]",         "[nvim-task-line:"     .. agent_name .. "]")
    text = text:gsub("%[nvim%-subtask:([^:]+):current%]", "[nvim-subtask:%1:"    .. agent_name .. "]")
    text = text:gsub("%[nvim%-subtask:([^:]+):self%]",    "[nvim-subtask:%1:"    .. agent_name .. "]")
    text = text:gsub("%[nvim%-task%-line%-end:current%]", "[nvim-task-line-end:" .. agent_name .. "]")
    text = text:gsub("%[nvim%-task%-line%-end:self%]",    "[nvim-task-line-end:" .. agent_name .. "]")
    return text
end

return M

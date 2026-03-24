-- lua/vcp/init.lua
local config    = require("vcp.config")
local topics    = require("vcp.topics")
local ui        = require("vcp.ui")
local websocket = require("vcp.websocket")
local pickers       = require("telescope.pickers")
local finders       = require("telescope.finders")
local conf          = require("telescope.config").values
local actions       = require("telescope.actions")
local action_state  = require("telescope.actions.state")

local M = {}
M.state = {
    agent_id    = nil,
    agent_name  = nil,
    agent_model = nil,
    topic_id    = nil,
    user_name   = "User",
}

-- ============================================================
-- setup
-- ============================================================
function M.setup(opts)
    config.setup(opts)

    local settings = require("vcp.utils").read_json(config.settings_path())
    if settings and settings.userName then
        M.state.user_name = settings.userName
    end

    vim.api.nvim_create_user_command("VCPAgent", M.select_agent, {})

    -- 隔离带协议命令
    -- :VCPErrRegion       → 列出所有隔离带索引
    -- :VCPErrRegion 2     → 跳转到第2条隔离带
    vim.api.nvim_create_user_command("VCPErrRegion", function(opts)
        local n = tonumber(vim.trim(opts.args))
        require("vcp.ui").goto_err_region(n)
    end, {
        nargs = "?",
        desc  = "列出/跳转错误隔离带索引。无参数=列出，有参数=跳转到第n条",
    })

    -- :VCPClearErr 1      → 拆除第1条隔离带，剩余编号重排
    -- 必须提供编号，防止误操作
    vim.api.nvim_create_user_command("VCPClearErr", function(opts)
        local n = tonumber(vim.trim(opts.args))
        if not n then
            vim.notify("VCP: 用法：:VCPClearErr <编号>，如 :VCPClearErr 1", vim.log.levels.WARN)
            return
        end
        require("vcp.ui").clear_err_region(n)
    end, {
        nargs = 1,
        desc  = "按编号拆除单条隔离带，剩余编号自动重排",
    })

    -- ::time RAG 命令
    -- 用法：:VCPTimeRag YYYY-MM-DD YYYY-MM-DD
    --   检索两个日期之间（含首尾）的所有跨话题历史消息，注入 history buffer 顶部
    vim.api.nvim_create_user_command("VCPTimeRag", function(opts)
        local args = vim.split(vim.trim(opts.args), "%s+")
        local date_start = args[1]
        local date_end   = args[2] or args[1]   -- 只传一个日期则检索当天
        if not date_start or date_start == "" then
            vim.notify("VCPTimeRag 用法：:VCPTimeRag YYYY-MM-DD [YYYY-MM-DD]", vim.log.levels.WARN)
            return
        end
        require("vcp.ui").show_time_rag(date_start, date_end)
    end, {
        nargs = "+",
        desc  = "::time RAG：按日期范围检索跨话题历史消息并注入视图",
    })

    -- 依赖倒置：各插件自行注册 subtask handler
    require("vcp.vcp-plugins.file_ops").setup(websocket)
    require("vcp.vcp-plugins.ci").setup()
    require("vcp.vcp-plugins.migrate").setup()

    local ws_url = config.ws_url()
    if ws_url and ws_url ~= "" then
        websocket.connect(ws_url, config.vcp_key(), config.server_name())
    end
end

-- ============================================================
-- 安全跳转辅助
-- actions.close() 之后必须等 Telescope 内部 on_close 回调链
-- 全部执行完毕，才能安全打开新 Picker 或调用 vim.ui.input。
-- 双层 vim.schedule 提供足够的异步间隔。
-- ============================================================
local function deferred(fn)
    vim.schedule(function()
        vim.schedule(fn)
    end)
end

-- ============================================================
-- Agent 选择
-- ============================================================
function M.select_agent()
    if not config.get("data_root") or config.get("data_root") == "" then
        config.setup({})
    end
    local agent_list = topics.list_agents()
    -- 空列表防御：Telescope 对空 results 仍会尝试选中第 1 行 → 越界
    if #agent_list == 0 then
        vim.notify("VCP: 未找到任何 Agent，请检查 VCP_DATA_ROOT 配置", vim.log.levels.WARN)
        return
    end
    pickers.new({}, {
        prompt_title = "VCP: 选择 Agent",
        finder = finders.new_table({
            results = agent_list,
            entry_maker = function(e)
                return { value = e, display = e.name, ordinal = e.name }
            end,
        }),
        sorter = conf.generic_sorter({}),
        attach_mappings = function(prompt_bufnr, _)
            actions.select_default:replace(function()
                -- 先取 entry 再 close，避免 close 后引用失效
                local sel = action_state.get_selected_entry()
                if not sel then return end
                actions.close(prompt_bufnr)
                M.state.agent_id    = sel.value.id
                M.state.agent_name  = sel.value.name
                M.state.agent_model = sel.value.model
                -- 双层 deferred：等 Telescope 完全关闭后再打开新 Picker
                deferred(M.select_topic)
            end)
            return true
        end,
    }):find()
end

-- ============================================================
-- 话题选择
-- ============================================================
function M.select_topic()
    if not M.state.agent_id then return end
    local topic_list = topics.list_topics(M.state.agent_id)
    -- 空列表防御：注入占位项，避免 Telescope 空 Buffer 越界
    local safe_list = (#topic_list > 0) and topic_list
        or { { id = "__empty__", name = "(暂无话题，按 n 新建)" } }
    pickers.new({}, {
        prompt_title = "VCP: 话题 [" .. (M.state.agent_name or "?") .. "]  n:新建  x:删除",
        finder = finders.new_table({
            results = safe_list,
            entry_maker = function(e)
                return { value = e, display = e.name, ordinal = e.name }
            end,
        }),
        sorter = conf.generic_sorter({}),
        attach_mappings = function(prompt_bufnr, map)
            -- n：新建话题
            map("n", "n", function()
                actions.close(prompt_bufnr)
                deferred(function()
                    vim.ui.input({ prompt = "新话题名称: " }, function(name)
                        if name and name ~= "" then
                            local tid = topics.create_topic(M.state.agent_id, name)
                            deferred(function() M.activate_workspace(tid) end)
                        end
                    end)
                end)
            end)
            -- x：删除话题
            map("n", "x", function()
                local s = action_state.get_selected_entry()
                if not s or s.value.id == "__empty__" then return end
                vim.ui.input({ prompt = '确认删除 "' .. s.value.name .. '"? (y/N): ' }, function(ans)
                    if ans and ans:lower() == "y" then
                        topics.delete_topic(M.state.agent_id, s.value.id)
                        actions.close(prompt_bufnr)
                        deferred(M.select_topic)
                    end
                end)
            end)
            -- Enter：进入话题
            actions.select_default:replace(function()
                local s = action_state.get_selected_entry()
                if not s or s.value.id == "__empty__" then return end
                actions.close(prompt_bufnr)
                deferred(function() M.activate_workspace(s.value.id) end)
            end)
            return true
        end,
    }):find()
end

-- ============================================================
-- 激活工作区
-- ============================================================
function M.activate_workspace(topic_id)
    M.state.topic_id = topic_id
    local history = topics.load_history(M.state.agent_id, topic_id)
    ui.open_workspace(
        M.state.agent_id,
        topic_id,
        history,
        M.state.agent_name,
        M.state.user_name
    )
end

-- ============================================================
-- [nvim-read] 解析
-- ============================================================
local function resolve_nvim_read(content)
    local extra_blocks = {}
    for agent, path in content:gmatch("%[nvim%-read:([^%]]+)%]%s*%[path%]%s*([^\n%[]+)") do
        path = vim.trim(path)
        if path ~= "" then
            if vim.fn.filereadable(path) == 1 then
                local file_content = table.concat(vim.fn.readfile(path), "\n")
                local block = string.format(
                    "[nvim-read-result:%s]\n[nvim-view:%s]\n%s\n[nvim-view-end:%s]\n[nvim-read-result-end:%s]",
                    agent, path, file_content, path, agent
                )
                table.insert(extra_blocks, block)
                vim.schedule(function()
                    vim.notify("VCP [nvim-read]: 已注入 " .. path, vim.log.levels.INFO)
                end)
            else
                vim.schedule(function()
                    vim.notify("VCP [nvim-read]: 文件不可读 " .. path, vim.log.levels.WARN)
                end)
            end
        end
    end
    return table.concat(extra_blocks, "\n")
end

-- ============================================================
-- [nvim-log] 捕获
-- ============================================================
local log_capture = { enabled = false, buffer = {}, job_id = nil }

function M.capture_log(cmd, on_done)
    log_capture.buffer  = {}
    log_capture.enabled = true
    local key_patterns = {
        "[Ee]rror", "[Ww]arning", "FAIL", "PASS",
        "Exception", "Traceback", "assert", "✓", "✗", "passed", "failed",
    }
    log_capture.job_id = vim.fn.jobstart(cmd, {
        stdout_buffered = false,
        stderr_buffered = false,
        on_stdout = function(_, data, _)
            for _, line in ipairs(data) do
                if vim.trim(line) ~= "" then table.insert(log_capture.buffer, line) end
            end
        end,
        on_stderr = function(_, data, _)
            for _, line in ipairs(data) do
                if vim.trim(line) ~= "" then
                    table.insert(log_capture.buffer, "[stderr] " .. line)
                end
            end
        end,
        on_exit = function(_, exit_code, _)
            log_capture.enabled = false
            local key_lines = {}
            for _, l in ipairs(log_capture.buffer) do
                for _, p in ipairs(key_patterns) do
                    if l:find(p) then table.insert(key_lines, vim.trim(l)); break end
                end
            end
            local status  = exit_code == 0 and "✓ 成功" or "✗ 失败 (exit " .. exit_code .. ")"
            local summary = "[nvim-log] " .. status
            if #key_lines > 0 then
                local kept = {}
                for i = 1, math.min(15, #key_lines) do table.insert(kept, key_lines[i]) end
                summary = summary .. "\n" .. table.concat(kept, "\n")
            end
            if on_done then on_done(summary) end
        end,
    })
end

function M.inject_log_and_send(log_content)
    local agent_name = M.state.agent_name or "nvim"
    M.send_user_message(
        string.format("[nvim-log:%s]\n%s\n[nvim-log-end:%s]", agent_name, log_content, agent_name)
    )
end

-- ============================================================
-- 发送消息（HTTP SSE 流式）
-- ============================================================
function M.send_user_message(content)
    local _ui     = require("vcp.ui")
    local _topics = require("vcp.topics")
    local _config = config

    local read_extra = resolve_nvim_read(content)

    local editor_path, editor_file_content = _ui.get_editor_file_content()
    local path_prefix = editor_path and ("[nvim-path:" .. editor_path .. "]\n") or ""
    local view_block  = (editor_path and editor_file_content)
        and ("[nvim-view]\n" .. editor_file_content .. "\n[nvim-view-end]\n") or ""

    local full_content = path_prefix .. content
    _topics.append_to_history(M.state.agent_id, M.state.topic_id, {
        role = "user", content = full_content, name = M.state.user_name,
    })
    _ui.append_user_message(full_content)

    local messages    = {}
    local nvim_prompt = _topics.load_nvim_system_prompt(M.state.agent_id)
    if nvim_prompt then
        table.insert(messages, { role = "system", content = nvim_prompt })
    else
        vim.notify("VCP: 未找到 nvim-config.json 或 systemPrompt 字段", vim.log.levels.WARN)
    end

    local depth   = _topics.load_context_depth(M.state.agent_id)
    local history = _topics.load_history_windowed(M.state.agent_id, M.state.topic_id, depth)
    for _, msg in ipairs(history) do
        if msg.role ~= "system" then
            table.insert(messages, { role = msg.role, content = msg.content or "" })
        end
    end

    if #messages > 0 then
        local last = messages[#messages]
        if last.role == "user" then
            if view_block ~= "" then last.content = last.content .. "\n" .. view_block end
            if read_extra ~= "" then last.content = last.content .. "\n" .. read_extra end
        end
    end

    local api_url = _config.api_url() .. "/v1/chat/completions"
    local vcp_key = _config.vcp_key()
    local effective_model = M.state.agent_model
    if not effective_model or effective_model == "" or effective_model == "default" then
        effective_model = _config.model()
    end
    if not effective_model or effective_model == "" or effective_model == "default" then
        effective_model = "claude-sonnet-4-6"
    end

    local req_body = {
        model    = effective_model,
        messages = messages,
        stream   = true,
        agentId  = M.state.agent_id,
        topicId  = M.state.topic_id,
    }

    local ok_enc, body_json = pcall(vim.fn.json_encode, req_body)
    if not ok_enc then
        vim.notify("VCP: JSON 编码失败: " .. tostring(body_json), vim.log.levels.ERROR)
        return
    end

    local tmp = vim.fn.tempname() .. ".json"
    local fh  = io.open(tmp, "w")
    if not fh then vim.notify("VCP: 无法创建临时文件", vim.log.levels.ERROR); return end
    fh:write(body_json); fh:close()

    local assistant_chunks = {}
    local stream_started   = false
    _ui.state.stream_job_id = nil

    local job_id = vim.fn.jobstart({
        "curl", "-sN", "-X", "POST",
        "-H", "Content-Type: application/json",
        "-H", "Authorization: Bearer " .. vcp_key,
        "--data-binary", "@" .. tmp,
        "--max-time", "120",
        api_url,
    }, {
        stdout_buffered = false,
        on_stdout = function(_, data, _)
            if _ui.state.stream_job_id == nil then _ui.state.stream_job_id = job_id end
            for _, line in ipairs(data) do
                line = line:gsub("^%s+", ""):gsub("%s+$", "")
                if not line:match("^data: ") then goto continue end
                local raw = line:sub(7)
                if raw == "[DONE]" then
                    _ui.state.stream_job_id = nil
                    local full_reply = table.concat(assistant_chunks, "")
                    if full_reply ~= "" then
                        topics.append_to_history(M.state.agent_id, M.state.topic_id, {
                            role = "assistant", content = full_reply, name = M.state.agent_name,
                        })
                        vim.schedule(function()
                            local buf = _ui.state.history_buf
                            if buf and vim.api.nvim_buf_is_valid(buf) then
                                vim.bo[buf].modifiable = true
                                local count = vim.api.nvim_buf_line_count(buf)
                                vim.api.nvim_buf_set_lines(buf, count, count, false, { "", "[reroll]" })
                                vim.bo[buf].modifiable = false
                            end
                        end)
                    end
                    os.remove(tmp)
                else
                    local ok2, parsed = pcall(vim.fn.json_decode, raw)
                    if ok2 and type(parsed) == "table" and parsed.choices then
                        local delta = parsed.choices[1] and parsed.choices[1].delta
                        local chunk = delta and delta.content
                        if type(chunk) == "string" and chunk ~= "" then
                            table.insert(assistant_chunks, chunk)
                            vim.schedule(function()
                                if not stream_started then
                                    stream_started = true
                                    _ui.begin_stream_message(M.state.agent_name)
                                end
                                _ui.stream_append(chunk)
                            end)
                        end
                    end
                end
                ::continue::
            end
        end,
        on_stderr = function(_, data, _)
            local msg = table.concat(data, "")
            if msg:gsub("%s", "") ~= "" then
                vim.schedule(function() vim.notify("VCP curl 错误: " .. msg, vim.log.levels.WARN) end)
            end
        end,
        on_exit = function(_, code, _)
            _ui.state.stream_job_id = nil
            if code ~= 0 then
                vim.schedule(function()
                    vim.notify("VCP: 请求失败 (curl exit " .. code .. ")", vim.log.levels.ERROR)
                end)
                pcall(os.remove, tmp)
            end
        end,
    })
end

return M
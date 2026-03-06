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

    -- 从 VCPChat settings.json 读取用户名
    local settings = require("vcp.utils").read_json(config.settings_path())
    if settings and settings.userName then
        M.state.user_name = settings.userName
    end

    vim.api.nvim_create_user_command("VCPAgent", M.select_agent, {})

    -- WebSocket 连接分布式工具节点（可选，不影响聊天发送）
    local ws_url = config.ws_url()
    if ws_url and ws_url ~= "" then
        websocket.connect(ws_url, config.vcp_key(), config.server_name())
    end
end

-- ============================================================
-- Agent 选择
-- ============================================================
function M.select_agent()
    -- 保证 config.setup() 已执行（防止 plugin/ 未加载时直接调用 :VCPAgent）
    if not config.get("data_root") or config.get("data_root") == "" then
        config.setup({})
    end
    local agent_list = topics.list_agents()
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
                local sel = action_state.get_selected_entry()
                actions.close(prompt_bufnr)
                M.state.agent_id    = sel.value.id
                M.state.agent_name  = sel.value.name
                M.state.agent_model = sel.value.model
                M.select_topic()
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
    pickers.new({}, {
        prompt_title = "VCP: 话题 [" .. M.state.agent_name .. "]  n:新建  x:删除",
        finder = finders.new_table({
            results = topic_list,
            entry_maker = function(e)
                return { value = e, display = e.name, ordinal = e.name }
            end,
        }),
        sorter = conf.generic_sorter({}),
        attach_mappings = function(prompt_bufnr, map)
            -- n: 新建话题
            map("n", "n", function()
                actions.close(prompt_bufnr)
                vim.ui.input({ prompt = "新话题名称: " }, function(name)
                    if name and name ~= "" then
                        M.activate_workspace(topics.create_topic(M.state.agent_id, name))
                    end
                end)
            end)
            -- x: 删除话题
            map("n", "x", function()
                local s = action_state.get_selected_entry()
                if s then
                    vim.ui.input({ prompt = '确认删除 "' .. s.value.name .. '"? (y/N): ' }, function(ans)
                        if ans and ans:lower() == "y" then
                            topics.delete_topic(M.state.agent_id, s.value.id)
                            actions.close(prompt_bufnr)
                            M.select_topic()
                        end
                    end)
                end
            end)
            -- Enter: 进入话题
            actions.select_default:replace(function()
                local s = action_state.get_selected_entry()
                actions.close(prompt_bufnr)
                if s then M.activate_workspace(s.value.id) end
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
-- 发送消息（HTTP SSE 流式）
-- ============================================================
function M.send_user_message(content)
    local _ui     = require("vcp.ui")
    local _topics = require("vcp.topics")
    local _config = config  -- 直接使用顶部已 require 的 config，避免重新加载丢失 setup 状态

    -- 获取当前编辑器打开的真实文件路径（使用 ui 的智能检测，跳过 NvimTree/VCP buffer）
    local editor_path, editor_file_content = _ui.get_editor_file_content()
    local path_prefix = ""
    if editor_path then
        path_prefix = "[nvim-path:" .. editor_path .. "]\n"
    end

    -- 构建 nvim-view 上下文块（将当前打开的文件内容打包进动态折叠上下文）
    local view_block = ""
    if editor_path and editor_file_content then
        view_block = "[nvim-view]\n" .. editor_file_content .. "\n[nvim-view-end]\n"
    end

    local full_content = path_prefix .. content

    -- 立即写入本地历史 & 更新 UI（用户消息）
    _topics.append_to_history(M.state.agent_id, M.state.topic_id, {
        role    = "user",
        content = full_content,
        name    = M.state.user_name,
    })
    _ui.append_user_message(full_content)

    -- 构建发送到 VCP 的完整消息列表（含历史）
    local history  = _topics.load_history(M.state.agent_id, M.state.topic_id)
    local messages = {}

    -- 注入 nvim 专属系统提示词（只从 nvim-config.json 读，不使用 config.json 的 systemPrompt）
    local nvim_prompt = _topics.load_nvim_system_prompt(M.state.agent_id)
    if nvim_prompt then
        table.insert(messages, { role = "system", content = nvim_prompt })
    else
        vim.notify("VCP: 未找到 nvim-config.json 或 systemPrompt 字段，将不注入系统提示词", vim.log.levels.WARN)
    end

    for _, msg in ipairs(history) do
        if msg.role ~= "system" then
            table.insert(messages, { role = msg.role, content = msg.content or "" })
        end
    end
    -- 将 nvim-view 上下文附加到最后一条 user 消息（动态折叠上下文）
    if view_block ~= "" and #messages > 0 then
        local last = messages[#messages]
        if last.role == "user" then
            last.content = last.content .. "\n" .. view_block
        end
    end

    -- 序列化请求体到临时文件（避免 shell 转义问题）
    local api_url = _config.api_url() .. "/v1/chat/completions"
    local vcp_key = _config.vcp_key()
    local model   = _config.model()

    -- 优先用 Agent 自身配置的 model，其次 config.model()，最后回退到 DefaultModel
    local effective_model = M.state.agent_model
    if not effective_model or effective_model == "" or effective_model == "default" then
        effective_model = model
    end
    if not effective_model or effective_model == "" or effective_model == "default" then
        effective_model = "claude-sonnet-4-6"  -- 兜底，与 Agent 默认 model 一致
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
    if not fh then
        vim.notify("VCP: 无法创建临时文件", vim.log.levels.ERROR)
        return
    end
    fh:write(body_json)
    fh:close()

    -- SSE 流式累积缓冲
    local assistant_chunks = {}
    local stream_started   = false  -- 是否已插入 assistant header

    vim.fn.jobstart({
        "curl", "-sN",
        "-X", "POST",
        "-H", "Content-Type: application/json",
        "-H", "Authorization: Bearer " .. vcp_key,
        "--data-binary", "@" .. tmp,
        "--max-time", "120",
        api_url,
    }, {
        stdout_buffered = false,

        on_stdout = function(_, data, _)
            for _, line in ipairs(data) do
                -- trim
                line = line:gsub("^%s+", ""):gsub("%s+$", "")
                if not line:match("^data: ") then goto continue end

                local raw = line:sub(7)

                if raw == "[DONE]" then
                    -- 流结束：把累积内容写入历史
                    local full_reply = table.concat(assistant_chunks, "")
                    if full_reply ~= "" then
                        topics.append_to_history(M.state.agent_id, M.state.topic_id, {
                            role    = "assistant",
                            content = full_reply,
                            name    = M.state.agent_name,
                        })
                    end
                    os.remove(tmp)
                else
                    local ok2, parsed = pcall(vim.fn.json_decode, raw)
                    if ok2 and type(parsed) == "table" and parsed.choices then
                        local delta = parsed.choices[1] and parsed.choices[1].delta
                        local chunk = delta and delta.content
                        if chunk and chunk ~= "" then
                            table.insert(assistant_chunks, chunk)
                            vim.schedule(function()
                                -- 首个 token：先插入 assistant header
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
                vim.schedule(function()
                    vim.notify("VCP curl 错误: " .. msg, vim.log.levels.WARN)
                end)
            end
        end,

        on_exit = function(_, code, _)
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

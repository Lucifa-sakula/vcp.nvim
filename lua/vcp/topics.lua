-- lua/vcp/topics.lua
local config = require("vcp.config")
local utils  = require("vcp.utils")
local M = {}

function M.list_agents()
    local agents_dir = config.agents_dir()
    local agents = {}
    local ok, entries = pcall(vim.fn.readdir, agents_dir)
    if not ok then return {} end
    for _, entry in ipairs(entries) do
        local agent_id = entry:match("^[_][Aa][Gg][Ee][Nn][Tt][_](.+)$")
        if agent_id then
            local config_path = agents_dir .. "/" .. entry .. "/config.json"
            local data = utils.read_json(config_path)
            if data then
                table.insert(agents, { id = agent_id, name = data.name or agent_id, model = data.model or "default" })
            end
        end
    end
    return agents
end

function M.list_topics(agent_id)
    local config_path = config.agent_config_path(agent_id)
    local data = utils.read_json(config_path)
    return data and data.topics or {}
end

-- 全量加载历史（用于本地渲染，不发送给模型）
function M.load_history(agent_id, topic_id)
    local history_path = config.topic_history_path(agent_id, topic_id)
    if vim.fn.filereadable(history_path) ~= 1 then return {} end
    return utils.read_json(history_path) or {}
end

-- 上下文窗口加载：只取最近 depth 轮 user+assistant 消息发给模型
-- system 消息由调用方单独注入，始终保留在头部，不计入深度
-- depth = nil 时退化为全量加载（向后兼容）
-- 对应 VCPChat 的 contextSanitizerDepth 机制
function M.load_history_windowed(agent_id, topic_id, depth)
    local history = M.load_history(agent_id, topic_id)
    if not depth or depth <= 0 then return history end

    -- 过滤掉 system 消息，只对 user/assistant 做窗口截断
    local non_system = {}
    for _, msg in ipairs(history) do
        if msg.role ~= "system" then
            table.insert(non_system, msg)
        end
    end

    -- 取最后 depth * 2 条（每轮 = 1 user + 1 assistant）
    local window_size = depth * 2
    local start_idx = math.max(1, #non_system - window_size + 1)
    local windowed = {}
    for i = start_idx, #non_system do
        table.insert(windowed, non_system[i])
    end
    return windowed
end

function M.create_topic(agent_id, name)
    local topic_id = "topic_" .. os.time()
    local config_path = config.agent_config_path(agent_id)
    local agent_data = utils.read_json(config_path) or {}
    agent_data.topics = agent_data.topics or {}
    table.insert(agent_data.topics, { id = topic_id, name = name, createdAt = os.time() * 1000 })
    utils.write_json(config_path, agent_data)
    local history_path = config.topic_history_path(agent_id, topic_id)
    vim.fn.mkdir(vim.fn.fnamemodify(history_path, ":h"), "p")
    utils.write_json(history_path, {})
    return topic_id
end

function M.append_to_history(agent_id, topic_id, msg)
    local path = config.topic_history_path(agent_id, topic_id)
    local history = utils.read_json(path) or {}
    local ts = os.time() * 1000
    local role = msg.role or "user"
    -- 对齐 VCPChat 的 id 格式：msg_{timestamp}_{role}_{random_hex}
    local entry = {
        id        = "msg_" .. tostring(ts) .. "_" .. role .. "_" .. utils.short_uuid(),
        role      = role,
        content   = msg.content or "",
        name      = msg.name,
        timestamp = ts,
        -- 对齐 VCPChat Schema：user 消息带 attachments，assistant 消息带 avatarUrl
        attachments = (role == "user") and {} or nil,
        avatarUrl   = (role == "assistant") and (msg.avatarUrl or nil) or nil,
    }
    table.insert(history, entry)
    utils.write_json(path, history)
end

-- ::time RAG：将 "YYYY-MM-DD" 字符串解析为当天 00:00:00 的 Unix 毫秒时间戳
local function date_to_ms(date_str)
    local y, m, d = date_str:match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
    if not y then return nil end
    -- os.time 需要 local time table
    return os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d),
                     hour = 0, min = 0, sec = 0 }) * 1000
end

-- ::time RAG：跨话题日期范围检索
-- date_start / date_end: "YYYY-MM-DD" 字符串（含首尾两天全天）
-- 返回：{ topic_id, topic_name, role, content, timestamp } 列表，全局时间升序
function M.search_all_topics_by_range(agent_id, date_start, date_end)
    local ts_start = date_to_ms(date_start)
    local ts_end   = date_to_ms(date_end)
    if not ts_start or not ts_end then
        vim.notify("VCPTimeRag: 日期格式错误，应为 YYYY-MM-DD", vim.log.levels.WARN)
        return {}
    end
    -- date_end 取当天末尾（+1天 -1ms）
    ts_end = ts_end + 86400 * 1000 - 1

    local topic_list = M.list_topics(agent_id)
    local all = {}
    for _, t in ipairs(topic_list) do
        local history = M.load_history(agent_id, t.id)
        for _, msg in ipairs(history) do
            if msg.role ~= "system" and type(msg.timestamp) == "number" then
                if msg.timestamp >= ts_start and msg.timestamp <= ts_end then
                    table.insert(all, {
                        topic_id   = t.id,
                        topic_name = t.name or t.id,
                        role       = msg.role,
                        content    = msg.content or "",
                        timestamp  = msg.timestamp,
                    })
                end
            end
        end
    end
    table.sort(all, function(a, b) return a.timestamp < b.timestamp end)
    return all
end

function M.delete_topic(agent_id, topic_id)
    local config_path = config.agent_config_path(agent_id)
    local agent_data = utils.read_json(config_path)
    if agent_data and agent_data.topics then
        local new_topics = {}
        for _, t in ipairs(agent_data.topics) do
            if t.id ~= topic_id then table.insert(new_topics, t) end
        end
        agent_data.topics = new_topics
        utils.write_json(config_path, agent_data)
    end
    local history_dir = config.userdata_dir() .. "/_Agent_" .. agent_id .. "/topics/" .. topic_id
    vim.fn.delete(history_dir, "rf")
    return true
end

-- 读取 nvim 专属系统提示词
-- nvim-config.json 格式：
--   { "systemPrompt": "...", "contextDepth": 20 }
-- contextDepth: 发给模型的最大对话轮数（nil = 全量）
function M.load_nvim_system_prompt(agent_id)
    local path = config.nvim_config_path(agent_id)
    local data = utils.read_json(path)
    if not data then return nil end
    local prompt = data.systemPrompt
    if type(prompt) ~= "string" or prompt == "" then return nil end
    return prompt
end

-- 读取 contextDepth 配置（发给模型的最大轮数）
function M.load_context_depth(agent_id)
    local path = config.nvim_config_path(agent_id)
    local data = utils.read_json(path)
    if not data then return nil end
    local depth = data.contextDepth
    if type(depth) == "number" and depth > 0 then return depth end
    return nil
end

return M

-- lua/vcp/topics.lua
local config = require("vcp.config")
local utils = require("vcp.utils")
local M = {}

function M.list_agents()
    local agents_dir = config.agents_dir()
    local agents = {}
    local ok, entries = pcall(vim.fn.readdir, agents_dir)
    if not ok then return {} end
    for _, entry in ipairs(entries) do
        local agent_id = entry:match("^_Agent_(.+)$")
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

function M.load_history(agent_id, topic_id)
    local history_path = config.topic_history_path(agent_id, topic_id)
    if vim.fn.filereadable(history_path) ~= 1 then return {} end
    return utils.read_json(history_path) or {}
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
    -- 构建 VCPChat 兼容消息结构
    local entry = {
        id        = tostring(os.time() * 1000) .. "-" .. tostring(math.random(1000, 9999)),
        role      = msg.role,
        content   = msg.content or "",
        name      = msg.name,
        timestamp = os.time() * 1000,
    }
    table.insert(history, entry)
    utils.write_json(path, history)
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
-- 只从 nvim-config.json 读取，不回退到 config.json
-- nvim-config.json 格式：{ "systemPrompt": "..." }
-- 返回字符串或 nil（文件不存在 / 字段缺失时返回 nil）
function M.load_nvim_system_prompt(agent_id)
    local path = config.nvim_config_path(agent_id)
    local data = utils.read_json(path)
    if not data then return nil end
    local prompt = data.systemPrompt
    if type(prompt) ~= "string" or prompt == "" then return nil end
    return prompt
end

return M
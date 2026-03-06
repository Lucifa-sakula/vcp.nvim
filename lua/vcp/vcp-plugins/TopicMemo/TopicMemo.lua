-- TopicMemo 插件 for VCP-Nvim
-- 提供话题管理功能

local M = {}

-- 默认配置
local config = {
    vcpchat_dir = os.getenv("VCPCHAT") or vim.env.VCPCHAT or ""
}

-- 初始化插件
function M.setup(user_config)
    if user_config then
        for k, v in pairs(user_config) do
            config[k] = v
        end
    end
    
    if config.vcpchat_dir == "" then
        print("[TopicMemo] 警告: VCPCHAT 目录未配置")
    end
    
    return M
end

-- 列出所有话题
function M.list_topics(args)
    local maid = args.maid
    
    if not maid then
        return nil, "缺少 maid 参数"
    end
    
    -- 查找Agent
    local agent_info = find_agent_info(maid)
    if not agent_info then
        return nil, "未找到Agent: " .. maid
    end
    
    -- 获取话题列表
    local topics = agent_info.topics or {}
    
    if #topics == 0 then
        return "该Agent暂无任何话题"
    end
    
    -- 格式化输出
    local result = string.format("## %s 的话题列表\n\n", agent_info.name)
    result = result .. string.format("共 %d 个话题：\n\n", #topics)
    
    for i, topic in ipairs(topics) do
        local created_at = format_date(topic.createdAt)
        local locked_tag = topic.locked and " 🔒" or ""
        result = result .. string.format("%d. **%s**%s\n", i, topic.name, locked_tag)
        result = result .. string.format("   - ID: `%s`\n", topic.id)
        result = result .. string.format("   - 创建时间: %s\n\n", created_at)
    end
    
    return result
end

-- 获取话题内容
function M.get_topic_content(args)
    local maid = args.maid
    local topic_id = args.topic_id or args.topicId
    
    if not maid then
        return nil, "缺少 maid 参数"
    end
    
    if not topic_id then
        return nil, "缺少 topic_id 参数"
    end
    
    -- 查找Agent
    local agent_info = find_agent_info(maid)
    if not agent_info then
        return nil, "未找到Agent: " .. maid
    end
    
    -- 查找话题
    local topic_info
    for _, topic in ipairs(agent_info.topics or {}) do
        if topic.id == topic_id then
            topic_info = topic
            break
        end
    end
    
    if not topic_info then
        return nil, "未找到ID为 " .. topic_id .. " 的话题"
    end
    
    -- 读取话题历史
    local history = read_topic_history(agent_info.uuid, topic_id)
    
    -- 获取用户名
    local user_name = get_user_name()
    
    -- 格式化输出
    local created_at = format_date(topic_info.createdAt)
    local result = string.format("## 话题：%s\n", topic_info.name)
    result = result .. string.format("创建时间：%s\n", created_at)
    result = result .. string.format("消息数量：%d 条\n\n", #history)
    result = result .. "---\n\n"
    
    for _, msg in ipairs(history) do
        if msg.role and msg.content then
            local speaker = msg.role == "user" and user_name or agent_info.name
            local clean_content = clean_html_content(msg.content)
            if clean_content ~= "" then
                result = result .. string.format("**%s**: %s\n\n", speaker, clean_content)
            end
        end
    end
    
    if #history == 0 then
        result = result .. "该话题暂无聊天记录。\n"
    end
    
    return result
end

-- 查找Agent信息
function find_agent_info(maid_name)
    local agents_dir = config.vcpchat_dir .. "/AppData/Agents"
    
    if vim.fn.isdirectory(agents_dir) == 0 then
        return nil
    end
    
    local agent_dirs = vim.fn.globpath(agents_dir, "*", 0, 1)
    
    for _, agent_dir in ipairs(agent_dirs) do
        local config_file = agent_dir .. "/config.json"
        if vim.fn.filereadable(config_file) == 1 then
            local content = vim.fn.readfile(config_file)
            local config_str = table.concat(content, "\n")
            local ok, agent_config = pcall(vim.fn.json_decode, config_str)
            if ok and agent_config.name and agent_config.name:find(maid_name) then
                return {
                    name = agent_config.name,
                    uuid = vim.fn.fnamemodify(agent_dir, ":t"),
                    topics = agent_config.topics or {}
                }
            end
        end
    end
    
    return nil
end

-- 读取话题历史
function read_topic_history(agent_uuid, topic_id)
    local history_file = config.vcpchat_dir .. "/AppData/UserData/" .. agent_uuid .. "/topics/" .. topic_id .. "/history.json"
    
    if vim.fn.filereadable(history_file) == 0 then
        return {}
    end
    
    local content = vim.fn.readfile(history_file)
    local history_str = table.concat(content, "\n")
    local ok, history_data = pcall(vim.fn.json_decode, history_str)
    
    if not ok then
        return {}
    end
    
    local messages = {}
    if type(history_data) == "table" then
        if history_data.messages then
            messages = history_data.messages
        elseif #history_data > 0 then
            messages = history_data
        end
    end
    
    return messages
end

-- 获取用户名
function get_user_name()
    local settings_file = config.vcpchat_dir .. "/AppData/settings.json"
    
    if vim.fn.filereadable(settings_file) == 1 then
        local content = vim.fn.readfile(settings_file)
        local settings_str = table.concat(content, "\n")
        local ok, settings = pcall(vim.fn.json_decode, settings_str)
        if ok and settings.userName then
            return settings.userName
        end
    end
    
    return "主人"
end

-- 清理HTML内容
function clean_html_content(html)
    if not html or type(html) ~= "string" then
        return ""
    end
    
    -- 移除脚本标签
    local text = html:gsub("<script[^>]*>.-</script>", " ")
    -- 移除样式标签
    text = text:gsub("<style[^>]*>.-</style>", " ")
    -- 移除其他HTML标签
    text = text:gsub("<[^>]+>", " ")
    -- 合并多余空白
    text = text:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    
    return text
end

-- 格式化日期
function format_date(date_str)
    if not date_str then
        return "未知时间"
    end
    
    -- 简单格式化，可以根据需要扩展
    return date_str
end

return M
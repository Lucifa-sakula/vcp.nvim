-- VCP 占位符管理器模块
-- 管理静态插件的占位符值，支持定时更新与主动推送
-- 版本: 1.0.0 (骨架)
-- 最后更新: 2026-02-11

local M = {}

-- 占位符存储
local placeholder_store = {
    values = {},           -- 占位符名 → 当前值
    plugins = {},          -- 插件名 → 占位符列表
    update_timestamps = {}, -- 占位符名 → 最后更新时间
    push_timer = nil,      -- 推送定时器
    push_interval = 30,    -- 推送间隔（秒）
    is_push_enabled = false -- 是否启用推送
}

-- 初始化占位符
function M.init_placeholder(placeholder_name, plugin_name)
    if not placeholder_store.values[placeholder_name] then
        placeholder_store.values[placeholder_name] = string.format("[插件 %s 加载中...]", plugin_name)
        placeholder_store.update_timestamps[placeholder_name] = os.time()
        
        -- 记录插件与占位符的关联
        if not placeholder_store.plugins[plugin_name] then
            placeholder_store.plugins[plugin_name] = {}
        end
        table.insert(placeholder_store.plugins[plugin_name], placeholder_name)
        
        return true
    end
    return false
end

-- 初始化插件占位符
function M.init_plugin_placeholders(plugin_info)
    if not plugin_info.manifest.systemPromptPlaceholders then
        return 0
    end
    
    local count = 0
    for _, placeholder_name in ipairs(plugin_info.manifest.systemPromptPlaceholders) do
        if M.init_placeholder(placeholder_name, plugin_info.name) then
            count = count + 1
        end
    end
    
    return count
end

-- 更新占位符值
function M.update_placeholder(placeholder_name, value, source)
    if not placeholder_name then
        return false, "占位符名不能为空"
    end
    
    local old_value = placeholder_store.values[placeholder_name]
    local new_value = tostring(value or "")
    
    placeholder_store.values[placeholder_name] = new_value
    placeholder_store.update_timestamps[placeholder_name] = os.time()
    
    -- 记录日志
    if source then
        local log_msg = string.format(
            "占位符更新: %s = %s (来源: %s)",
            placeholder_name,
            #new_value > 50 and new_value:sub(1, 50) .. "..." or new_value,
            source
        )
        if old_value ~= new_value then
            log_msg = log_msg .. string.format(" [变更: %s -> %s]", 
                #old_value > 20 and old_value:sub(1, 20) .. "..." or old_value,
                #new_value > 20 and new_value:sub(1, 20) .. "..." or new_value
            )
        end
        vim.notify(log_msg, vim.log.levels.INFO)
    end
    
    return true, new_value
end

-- 更新插件占位符（执行插件并更新）
function M.update_plugin_placeholders(plugin_info, process_module)
    if not plugin_info or not plugin_info.manifest.systemPromptPlaceholders then
        return false, "插件无占位符定义"
    end
    
    -- 如果没有提供 process_module，尝试动态加载
    if not process_module then
        process_module = require("vcp.process")
    end
    
    -- 执行插件
    process_module.execute(plugin_info, {}, function(result)
        if result.error then
            -- 执行失败，更新为错误状态
            for _, placeholder_name in ipairs(plugin_info.manifest.systemPromptPlaceholders) do
                M.update_placeholder(
                    placeholder_name,
                    string.format("[Error: %s]", result.error),
                    plugin_info.name
                )
            end
        else
            -- 执行成功，解析结果
            local placeholder_updates = {}
            
            -- 检查结果中是否有占位符键
            for _, placeholder_name in ipairs(plugin_info.manifest.systemPromptPlaceholders) do
                if result[placeholder_name] then
                    placeholder_updates[placeholder_name] = result[placeholder_name]
                end
            end
            
            -- 如果有明确的占位符更新
            if next(placeholder_updates) then
                for placeholder_name, value in pairs(placeholder_updates) do
                    M.update_placeholder(placeholder_name, value, plugin_info.name)
                end
            else
                -- 否则使用整个输出作为默认占位符值
                -- 假设第一个占位符接收完整输出
                if #plugin_info.manifest.systemPromptPlaceholders > 0 then
                    local first_placeholder = plugin_info.manifest.systemPromptPlaceholders[1]
                    local output_str = ""
                    
                    if result.output then
                        output_str = result.output
                    else
                        output_str = vim.inspect(result)
                    end
                    
                    M.update_placeholder(
                        first_placeholder,
                        output_str,
                        plugin_info.name
                    )
                end
            end
        end
    end)
    
    return true, "插件执行已启动"
end

-- 获取占位符值
function M.get_placeholder(placeholder_name)
    return placeholder_store.values[placeholder_name]
end

-- 获取所有占位符
function M.get_all_placeholders()
    return vim.deepcopy(placeholder_store.values)
end

-- 获取插件相关的占位符
function M.get_plugin_placeholders(plugin_name)
    if not placeholder_store.plugins[plugin_name] then
        return {}
    end
    
    local placeholders = {}
    for _, placeholder_name in ipairs(placeholder_store.plugins[plugin_name]) do
        placeholders[placeholder_name] = placeholder_store.values[placeholder_name]
    end
    
    return placeholders
end

-- 启动推送循环（定时向主服务器推送更新）
function M.start_push_loop(websocket_client, interval_seconds)
    if not websocket_client then
        return false, "需要 WebSocket 客户端"
    end
    
    interval_seconds = interval_seconds or placeholder_store.push_interval
    
    -- 停止现有的推送定时器
    if placeholder_store.push_timer then
        placeholder_store.push_timer:stop()
        placeholder_store.push_timer:close()
        placeholder_store.push_timer = nil
    end
    
    -- 创建新的推送定时器
    placeholder_store.push_timer = vim.loop.new_timer()
    placeholder_store.is_push_enabled = true
    
    local function push_update()
        if not websocket_client.is_connected or not websocket_client.is_connected() then
            vim.notify("占位符推送失败: WebSocket 未连接", vim.log.levels.WARN)
            return
        end
        
        local all_placeholders = M.get_all_placeholders()
        if next(all_placeholders) then
            local ok, err = websocket_client.send_placeholder_update(all_placeholders)
            if not ok then
                vim.notify(string.format("占位符推送失败: %s", err), vim.log.levels.ERROR)
            else
                -- 调试日志
                if placeholder_store.debug_mode then
                    print(string.format("[占位符推送] 已推送 %d 个占位符", #vim.tbl_keys(all_placeholders)))
                end
            end
        end
    end
    
    -- 立即推送一次
    push_update()
    
    -- 设置定时推送
    placeholder_store.push_timer:start(
        interval_seconds * 1000,
        interval_seconds * 1000,
        vim.schedule_wrap(push_update)
    )
    
    vim.notify(string.format("占位符推送已启动，间隔: %d秒", interval_seconds), vim.log.levels.INFO)
    return true
end

-- 停止推送循环
function M.stop_push_loop()
    if placeholder_store.push_timer then
        placeholder_store.push_timer:stop()
        placeholder_store.push_timer:close()
        placeholder_store.push_timer = nil
    end
    
    placeholder_store.is_push_enabled = false
    vim.notify("占位符推送已停止", vim.log.levels.INFO)
    return true
end

-- 手动触发推送
function M.trigger_push(websocket_client)
    if not websocket_client then
        return false, "需要 WebSocket 客户端"
    end
    
    local all_placeholders = M.get_all_placeholders()
    if next(all_placeholders) then
        local ok, err = websocket_client.send_placeholder_update(all_placeholders)
        if ok then
            vim.notify(string.format("手动推送成功: %d 个占位符", #vim.tbl_keys(all_placeholders)), vim.log.levels.INFO)
            return true
        else
            vim.notify(string.format("手动推送失败: %s", err), vim.log.levels.ERROR)
            return false, err
        end
    else
        vim.notify("无占位符可推送", vim.log.levels.WARN)
        return false, "无占位符"
    end
end

-- 设置推送间隔
function M.set_push_interval(interval_seconds)
    if interval_seconds and interval_seconds > 0 then
        placeholder_store.push_interval = interval_seconds
        return true
    end
    return false, "无效的间隔时间"
end

-- 启用/禁用调试模式
function M.set_debug_mode(enabled)
    placeholder_store.debug_mode = enabled
    return true
end

-- 获取统计信息
function M.get_stats()
    local placeholder_count = #vim.tbl_keys(placeholder_store.values)
    local plugin_count = #vim.tbl_keys(placeholder_store.plugins)
    
    local stats = {
        placeholder_count = placeholder_count,
        plugin_count = plugin_count,
        is_push_enabled = placeholder_store.is_push_enabled,
        push_interval = placeholder_store.push_interval,
        debug_mode = placeholder_store.debug_mode
    }
    
    -- 添加最近更新的占位符
    stats.recent_updates = {}
    for name, timestamp in pairs(placeholder_store.update_timestamps) do
        table.insert(stats.recent_updates, {
            name = name,
            timestamp = timestamp,
            value = placeholder_store.values[name],
            age_seconds = os.time() - timestamp
        })
    end
    
    -- 按时间排序
    table.sort(stats.recent_updates, function(a, b)
        return a.timestamp > b.timestamp
    end)
    
    -- 只保留最近10个
    if #stats.recent_updates > 10 then
        stats.recent_updates = { unpack(stats.recent_updates, 1, 10) }
    end
    
    return stats
end

-- 清理旧占位符
function M.cleanup_old_placeholders(max_age_days)
    max_age_days = max_age_days or 7 -- 默认7天
    
    local now = os.time()
    local max_age_seconds = max_age_days * 24 * 60 * 60
    local removed_count = 0
    
    for placeholder_name, timestamp in pairs(placeholder_store.update_timestamps) do
        if (now - timestamp) > max_age_seconds then
            -- 移除占位符
            placeholder_store.values[placeholder_name] = nil
            placeholder_store.update_timestamps[placeholder_name] = nil
            
            -- 从插件关联中移除
            for plugin_name, placeholders in pairs(placeholder_store.plugins) do
                for i, pname in ipairs(placeholders) do
                    if pname == placeholder_name then
                        table.remove(placeholders, i)
                        break
                    end
                end
                -- 如果插件没有占位符了，移除插件记录
                if #placeholders == 0 then
                    placeholder_store.plugins[plugin_name] = nil
                end
            end
            
            removed_count = removed_count + 1
        end
    end
    
    if removed_count > 0 then
        vim.notify(string.format("清理了 %d 个旧占位符", removed_count), vim.log.levels.INFO)
    end
    
    return removed_count
end

-- 测试功能
function M.test()
    -- 初始化测试占位符
    M.init_placeholder("test.temperature", "test-plugin")
    M.init_placeholder("test.humidity", "test-plugin")
    
    -- 更新占位符值
    M.update_placeholder("test.temperature", "23.5°C", "test")
    M.update_placeholder("test.humidity", "65%", "test")
    
    -- 获取值
    local temp = M.get_placeholder("test.temperature")
    local humidity = M.get_placeholder("test.humidity")
    
    print(string.format("测试占位符值: temperature=%s, humidity=%s", temp, humidity))
    
    -- 获取统计
    local stats = M.get_stats()
    print("占位符统计:", vim.inspect(stats))
    
    vim.notify("占位符管理器测试完成", vim.log.levels.INFO)
    return true
end

return M
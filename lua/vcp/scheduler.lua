-- VCP 定时任务调度器模块
-- 基于 vim.loop.new_timer() 实现 cron 表达式调度
-- 版本: 1.0.0 (骨架)
-- 最后更新: 2026-02-11

local M = {}

-- 任务状态
local TASK_STATE = {
    SCHEDULED = "scheduled",
    RUNNING = "running",
    COMPLETED = "completed",
    FAILED = "failed",
    CANCELLED = "cancelled"
}

-- 调度器状态
local scheduler_state = {
    tasks = {},           -- 所有任务
    timers = {},          -- 活动定时器
    is_running = false,   -- 调度器是否在运行
    next_task_id = 1      -- 下一个任务ID
}

-- 解析简易 cron 表达式 (支持格式: */30 * * * * *)
-- 返回下次执行的时间戳（秒）
local function parse_cron_expression(cron_expr, base_time)
    base_time = base_time or os.time()
    
    -- 简化处理：只支持固定间隔格式 "*/N * * * * *"
    local interval_match = cron_expr:match("^*/%s*(%d+)%s+%*%s+%*%s+%*%s+%*%s+%*$")
    if interval_match then
        local interval = tonumber(interval_match)
        if interval and interval > 0 then
            return base_time + interval
        end
    end
    
    -- 如果无法解析，返回默认值（60秒后）
    return base_time + 60
end

-- 创建新任务
function M.create_task(name, cron_expr, callback, data)
    local task_id = scheduler_state.next_task_id
    scheduler_state.next_task_id = scheduler_state.next_task_id + 1
    
    local next_run = parse_cron_expression(cron_expr)
    
    local task = {
        id = task_id,
        name = name,
        cron_expr = cron_expr,
        callback = callback,
        data = data or {},
        state = TASK_STATE.SCHEDULED,
        next_run = next_run,
        created_at = os.time(),
        last_run = nil,
        run_count = 0,
        error_count = 0,
        last_error = nil
    }
    
    scheduler_state.tasks[task_id] = task
    
    -- 如果调度器在运行，立即安排定时器
    if scheduler_state.is_running then
        M.schedule_task(task_id)
    end
    
    return task_id, task
end

-- 安排任务定时器
function M.schedule_task(task_id)
    local task = scheduler_state.tasks[task_id]
    if not task or task.state ~= TASK_STATE.SCHEDULED then
        return false
    end
    
    -- 计算延迟（秒）
    local now = os.time()
    local delay = math.max(0, task.next_run - now)
    
    if delay <= 0 then
        -- 立即执行
        M.execute_task(task_id)
        return true
    end
    
    -- 创建定时器
    local timer = vim.loop.new_timer()
    
    timer:start(
        delay * 1000, -- 转换为毫秒
        0,
        vim.schedule_wrap(function()
            timer:stop()
            timer:close()
            scheduler_state.timers[task_id] = nil
            M.execute_task(task_id)
        end)
    )
    
    scheduler_state.timers[task_id] = timer
    return true
end

-- 执行任务
function M.execute_task(task_id)
    local task = scheduler_state.tasks[task_id]
    if not task then
        return false
    end
    
    -- 更新任务状态
    task.state = TASK_STATE.RUNNING
    task.last_run = os.time()
    
    -- 执行回调
    local ok, err = pcall(function()
        task.callback(task.data, task)
    end)
    
    -- 更新执行统计
    task.run_count = task.run_count + 1
    
    if ok then
        task.state = TASK_STATE.COMPLETED
        task.last_error = nil
    else
        task.state = TASK_STATE.FAILED
        task.error_count = task.error_count + 1
        task.last_error = tostring(err)
        
        -- 记录错误日志
        vim.notify(string.format("任务执行失败: %s - %s", task.name, err), vim.log.levels.ERROR)
    end
    
    -- 如果是周期性任务，重新安排
    if task.cron_expr then
        task.next_run = parse_cron_expression(task.cron_expr, task.last_run)
        task.state = TASK_STATE.SCHEDULED
        
        -- 重新安排定时器
        if scheduler_state.is_running then
            M.schedule_task(task_id)
        end
    end
    
    return ok, err
end

-- 取消任务
function M.cancel_task(task_id)
    local task = scheduler_state.tasks[task_id]
    if not task then
        return false, "任务不存在"
    end
    
    -- 停止定时器
    local timer = scheduler_state.timers[task_id]
    if timer then
        timer:stop()
        timer:close()
        scheduler_state.timers[task_id] = nil
    end
    
    -- 更新任务状态
    if task.state == TASK_STATE.RUNNING then
        -- 注意：无法中断正在运行的任务
        task.state = TASK_STATE.CANCELLED
    else
        task.state = TASK_STATE.CANCELLED
    end
    
    return true
end

-- 启动调度器
function M.start()
    if scheduler_state.is_running then
        return false, "调度器已在运行"
    end
    
    scheduler_state.is_running = true
    
    -- 安排所有计划中的任务
    for task_id, task in pairs(scheduler_state.tasks) do
        if task.state == TASK_STATE.SCHEDULED then
            M.schedule_task(task_id)
        end
    end
    
    vim.notify("VCP 调度器已启动", vim.log.levels.INFO)
    return true
end

-- 停止调度器
function M.stop()
    if not scheduler_state.is_running then
        return false, "调度器未运行"
    end
    
    scheduler_state.is_running = false
    
    -- 停止所有定时器
    for task_id, timer in pairs(scheduler_state.timers) do
        timer:stop()
        timer:close()
    end
    
    scheduler_state.timers = {}
    
    vim.notify("VCP 调度器已停止", vim.log.levels.INFO)
    return true
end

-- 获取任务信息
function M.get_task(task_id)
    return scheduler_state.tasks[task_id]
end

-- 列出所有任务
function M.list_tasks(filter_state)
    local tasks = {}
    
    for task_id, task in pairs(scheduler_state.tasks) do
        if not filter_state or task.state == filter_state then
            tasks[task_id] = {
                id = task_id,
                name = task.name,
                state = task.state,
                next_run = task.next_run,
                last_run = task.last_run,
                run_count = task.run_count,
                error_count = task.error_count,
                last_error = task.last_error
            }
        end
    end
    
    return tasks
end

-- 清除已完成/失败的任务
function M.cleanup_tasks(max_age_seconds)
    max_age_seconds = max_age_seconds or 3600 -- 默认1小时
    
    local now = os.time()
    local removed_count = 0
    
    for task_id, task in pairs(scheduler_state.tasks) do
        local should_remove = false
        
        if task.state == TASK_STATE.COMPLETED or task.state == TASK_STATE.FAILED then
            -- 检查任务是否过期
            if task.last_run and (now - task.last_run) > max_age_seconds then
                should_remove = true
            end
        elseif task.state == TASK_STATE.CANCELLED then
            -- 已取消的任务立即清理
            should_remove = true
        end
        
        if should_remove then
            -- 确保定时器已停止
            local timer = scheduler_state.timers[task_id]
            if timer then
                timer:stop()
                timer:close()
                scheduler_state.timers[task_id] = nil
            end
            
            scheduler_state.tasks[task_id] = nil
            removed_count = removed_count + 1
        end
    end
    
    return removed_count
end

-- 为静态插件创建任务
function M.create_static_plugin_task(plugin_info, placeholder_manager)
    if not plugin_info.manifest.refreshIntervalCron then
        return nil, "静态插件缺少 refreshIntervalCron 配置"
    end
    
    local task_name = string.format("static-plugin-%s", plugin_info.name)
    
    local task_id, task = M.create_task(
        task_name,
        plugin_info.manifest.refreshIntervalCron,
        function(data, task_info)
            -- 执行静态插件更新逻辑
            if placeholder_manager and placeholder_manager.update_plugin_placeholders then
                placeholder_manager.update_plugin_placeholders(plugin_info)
            end
        end,
        {
            plugin_name = plugin_info.name,
            plugin_type = "static"
        }
    )
    
    return task_id, task
end

-- 测试功能
function M.test()
    -- 创建测试任务：每10秒执行一次
    local test_task_id = M.create_task(
        "测试任务",
        "*/10 * * * * *",
        function(data)
            print(string.format("[测试任务] 执行时间: %s", os.date("%H:%M:%S")))
        end
    )
    
    -- 启动调度器
    M.start()
    
    vim.notify("调度器测试已启动，10秒后会有输出", vim.log.levels.INFO)
    
    -- 10秒后停止测试
    vim.defer_fn(function()
        M.stop()
        M.cancel_task(test_task_id)
        vim.notify("调度器测试完成", vim.log.levels.INFO)
    end, 15000) -- 15秒后停止
    
    return test_task_id
end

return M
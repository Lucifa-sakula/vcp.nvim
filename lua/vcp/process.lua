-- VCP 子进程执行器模块
-- 基于 vim.fn.jobstart 执行跨语言插件 (Python, Node.js, Shell 等)
-- 版本: 1.0.0 (骨架)
-- 最后更新: 2026-02-11

local M = {}

-- 正在执行的作业表
local active_jobs = {}

-- 合并环境变量
local function merge_env(plugin_env, base_path)
    local env = {}
    
    -- 1. 继承当前进程环境
    for k, v in pairs(vim.fn.environ()) do
        env[k] = v
    end
    
    -- 2. 添加插件配置的环境变量
    if plugin_env then
        for k, v in pairs(plugin_env) do
            env[k] = v
        end
    end
    
    -- 3. 添加项目基础路径
    if base_path then
        env.PROJECT_BASE_PATH = base_path
        env.PLUGIN_BASE_PATH = base_path
    end
    
    return env
end

-- 构建命令表 (vim.fn.jobstart 要求的格式)
local function build_command_table(plugin_info, args)
    local cmd_tbl = {}
    
    -- 1. 检查 entryPoint.command
    if not plugin_info.manifest.entryPoint or not plugin_info.manifest.entryPoint.command then
        return nil, "插件 manifest 缺少 entryPoint.command 字段"
    end
    
    local entry_point = plugin_info.manifest.entryPoint.command
    
    -- 2. 分割命令和参数
    if type(entry_point) == "string" then
        -- 简单字符串命令
        for part in entry_point:gmatch("%S+") do
            table.insert(cmd_tbl, part)
        end
    elseif type(entry_point) == "table" then
        -- 已经是数组格式
        cmd_tbl = vim.deepcopy(entry_point)
    else
        return nil, "entryPoint.command 必须是字符串或数组"
    end
    
    -- 3. 如果插件有额外参数，添加到命令末尾
    if args and type(args) == "table" and args._command_args then
        for _, arg in ipairs(args._command_args) do
            table.insert(cmd_tbl, arg)
        end
    end
    
    return cmd_tbl, nil
end

-- 执行插件 (主入口)
function M.execute(plugin_info, args, callback, timeout_ms)
    timeout_ms = timeout_ms or 30000 -- 默认30秒超时
    
    -- 1. 构建命令
    local cmd_tbl, err = build_command_table(plugin_info, args)
    if not cmd_tbl then
        callback({ error = err })
        return nil
    end
    
    -- 2. 合并环境变量
    local env = merge_env(plugin_info.config, plugin_info.base_path)
    
    -- 3. 准备作业选项
    local job_opts = {
        cwd = plugin_info.base_path,
        env = env,
        stdout_buffered = true,
        stderr_buffered = true,
        on_stdout = function(_, data)
            -- 累积 stdout 数据
            if not plugin_info._stdout then
                plugin_info._stdout = {}
            end
            for _, line in ipairs(data) do
                if line ~= "" then
                    table.insert(plugin_info._stdout, line)
                end
            end
        end,
        on_stderr = function(_, data)
            -- 累积 stderr 数据
            if not plugin_info._stderr then
                plugin_info._stderr = {}
            end
            for _, line in ipairs(data) do
                if line ~= "" then
                    table.insert(plugin_info._stderr, line)
                end
            end
        end,
        on_exit = function(_, exit_code)
            -- 清理作业记录
            if plugin_info._job_id then
                active_jobs[plugin_info._job_id] = nil
                plugin_info._job_id = nil
            end
            
            -- 清理超时定时器
            if plugin_info._timeout_timer then
                plugin_info._timeout_timer:stop()
                plugin_info._timeout_timer:close()
                plugin_info._timeout_timer = nil
            end
            
            -- 处理结果
            local stdout = table.concat(plugin_info._stdout or {}, "\n")
            local stderr = table.concat(plugin_info._stderr or {}, "\n")
            
            plugin_info._stdout = nil
            plugin_info._stderr = nil
            
            if exit_code == 0 then
                -- 成功，尝试解析 JSON 输出
                local result = {}
                local ok, parsed = pcall(vim.json.decode, stdout)
                if ok and type(parsed) == "table" then
                    result = parsed
                else
                    -- 非 JSON 输出，返回原始文本
                    result = { output = stdout }
                end
                callback(result)
            else
                -- 失败
                callback({
                    error = string.format("进程退出码 %d", exit_code),
                    stderr = stderr,
                    stdout = stdout
                })
            end
        end
    }
    
    -- 4. 启动作业
    local job_id = vim.fn.jobstart(cmd_tbl, job_opts)
    if job_id <= 0 then
        callback({ error = string.format("启动作业失败，错误码: %d", job_id) })
        return nil
    end
    
    -- 5. 记录作业信息
    plugin_info._job_id = job_id
    plugin_info._stdout = {}
    plugin_info._stderr = {}
    active_jobs[job_id] = {
        plugin = plugin_info,
        start_time = os.time(),
        timeout_ms = timeout_ms
    }
    
    -- 6. 如果有输入参数，发送到 stdin
    if args then
        -- 移除内部参数
        local send_args = vim.deepcopy(args)
        send_args._command_args = nil
        
        if next(send_args) ~= nil then
            local json_input = vim.json.encode(send_args)
            vim.fn.chansend(job_id, { json_input })
        end
        vim.fn.chanclose(job_id, "stdin")
    end
    
    -- 7. 设置超时定时器
    plugin_info._timeout_timer = vim.loop.new_timer()
    plugin_info._timeout_timer:start(
        timeout_ms,
        0,
        vim.schedule_wrap(function()
            if plugin_info._job_id then
                vim.fn.jobstop(plugin_info._job_id)
                callback({
                    error = string.format("执行超时 (%dms)", timeout_ms),
                    timed_out = true
                })
            end
        end)
    )
    
    return job_id
end

-- 取消正在执行的作业
function M.cancel(job_id)
    if not job_id or job_id <= 0 then
        return false, "无效的作业 ID"
    end
    
    if active_jobs[job_id] then
        vim.fn.jobstop(job_id)
        active_jobs[job_id] = nil
        return true
    end
    
    return false, "作业不存在或已结束"
end

-- 获取作业状态
function M.get_job_status(job_id)
    if not job_id or job_id <= 0 then
        return { status = "invalid", error = "无效的作业 ID" }
    end
    
    if active_jobs[job_id] then
        local job_info = active_jobs[job_id]
        return {
            status = "running",
            plugin_name = job_info.plugin.name,
            start_time = job_info.start_time,
            elapsed = os.time() - job_info.start_time,
            timeout_ms = job_info.timeout_ms
        }
    end
    
    -- 检查作业是否还存在
    local job_status = vim.fn.jobwait({ job_id }, 0)
    if job_status[1] == -1 then
        return { status = "not_found" }
    elseif job_status[1] == -2 then
        return { status = "timeout" }
    elseif job_status[1] == -3 then
        return { status = "interrupted" }
    else
        return { status = "finished", exit_code = job_status[1] }
    end
end

-- 列出所有活动作业
function M.list_active_jobs()
    local jobs = {}
    for job_id, job_info in pairs(active_jobs) do
        jobs[job_id] = {
            plugin_name = job_info.plugin.name,
            start_time = job_info.start_time,
            elapsed = os.time() - job_info.start_time,
            timeout_ms = job_info.timeout_ms
        }
    end
    return jobs
end

-- 测试执行 (开发用)
function M.test_execute()
    -- 模拟插件信息
    local test_plugin = {
        name = "test-plugin",
        base_path = "/tmp",
        manifest = {
            entryPoint = {
                command = { "python3", "-c", "import json; import sys; data=json.load(sys.stdin); print(json.dumps({'result': data.get('input', 'no input') * 2}))" }
            }
        },
        config = {}
    }
    
    M.execute(test_plugin, { input = 21 }, function(result)
        print("测试执行结果:", vim.inspect(result))
    end, 5000)
end

return M
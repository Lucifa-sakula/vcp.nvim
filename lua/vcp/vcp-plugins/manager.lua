-- VCP 插件管理器
local M = {}

local loaded_plugins = {}

-- 加载所有插件
function M.load_all_plugins(plugin_dir)
    local plugin_dirs = vim.fn.globpath(plugin_dir, "*", 0, 1)
    for _, dir in ipairs(plugin_dirs) do
        if vim.fn.isdirectory(dir) == 1 then
            local plugin_name = vim.fn.fnamemodify(dir, ":t")
            M.load_plugin(dir, plugin_name)
        end
    end
end

-- 判断是否为外部进程类型插件
-- synchronous / service / hybridservice → 走子进程
-- lua / static → 走 Lua dofile（或调度器）
local function is_process_type(plugin_type)
    return plugin_type == "synchronous"
        or plugin_type == "service"
        or plugin_type == "hybridservice"
end

-- 加载单个插件
-- 规范：
--   外部进程类型（synchronous/service/hybridservice）：不 dofile，记录 manifest 信息
--   lua 类型：主文件必须与插件目录同名，例如 TopicMemo/TopicMemo.lua
function M.load_plugin(plugin_path, plugin_name)
    if loaded_plugins[plugin_name] then
        return loaded_plugins[plugin_name]
    end

    -- 读取 manifest 判断插件类型
    local loader = require("vcp.vcp-plugins.loader")
    local cfg = loader.load_plugin_config(plugin_path)
    local manifest = cfg.manifest

    local plugin_type = manifest and manifest.pluginType or "lua"

    if is_process_type(plugin_type) then
        -- 外部进程插件：不 dofile，记录 manifest 供 invoke 时走 process.lua
        loaded_plugins[plugin_name] = {
            _type     = plugin_type,
            _path     = plugin_path,
            _manifest = manifest,
        }
        vim.notify(
            string.format("[VCP] 插件 %s (%s) 已注册（外部进程: %s）",
                plugin_name, plugin_type,
                manifest and manifest.entryPoint and manifest.entryPoint.command or "?"),
            vim.log.levels.INFO
        )
        return loaded_plugins[plugin_name]
    end

    -- lua 类型：找与目录同名的 .lua 文件
    local main_file = plugin_path .. "/" .. plugin_name .. ".lua"
    if vim.fn.filereadable(main_file) == 1 then
        local ok, plugin = pcall(dofile, main_file)
        if ok then
            if type(plugin) ~= "table" then
                plugin = { _raw = plugin }
            end
            plugin._type     = "lua"
            plugin._path     = plugin_path
            plugin._manifest = manifest
            loaded_plugins[plugin_name] = plugin
            vim.notify(string.format("[VCP] 插件 %s (lua) 加载成功", plugin_name), vim.log.levels.INFO)
            return plugin
        else
            vim.notify(string.format("[VCP] 插件 %s 加载失败: %s", plugin_name, tostring(plugin)), vim.log.levels.ERROR)
        end
    else
        vim.notify(string.format("[VCP] 插件 %s 缺少主文件: %s", plugin_name, main_file), vim.log.levels.WARN)
    end
    return nil
end

-- 获取已加载的插件
function M.get_plugin(plugin_name)
    return loaded_plugins[plugin_name]
end

-- 调用插件命令
-- lua 类型：直接调用 plugin[command](args)
-- 外部进程类型：通过 process.lua 执行 entryPoint.command 定义的二进制/脚本
function M.invoke_plugin(plugin_name, command, args)
    local plugin = loaded_plugins[plugin_name]
    if not plugin then
        return nil, "插件未加载: " .. plugin_name
    end

    local ptype = plugin._type or "lua"

    if is_process_type(ptype) then
        local process  = require("vcp.process")
        local manifest = plugin._manifest or {}
        local plugin_info = {
            base_path  = plugin._path,
            entryPoint = manifest.entryPoint or {},
            config     = {},
        }
        -- 将 command 注入 args（部分插件通过 args.command 区分子命令）
        local invoke_args = vim.tbl_extend("force", args or {}, { command = command })

        local result = nil
        local done   = false
        process.execute(plugin_info, invoke_args, function(res)
            result = res
            done   = true
        end)

        -- 同步等待（适合短时任务；长时任务建议改为异步回调）
        local timeout_ms = (manifest.communication and manifest.communication.timeout) or 30000
        vim.wait(timeout_ms, function() return done end, 10)

        if not done then
            return nil, "插件调用超时: " .. plugin_name
        end
        return result, nil
    end

    -- lua 类型：直接调用
    if plugin[command] then
        return plugin[command](args)
    else
        return nil, "插件不支持命令: " .. command
    end
end

return M
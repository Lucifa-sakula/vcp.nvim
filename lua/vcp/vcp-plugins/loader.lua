-- VCP 插件加载器
-- 负责解析插件 manifest 和配置
local M = {}

-- 通用字符串 trim（Lua 标准库无此方法）
local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

-- 加载插件配置（manifest.json + config.env）
function M.load_plugin_config(plugin_path)
    local manifest_path = plugin_path .. "/plugin-manifest.json"
    local config_path   = plugin_path .. "/config.env"

    local config = {}

    -- 读取 plugin-manifest.json
    if vim.fn.filereadable(manifest_path) == 1 then
        local manifest_content = vim.fn.readfile(manifest_path)
        local manifest_str = table.concat(manifest_content, "\n")
        local ok, manifest = pcall(vim.json.decode, manifest_str)
        if ok then
            config.manifest = manifest
        else
            vim.notify("[VCP Loader] manifest 解析失败: " .. manifest_path, vim.log.levels.WARN)
        end
    end

    -- 读取 config.env
    if vim.fn.filereadable(config_path) == 1 then
        local env_content = vim.fn.readfile(config_path)
        for _, line in ipairs(env_content) do
            -- 跳过注释和空行
            if not line:match("^%s*#") and line:find("=") then
                local key, value = line:match("^([^=]+)=(.*)$")
                if key and value then
                    config[trim(key)] = trim(value)
                end
            end
        end
    end

    return config
end

-- 验证插件兼容性
-- 支持 lua / service / hybridservice 三种类型
function M.check_compatibility(plugin_manifest)
    if not plugin_manifest then
        return false, "缺少 manifest"
    end

    if not plugin_manifest.name then
        return false, "插件缺少 name 字段"
    end

    if not plugin_manifest.pluginType then
        return false, "插件缺少 pluginType 字段"
    end

    local supported = { lua = true, service = true, hybridservice = true }
    if not supported[plugin_manifest.pluginType] then
        return false, "不支持的插件类型: " .. plugin_manifest.pluginType
    end

    return true
end

-- 获取插件命令列表
function M.get_plugin_commands(plugin_manifest)
    if not plugin_manifest or not plugin_manifest.capabilities then
        return {}
    end

    local commands = {}
    if plugin_manifest.capabilities.invocationCommands then
        for _, cmd in ipairs(plugin_manifest.capabilities.invocationCommands) do
            table.insert(commands, {
                identifier  = cmd.commandIdentifier,
                description = cmd.description
            })
        end
    end

    return commands
end

return M
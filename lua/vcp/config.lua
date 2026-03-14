-- lua/vcp/config.lua
local M = {}

M.config = {
    ws_url      = nil,
    api_url     = nil,
    vcp_key     = nil,
    data_root   = nil,
    agent_id    = nil,
    model       = "default",
    server_name = "vcp-nvim",
    user_name   = "User",
    log_level   = "info",
    connection_timeout = 30,
    debug_mode  = false,
}

local function load_env_file()
    local source = debug.getinfo(1, "S").source
    local current_file = source:gsub("^@", ""):gsub("^=", "")
    local project_root = current_file:gsub("/lua/vcp/config%.lua$", ""):gsub("/lua/config%.lua$", "")
    local env_path = project_root .. "/config.env"
    if vim.fn.filereadable(env_path) == 1 then
        local env_data = {}
        for line in io.lines(env_path) do
            if not line:match("^#") and line:find("=") then
                local key, val = line:match("^(.-)=(.*)$")
                if key and val then
                    key = key:gsub("%s+", "")
                    val = val:gsub("^%s+", ""):gsub("%s+$", "")
                    val = val:gsub("^[\"'](.-)[\"']$", "%1")
                    env_data[key] = val
                end
            end
        end
        return env_data
    end
    return {}
end

function M.setup(opts)
    opts = opts or {}
    local env = load_env_file()
    M.config.api_url     = env.VCP_API_URL    or opts.api_url     or "http://127.0.0.1:6005"
    M.config.ws_url      = env.VCP_WS_URL     or opts.ws_url      or "ws://127.0.0.1:6007"
    M.config.vcp_key     = env.VCP_KEY        or opts.vcp_key     or ""
    M.config.data_root   = env.VCP_DATA_ROOT  or opts.data_root   or vim.env.VCPCHAT or ""
    M.config.agent_id    = env.AGENT_ID       or opts.agent_id
    M.config.model       = env.MODEL          or opts.model       or "default"
    M.config.server_name = env.SERVER_NAME    or opts.server_name or "vcp-nvim"
    M.config.user_name   = env.USER_NAME      or opts.user_name   or "User"
    M.config.log_level   = env.LOG_LEVEL      or opts.log_level   or "info"
    M.config.debug_mode  = (env.DEBUG_MODE == "true") or opts.debug_mode or false
    M.config.connection_timeout = tonumber(env.CONNECTION_TIMEOUT) or opts.connection_timeout or 30
end

function M.get(key)       return M.config[key] end
function M.api_url()      return M.config.api_url end
function M.ws_url()       return M.config.ws_url end
function M.vcp_key()      return M.config.vcp_key end
function M.server_name()  return M.config.server_name end
function M.user_name()    return M.config.user_name end
function M.model()        return M.config.model end

function M.agents_dir()
    local root = M.config.data_root or ""
    if root == "" then
        vim.notify("VCP: VCP_DATA_ROOT 未配置，请检查 config.env", vim.log.levels.ERROR)
        return "/tmp/vcp_invalid"
    end
    return root .. "/AppData/Agents"
end
function M.userdata_dir()
    local root = M.config.data_root or ""
    if root == "" then return "/tmp/vcp_invalid" end
    return root .. "/AppData/UserData"
end
function M.settings_path()
    local root = M.config.data_root or ""
    if root == "" then return "/tmp/vcp_invalid/settings.json" end
    return root .. "/AppData/settings.json"
end
-- 在 agents_dir 下找 agent_id 对应的实际目录前缀（兼容 _Agent_ / _agent_ / _AGENT_）
local function find_agent_dir(agent_id)
    local base = M.agents_dir()
    local prefixes = { "_Agent_", "_agent_", "_AGENT_" }
    for _, prefix in ipairs(prefixes) do
        local candidate = base .. "/" .. prefix .. agent_id
        if vim.fn.isdirectory(candidate) == 1 then
            return candidate
        end
    end
    -- fallback：返回默认路径（目录可能尚未创建，如 create_topic 场景）
    return base .. "/_Agent_" .. agent_id
end

local function find_userdata_agent_dir(agent_id)
    local base = M.userdata_dir()
    local prefixes = { "_Agent_", "_agent_", "_AGENT_" }
    for _, prefix in ipairs(prefixes) do
        local candidate = base .. "/" .. prefix .. agent_id
        if vim.fn.isdirectory(candidate) == 1 then
            return candidate
        end
    end
    return base .. "/_Agent_" .. agent_id
end

function M.agent_config_path(agent_id)
    return find_agent_dir(agent_id) .. "/config.json"
end

-- nvim 专属配置文件路径（提示词从这里读，不使用 config.json 的 systemPrompt）
function M.nvim_config_path(agent_id)
    return find_agent_dir(agent_id) .. "/nvim-config.json"
end
function M.topic_history_path(agent_id, topic_id)
    return find_userdata_agent_dir(agent_id) .. "/topics/" .. topic_id .. "/history.json"
end

return M

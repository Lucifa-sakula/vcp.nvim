-- provider.lua (增强版 - 从配置读取 WS URL)
local config = require("vcp.config")
local topics = require("vcp.topics")
local M = {}

-- VCP Server 的 WebSocket 地址（从配置读取）
function M.get_url(opts)
  return config.get("ws_url")
end

-- HTTP Headers
function M.get_headers()
  return {
    ["Content-Type"] = "application/json",
    ["X-VCP-Client"] = "neovim"
  }
end

-- 获取 Agent 列表作为模型列表
function M.get_models(headers)
  local agents = topics.list_agents()
  local models = {}
  
  for _, agent in ipairs(agents) do
    table.insert(models, {
      id = agent.id,
      name = string.format("%s (%s)", agent.name, agent.model),
      agent_id = agent.id,
      model = agent.model
    })
  end
  
  return models
end

-- 准备发送给 VCP Server 的请求体
function M.prepare_input(inputs, opts)
  local state = require("vcp").get_state()
  
  -- CopilotChat 的 inputs 已经是消息数组，直接使用
  return {
    messages = inputs,
    agent_id = state.agent_id,
    topic_id = state.topic_id,
    model = opts.model,
    temperature = opts.temperature or 0.7,
    stream = true
  }
end

-- 处理来自 VCP Server 的响应
function M.prepare_output(output, opts)
  if output.error then
    return { error = output.error }
  end
  
  -- 响应内容可能在 content 或 message 字段
  return {
    content = output.content or output.message,
    usage = output.usage,
    finish_reason = output.finish_reason
  }
end

-- 保存消息历史（在 CopilotChat 收到最终响应后调用）
function M.save_history(agent_id, topic_id, message)
    topics.append_message(agent_id, topic_id, message)
end

return M
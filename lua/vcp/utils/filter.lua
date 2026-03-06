-- utils/filter.lua
local M = {}

-- 移除所有 HTML 标签，保留内容
function M.strip_all_tags(content)
  if not content then return "" end
  
  -- 1. 先移除 script/style 块（及其内容）
  content = content:gsub("<script[^>]*>.-</script>", "")
  content = content:gsub("<style[^>]*>.-</style>", "")
  
  -- 2. 移除所有 HTML 标签
  content = content:gsub("<[^>]+>", " ")
  
  -- 3. 解码 HTML 实体
  content = content:gsub("&nbsp;", " ")
  content = content:gsub("&lt;", "<")
  content = content:gsub("&gt;", ">")
  content = content:gsub("&amp;", "&")
  content = content:gsub("&quot;", '"')
  
  -- 4. 清理空白
  content = content:gsub("%s+", " ")
  content = content:gsub("^%s+", "")
  content = content:gsub("%s+$", "")
  
  return content
end

-- 移除工具调用块
function M.strip_tool_blocks(content)
  if not content then return "" end
  
  content = content:gsub("<<<%[TOOL_REQUEST%]>>>.-<<<%[END_TOOL_REQUEST%]>>>", "")
  content = content:gsub("<<<%[TOOL_EXECUTE%]>>>.-<<<%[END_TOOL_EXECUTE%]>>>", "")
  content = content:gsub("<<<%[TOOL_RESULT%]>>>.-<<<%[END_TOOL_RESULT%]>>>", "")
  return content
end

-- 移除方括号工具标记
function M.strip_bracket_tools(content)
  if not content then return "" end
  return content:gsub("%[[^%]]+%]", "")
end

-- 完整过滤流程（历史预览用）
function M.filter_for_preview(content)
  if not content then return "" end
  
  -- 1. 移除工具块
  content = M.strip_tool_blocks(content)
  
  -- 2. 移除方括号工具
  content = M.strip_bracket_tools(content)
  
  -- 3. 只提取 p/div 文本
  local result = {}
  
  -- 匹配 <p>...</p>
  for text in content:gmatch("<p[^>]*>(.-)</p>") do
    text = M.strip_all_tags(text)
    if #text > 0 then
      table.insert(result, text)
    end
  end
  
  -- 匹配 <div>...</div>
  for text in content:gmatch("<div[^>]*>(.-)</div>") do
    text = M.strip_all_tags(text)
    if #text > 0 then
      table.insert(result, text)
    end
  end
  
  -- 4. 兜底：如果没有 p/div，清理所有标签
  if #result == 0 then
    local clean = M.strip_all_tags(content)
    if #clean > 0 then
      table.insert(result, clean)
    end
  end
  
  -- 5. 最终清理
  content = table.concat(result, " ")
  content = content:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  
  return content
end

return M
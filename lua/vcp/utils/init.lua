-- utils/init.lua
local M = {}

function M.read_json(path)
  if vim.fn.filereadable(path) ~= 1 then
    return nil
  end
  
  local content = table.concat(vim.fn.readfile(path), "\n")
  local ok, data = pcall(vim.fn.json_decode, content)
  
  if ok then
    return data
  else
    vim.notify("VCP: JSON parse failed: " .. path, vim.log.levels.ERROR)
    return nil
  end
end

function M.write_json(path, data)
  local dir = vim.fn.fnamemodify(path, ":h")
  vim.fn.mkdir(dir, "p")

  local ok_enc, content = pcall(vim.fn.json_encode, data)
  if not ok_enc then return false end

  -- 对齐 VCPChat 的 spaces:2 风格，输出带缩进的 pretty JSON
  -- vim.fn.json_encode 输出压缩格式，用简单的后处理插入换行与缩进
  local pretty = content
    :gsub("{", "{\n")
    :gsub("}", "\n}")
    :gsub("%[", "[\n")
    :gsub("%]", "\n]")
    :gsub(",", ",\n")

  -- 计算缩进层级
  local lines = {}
  local indent = 0
  for line in (pretty .. "\n"):gmatch("([^\n]*)\n") do
    line = line:match("^%s*(.-)%s*$") -- trim
    if line == "" then goto continue end
    local close = line:match("^[%]%}]")
    if close then indent = math.max(0, indent - 1) end
    table.insert(lines, string.rep("  ", indent) .. line)
    local open = line:match("[%[%{]%s*$")
    if open then indent = indent + 1 end
    ::continue::
  end
  local indented = table.concat(lines, "\n") .. "\n"

  local file = io.open(path, "w")
  if file then
    file:write(indented)
    file:close()
    return true
  else
    vim.notify("VCP: File write failed: " .. path, vim.log.levels.ERROR)
    return false
  end
end

function M.short_uuid()
  local chars = "abcdefghijklmnopqrstuvwxyz0123456789"
  local uuid = ""
  for i = 1, 8 do
    local idx = math.random(1, #chars)
    uuid = uuid .. chars:sub(idx, idx)
  end
  return uuid
end

return M
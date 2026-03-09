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
  local file = io.open(path, "w")
  
  if file then
    file:write(content)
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
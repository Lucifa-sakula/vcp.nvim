-- lua/vcp/websocket.lua
-- VCP WebSocket 客户端模块
-- 修复：localhost 解析与 127.0.0.1 强制映射
local M = {}

local STATE = {
    DISCONNECTED = "disconnected",
    CONNECTING = "connecting",
    CONNECTED = "connected",
    CLOSING = "closing",
    ERROR = "error",
}

local OPCODE = {
    CONTINUATION = 0x0,
    TEXT = 0x1,
    BINARY = 0x2,
    CLOSE = 0x8,
    PING = 0x9,
    PONG = 0xA,
}

local state = {
    tcp = nil,
    status = STATE.DISCONNECTED,
    buffer = "",
    handshake_done = false,
    ws_key = nil,
    host = nil,
    port = nil,
    path = nil,
    server_name = nil,
    vcp_key = nil,
    reconnect_timer = nil,
    reconnect_count = 0,
    max_reconnect = 10,
    reconnect_delay = 2000,
    heartbeat_timer = nil,
    callbacks = {},
    message_handlers = {},
}

local function generate_ws_key()
    local bytes = {}
    for i = 1, 16 do bytes[i] = string.char(math.random(0, 255)) end
    return vim.base64.encode(table.concat(bytes))
end

local function generate_mask()
    local m = {}
    for i = 1, 4 do m[i] = math.random(0, 255) end
    return m
end

local function apply_mask(payload, mask)
    local out = {}
    for i = 1, #payload do
        out[i] = string.char(bit.bxor(payload:byte(i), mask[((i - 1) % 4) + 1]))
    end
    return table.concat(out)
end

local function cleanup()
    if state.heartbeat_timer then pcall(function() state.heartbeat_timer:stop(); state.heartbeat_timer:close() end) state.heartbeat_timer = nil end
    if state.reconnect_timer then pcall(function() state.reconnect_timer:stop(); state.reconnect_timer:close() end) state.reconnect_timer = nil end
    if state.tcp then
        pcall(function() state.tcp:read_stop() end)
        pcall(function() state.tcp:shutdown() end)
        pcall(function() if not state.tcp:is_closing() then state.tcp:close() end end)
        state.tcp = nil
    end
    state.buffer = ""
    state.handshake_done = false
end

local function encode_frame(payload, opcode)
    opcode = opcode or OPCODE.TEXT
    local len = #payload
    local parts = {}
    parts[#parts + 1] = string.char(0x80 + opcode)
    if len <= 125 then
        parts[#parts + 1] = string.char(0x80 + len)
    elseif len <= 65535 then
        parts[#parts + 1] = string.char(0x80 + 126)
        parts[#parts + 1] = string.char(bit.rshift(len, 8) % 256)
        parts[#parts + 1] = string.char(len % 256)
    else
        parts[#parts + 1] = string.char(0x80 + 127)
        for i = 7, 0, -1 do parts[#parts + 1] = string.char(math.floor(len / (256 ^ i)) % 256) end
    end
    local mask = generate_mask()
    for i = 1, 4 do parts[#parts + 1] = string.char(mask[i]) end
    parts[#parts + 1] = apply_mask(payload, mask)
    return table.concat(parts)
end

local function decode_one_frame(buf)
    if #buf < 2 then return nil, nil, buf end
    local b1 = buf:byte(1)
    local b2 = buf:byte(2)
    local opcode = bit.band(b1, 0x0F)
    local masked = bit.band(b2, 0x80) ~= 0
    local payload_len = bit.band(b2, 0x7F)
    local offset = 2
    if payload_len == 126 then
        if #buf < 4 then return nil, nil, buf end
        payload_len = buf:byte(3) * 256 + buf:byte(4)
        offset = 4
    elseif payload_len == 127 then
        if #buf < 10 then return nil, nil, buf end
        payload_len = 0
        for i = 3, 10 do payload_len = payload_len * 256 + buf:byte(i) end
        offset = 10
    end
    local mask_key = nil
    if masked then
        if #buf < offset + 4 then return nil, nil, buf end
        mask_key = buf:sub(offset + 1, offset + 4)
        offset = offset + 4
    end
    if #buf < offset + payload_len then return nil, nil, buf end
    local payload = buf:sub(offset + 1, offset + payload_len)
    if mask_key then
        local unmasked = {}
        for i = 1, #payload do
            unmasked[i] = string.char(bit.bxor(payload:byte(i), mask_key:byte(((i - 1) % 4) + 1)))
        end
        payload = table.concat(unmasked)
    end
    local remaining = buf:sub(offset + payload_len + 1)
    return opcode, payload, remaining
end

local function fire(event, ...)
    local cbs = state.callbacks[event]
    if cbs then for _, cb in ipairs(cbs) do pcall(cb, ...) end end
end

local function process_frames()
    while #state.buffer > 0 do
        local opcode, payload, remaining = decode_one_frame(state.buffer)
        if not opcode then break end
        state.buffer = remaining
        if opcode == OPCODE.TEXT or opcode == OPCODE.BINARY then
            vim.schedule(function()
                local ok, msg = pcall(vim.json.decode, payload)
                if ok and type(msg) == "table" and msg.type then
                    local handler = state.message_handlers[msg.type]
                    if handler then pcall(handler, msg) end
                end
            end)
        elseif opcode == OPCODE.PING then
            local pong = encode_frame(payload, OPCODE.PONG)
            if state.tcp then state.tcp:write(pong) end
        elseif opcode == OPCODE.CLOSE then
            cleanup()
        end
    end
end

function M.connect(url, vcp_key, server_name)
    if state.status == STATE.CONNECTED then return end
    
    local remainder = url:gsub("^ws://", "")
    local host_part, path = remainder:match("^([^/]+)(/.*)$")
    if not host_part then host_part = remainder; path = "/" end
    
    local host, port_str = host_part:match("^(.+):(%d+)$")
    if not host then host = host_part; port_str = "80" end
    local port = tonumber(port_str)

    -- 核心修复：强制 localhost 为 127.0.0.1
    if host == "localhost" then host = "127.0.0.1" end

    state.status = STATE.CONNECTING
    cleanup()
    
    state.tcp = vim.loop.new_tcp()
    state.tcp:connect(host, port, function(err)
        if err then
            state.status = STATE.ERROR
            return
        end
        
        state.ws_key = generate_ws_key()
        local request = table.concat({
            "GET " .. path .. " HTTP/1.1",
            "Host: " .. host .. ":" .. port,
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: " .. state.ws_key,
            "Sec-WebSocket-Version: 13",
            "X-Server-Name: " .. (vcp_key and server_name or "vcp-nvim"),
            "X-VCP-Key: " .. (vcp_key or ""),
        }, "\r\n") .. "\r\n"
        
        state.tcp:write(request)
        state.tcp:read_start(function(read_err, data)
            if read_err or not data then cleanup(); return end
            state.buffer = state.buffer .. data
            if not state.handshake_done then
                if state.buffer:find("\r\n\r\n") then
                    state.handshake_done = true
                    state.status = STATE.CONNECTED
                    state.buffer = state.buffer:sub(state.buffer:find("\r\n\r\n") + 4)
                    process_frames()
                end
            else
                process_frames()
            end
        end)
    end)
end

function M.register_handler(message_type, handler)
    state.message_handlers[message_type] = handler
end

function M.is_connected()
    return state.status == STATE.CONNECTED
end

function M.is_connected()
    return state.status == STATE.CONNECTED
end

function M.send_json(data)
    if state.status ~= STATE.CONNECTED then return end
    local frame = encode_frame(vim.json.encode(data), OPCODE.TEXT)
    state.tcp:write(frame)
end

return M
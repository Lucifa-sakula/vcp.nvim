-- lua/vcp/ui.lua
local M = {}

M.state = {
    history_buf  = nil,
    input_buf    = nil,
    editor_win   = nil,
    history_win  = nil,
    input_win    = nil,
    agent_id     = nil,
    topic_id     = nil,
    agent_name   = nil,
    user_name    = nil,
}

-- ============================================================
-- 工具函数
-- ============================================================
local function flatten(raw)
    local out = {}
    for _, item in ipairs(raw) do
        for _, sub in ipairs(vim.split(tostring(item), "\n")) do
            table.insert(out, sub)
        end
    end
    return out
end

local function is_real_file_buf(buf)
    if not buf or not vim.api.nvim_buf_is_valid(buf) then return false end
    local name = vim.api.nvim_buf_get_name(buf)
    if name == "" then return false end
    if name:match("NvimTree_") then return false end
    if name:match("VCP_Chat$") or name:match("VCP_Input$") then return false end
    if name:match("^term://") then return false end
    local bt = vim.bo[buf].buftype
    if bt ~= "" then return false end
    return true
end

function M.get_editor_file_path()
    if M.state.editor_win and vim.api.nvim_win_is_valid(M.state.editor_win) then
        local buf = vim.api.nvim_win_get_buf(M.state.editor_win)
        if is_real_file_buf(buf) then
            return vim.api.nvim_buf_get_name(buf)
        end
    end
    for _, win in ipairs(vim.api.nvim_list_wins()) do
        local buf = vim.api.nvim_win_get_buf(win)
        if is_real_file_buf(buf) then
            M.state.editor_win = win
            return vim.api.nvim_buf_get_name(buf)
        end
    end
    return nil
end

function M.get_editor_file_content()
    local path = M.get_editor_file_path()
    if not path then return nil, nil end
    local buf = vim.api.nvim_win_get_buf(M.state.editor_win)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    return path, table.concat(lines, "\n")
end

-- ============================================================
-- 语义块识别
-- ============================================================
local function process_message_content(content, agent_name)
    local lines = vim.split(content, "\n")
    local processed = {}
    local i = 1
    while i <= #lines do
        local line = lines[i]
        if line:find("<<<", 1, true) and line:find("TOOL_REQUEST", 1, true)
            and not line:find("END_TOOL_REQUEST", 1, true) then
            local block = { line }
            i = i + 1
            while i <= #lines do
                table.insert(block, lines[i])
                if lines[i]:find("END_TOOL_REQUEST", 1, true) then break end
                i = i + 1
            end
            table.insert(processed, { type = "vcp-tool", original = block })
        elseif line:find("[[VCP", 1, true) and line:find("调用结果", 1, true) then
            local block = { line }
            i = i + 1
            while i <= #lines do
                table.insert(block, lines[i])
                if lines[i]:find("VCP调用结果结束", 1, true) then break end
                i = i + 1
            end
            table.insert(processed, { type = "vcp-tool-info", original = block })
        elseif line:match("^```") then
            local block = { line }
            i = i + 1
            while i <= #lines do
                table.insert(block, lines[i])
                if lines[i]:match("^```$") or lines[i]:match("^```%s*$") then break end
                i = i + 1
            end
            table.insert(processed, { type = "nvim-code", original = block })
        else
            table.insert(processed, { type = "text", content = line })
        end
        i = i + 1
    end
    return processed
end

local function segments_to_lines(segments, agent_name)
    local out = {}
    local name = agent_name or "Agent"
    for _, seg in ipairs(segments) do
        if seg.type == "text" then
            table.insert(out, seg.content)
        else
            table.insert(out, "[" .. seg.type .. ":" .. name .. "]")
            for _, l in ipairs(seg.original) do
                table.insert(out, l)
            end
            table.insert(out, "[" .. seg.type .. "-end:" .. name .. "]")
        end
    end
    return out
end

-- ============================================================
-- Buffer 管理
-- ============================================================
function M.clear_all_vcp_buffers()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        local name = vim.api.nvim_buf_get_name(buf)
        if name:match("VCP_Chat$") or name:match("VCP_Input$") then
            pcall(vim.api.nvim_buf_delete, buf, { force = true })
        end
    end
end

function M.open_workspace(agent_id, topic_id, history, agent_name, user_name)
    M.state.agent_id   = agent_id
    M.state.topic_id   = topic_id
    M.state.agent_name = agent_name
    M.state.user_name  = user_name

    M.clear_all_vcp_buffers()
    pcall(vim.cmd, "only")
    pcall(function() require("nvim-tree.api").tree.open({ focus = false }) end)
    M.state.editor_win = vim.api.nvim_get_current_win()

    vim.cmd("rightbelow vsplit")
    M.state.history_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(M.state.history_buf, "VCP_Chat")
    vim.api.nvim_win_set_buf(0, M.state.history_buf)
    M.state.history_win = vim.api.nvim_get_current_win()

    vim.cmd("rightbelow split")
    M.state.input_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(M.state.input_buf, "VCP_Input")
    vim.api.nvim_win_set_buf(0, M.state.input_buf)
    M.state.input_win = vim.api.nvim_get_current_win()

    vim.api.nvim_win_set_width(M.state.history_win, 65)
    vim.api.nvim_win_set_height(M.state.input_win, 8)

    M.render_history(history)
    M.setup_input_buffer()
end

-- ============================================================
-- 历史渲染
-- ============================================================
function M.render_history(history)
    local buf = M.state.history_buf
    if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
    vim.bo[buf].modifiable = true

    local raw = { "# VCP Chat: " .. tostring(M.state.agent_name), "" }
    for _, msg in ipairs(history) do
        if msg.role ~= "system" then
            local who = (msg.role == "user") and M.state.user_name or M.state.agent_name
            table.insert(raw, "### " .. (msg.role == "user" and "\xf0\x9f\x91\xa4 " or "\xf0\x9f\xa4\x96 ") .. tostring(who))
            local segments = process_message_content(msg.content or "", M.state.agent_name)
            local seg_lines = segments_to_lines(segments, M.state.agent_name)
            for _, l in ipairs(seg_lines) do table.insert(raw, l) end
            table.insert(raw, "")
        end
    end

    vim.api.nvim_buf_set_lines(buf, 0, -1, false, flatten(raw))
    vim.bo[buf].modifiable = false
    vim.bo[buf].filetype = "markdown"

    local win = M.state.history_win
    vim.wo[win].foldmethod   = "expr"
    vim.wo[win].foldexpr     = "v:lua.VCPFoldExpr(v:lnum)"
    vim.wo[win].foldlevel    = 0
    vim.wo[win].foldminlines = 0
    vim.wo[win].foldtext     = "v:lua.VCPFoldText()"

    _G.VCPFoldExpr = function(lnum)
        local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
        if line:match("^%[%a[%a%-]*:[^%]]+%]$") and not line:match("%-end:") then return ">1" end
        if line:match("^%[%a[%a%-]*%-end:[^%]]+%]$") then return "<1" end
        return "="
    end
    _G.VCPFoldText = function()
        local line = vim.api.nvim_buf_get_lines(buf, vim.v.foldstart - 1, vim.v.foldstart, false)[1] or ""
        return line .. "  [" .. (vim.v.foldend - vim.v.foldstart - 1) .. " lines]"
    end

    local opts = { buffer = buf, silent = true }
    vim.keymap.set("n", "<CR>", function() vim.cmd("normal! za") end, opts)
    vim.keymap.set("n", "a", function() M.apply_block_to_editor() end, opts)
    local function go_back()
        M.clear_all_vcp_buffers()
        pcall(vim.cmd, "only")
        require("vcp").select_topic()
    end
    vim.keymap.set("n", "<C-b>", go_back, opts)
    vim.keymap.set("n", "<Esc>", go_back, opts)
end

-- ============================================================
-- 将 [nvim-code] 块应用到编辑器
-- ============================================================
function M.apply_block_to_editor()
    local buf = M.state.history_buf
    local lnum = vim.api.nvim_win_get_cursor(M.state.history_win)[1]
    local fold_start, fold_end

    if vim.fn.foldclosed(".") ~= -1 then
        fold_start = vim.fn.foldclosed(".")
        fold_end   = vim.fn.foldclosedend(".")
    else
        fold_start = lnum
        while fold_start > 1 do
            local l = vim.api.nvim_buf_get_lines(buf, fold_start - 1, fold_start, false)[1] or ""
            if l:match("^%[%a[%a%-]*:[^%]]+%]$") and not l:match("%-end:") then break end
            fold_start = fold_start - 1
        end
        fold_end = lnum
        local total = vim.api.nvim_buf_line_count(buf)
        while fold_end <= total do
            local l = vim.api.nvim_buf_get_lines(buf, fold_end - 1, fold_end, false)[1] or ""
            if l:match("^%[%a[%a%-]*%-end:[^%]]+%]$") then break end
            fold_end = fold_end + 1
        end
    end

    local all_lines = vim.api.nvim_buf_get_lines(buf, fold_start, fold_end - 1, false)
    local content_lines = {}
    for _, l in ipairs(all_lines) do
        if not (l:match("^%[%a[%a%-]*:[^%]]+%]$") or l:match("^%[%a[%a%-]*%-end:[^%]]+%]$")) then
            table.insert(content_lines, l)
        end
    end
    if #content_lines == 0 then
        vim.notify("VCP: block is empty", vim.log.levels.WARN)
        return
    end

    local start_line = vim.api.nvim_buf_get_lines(buf, fold_start - 1, fold_start, false)[1] or ""
    local is_code = start_line:match("^%[nvim%-code:")

    if is_code then
        if content_lines[1] and content_lines[1]:match("^```") then table.remove(content_lines, 1) end
        if content_lines[#content_lines] and content_lines[#content_lines]:match("^```") then table.remove(content_lines, #content_lines) end
        vim.ui.select({ "1. Replace entire file", "2. Insert at cursor" }, { prompt = "Apply code:" }, function(choice)
            if not choice then return end
            if not M.state.editor_win or not vim.api.nvim_win_is_valid(M.state.editor_win) then
                vim.notify("VCP: editor window invalid", vim.log.levels.ERROR); return
            end
            vim.api.nvim_set_current_win(M.state.editor_win)
            local ed = vim.api.nvim_get_current_buf()
            if choice:match("1") then
                vim.api.nvim_buf_set_lines(ed, 0, -1, false, content_lines)
            else
                local pos = vim.api.nvim_win_get_cursor(0)
                vim.api.nvim_buf_set_lines(ed, pos[1], pos[1], false, content_lines)
            end
        end)
    else
        if not M.state.editor_win or not vim.api.nvim_win_is_valid(M.state.editor_win) then
            vim.notify("VCP: editor window invalid", vim.log.levels.ERROR); return
        end
        vim.api.nvim_set_current_win(M.state.editor_win)
        local pos = vim.api.nvim_win_get_cursor(0)
        vim.api.nvim_buf_set_lines(vim.api.nvim_get_current_buf(), pos[1], pos[1], false, content_lines)
    end
end

-- ============================================================
-- 流式渲染
-- ============================================================
function M.begin_stream_message(agent_name)
    local buf = M.state.history_buf
    if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
    vim.bo[buf].modifiable = true
    local count = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_buf_set_lines(buf, count, count, false, { "", "### \xf0\x9f\xa4\x96 " .. (agent_name or M.state.agent_name or "Agent"), "" })
    vim.bo[buf].modifiable = false
end

function M.stream_append(chunk)
    local buf = M.state.history_buf
    if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
    vim.bo[buf].modifiable = true
    local parts = vim.split(chunk, "\n", { plain = true })
    local count = vim.api.nvim_buf_line_count(buf)
    local last  = vim.api.nvim_buf_get_lines(buf, count - 1, count, false)[1] or ""
    vim.api.nvim_buf_set_lines(buf, count - 1, count, false, { last .. parts[1] })
    for i = 2, #parts do
        local lc = vim.api.nvim_buf_line_count(buf)
        vim.api.nvim_buf_set_lines(buf, lc, lc, false, { parts[i] })
    end
    vim.bo[buf].modifiable = false
    if M.state.history_win and vim.api.nvim_win_is_valid(M.state.history_win) then
        vim.api.nvim_win_set_cursor(M.state.history_win, { vim.api.nvim_buf_line_count(buf), 0 })
    end
end

-- ============================================================
-- 增量追加
-- ============================================================
function M.append_user_message(content)
    local buf = M.state.history_buf
    if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
    local lines = { "", "### \xf0\x9f\x91\xa4 " .. (M.state.user_name or "User") }
    for _, l in ipairs(vim.split(content, "\n")) do table.insert(lines, l) end
    vim.bo[buf].modifiable = true
    local count = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_buf_set_lines(buf, count, count, false, lines)
    vim.bo[buf].modifiable = false
    if M.state.history_win and vim.api.nvim_win_is_valid(M.state.history_win) then
        vim.api.nvim_win_set_cursor(M.state.history_win, { vim.api.nvim_buf_line_count(buf), 0 })
    end
end

function M.append_assistant_message(content)
    local buf = M.state.history_buf
    if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
    local who = M.state.agent_name or "Agent"
    local lines = { "", "### \xf0\x9f\xa4\x96 " .. who }
    local segments = process_message_content(content, who)
    for _, l in ipairs(segments_to_lines(segments, who)) do table.insert(lines, l) end
    table.insert(lines, "")
    vim.bo[buf].modifiable = true
    local count = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_buf_set_lines(buf, count, count, false, lines)
    vim.bo[buf].modifiable = false
    if M.state.history_win and vim.api.nvim_win_is_valid(M.state.history_win) then
        vim.api.nvim_win_set_cursor(M.state.history_win, { vim.api.nvim_buf_line_count(buf), 0 })
    end
end

-- ============================================================
-- 输入框
-- ============================================================
function M.setup_input_buffer()
    local buf = M.state.input_buf
    vim.bo[buf].filetype = "markdown"
    vim.keymap.set("n", "<CR>", function()
        local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
        local content = table.concat(lines, "\n")
        local trimmed = content:match("^%s*(.-)%s*$")
        if trimmed ~= "" then
            require("vcp").send_user_message(trimmed)
            vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
        else
            vim.notify("VCP: empty message", vim.log.levels.WARN)
        end
    end, { buffer = buf })
end

return M

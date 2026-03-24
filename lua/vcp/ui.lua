-- lua/vcp/ui.lua
local protocol = require("vcp.protocol")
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
    stream_job_id  = nil,
    stream_started = false,
    task_blocks    = {},
}

-- ============================================================
-- 工具函数
-- ============================================================
-- HTML/CSS 语义剥离器：在 Nvim 纯文本环境中剔除所有 HTML/CSS
local function strip_html(text)
    if not text or type(text) ~= "string" then return text end
    -- 0. 将字面量 \n 转义序列统一为真实换行
    text = text:gsub("\\n", "\n")
    -- 0.5 style-boom 块：整块抹除，替换为单个空行
    local NL2 = "\x04\x05\x06"
    text = text:gsub("\n", NL2)
    text = text:gsub("%[style%-boom%].-[style%-boom%-end%]", "")
    text = text:gsub(NL2, "\n")
    -- 1. 剔除 <style>/<script> 整块（用占位符绕过 Lua 不跨行限制）
    local NL = "\x01\x02\x03"
    text = text:gsub("\n", NL)
    text = text:gsub("<style[^>]*>.-</style>", "")
    text = text:gsub("<script[^>]*>.-</script>", "")
    text = text:gsub(NL, "\n")
    -- 2. 剔除 HTML 注释
    text = text:gsub("<!%-%-.-%%-->", "")
    -- 2.5 块级标签 → 换行（保留段落节奏，须在步骤3之前）
    text = text:gsub("<[Bb][Rr]%s*/?>",       "\n")
    text = text:gsub("</?[Pp][^>]*>",          "\n")
    text = text:gsub("</?[Dd][Ii][Vv][^>]*>", "\n")
    text = text:gsub("</?[Hh][1-6][^>]*>",    "\n")
    -- 3. 剔除所有 HTML 标签（保留标签内文本）
    text = text:gsub("<[^>]+>", "")
    -- 4. 还原常见 HTML 实体
    text = text:gsub("&nbsp;",  " ")
    text = text:gsub("&lt;",   "<")
    text = text:gsub("&gt;",   ">")
    text = text:gsub("&amp;",  "&")
    text = text:gsub("&quot;", '"')
    text = text:gsub("&#39;",  "'")
    -- 5. 压缩连续空行、去行尾空白（最多保留一个空行）
    text = text:gsub("\n\n+", "\n\n")
    text = text:gsub("[ \t]+\n", "\n")
    text = text:gsub("[ \t]+$", "")
    return text
end

-- 压缩 buffer 中连续空行：最多保留1个空行（即上下隔一行）
local function compact_blank_lines(buf)
    if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local out = {}
    local blank_count = 0
    for _, l in ipairs(lines) do
        if l:match("^%s*$") then
            blank_count = blank_count + 1
            if blank_count <= 1 then
                table.insert(out, l)
            end
            -- 超过1个连续空行：丢弃
        else
            blank_count = 0
            table.insert(out, l)
        end
    end
    if #out ~= #lines then
        vim.bo[buf].modifiable = true
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, out)
        vim.bo[buf].modifiable = false
    end
end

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
        if is_real_file_buf(buf) then return vim.api.nvim_buf_get_name(buf) end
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
-- 语义块识别（含 task-line 块）
-- ============================================================
local function process_message_content(content, agent_name)
    -- 在所有渲染路径的入口处剥离 HTML/CSS，保证 Nvim 只看到纯文本
    content = strip_html(content)
    content = protocol.resolve_agent_placeholders(content, agent_name)
    local lines = vim.split(content, "\n")
    local processed = {}
    local i = 1
    while i <= #lines do
        local line = lines[i]

        if line:find("<<<", 1, true) and line:find("TOOL_REQUEST", 1, true)
            and not line:find("END_TOOL_REQUEST", 1, true)
            and not line:find("TOOL_REQUEST_NVIM", 1, true) then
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

        elseif line:match("^%[style%-boom%]") then
            -- style-boom 块：整体跳过，渲染为单个空行
            while i <= #lines do
                if lines[i]:match("^%[style%-boom%-end%]") then break end
                i = i + 1
            end
            table.insert(processed, { type = "text", content = "" })

        elseif line:match("^%[nvim%-task%-line:") then
            local block_lines = { line }
            i = i + 1
            while i <= #lines do
                table.insert(block_lines, lines[i])
                if lines[i]:match("^%[nvim%-task%-line%-end:") then break end
                i = i + 1
            end
            local parsed = protocol.parse_task_lines(block_lines, agent_name)
            table.insert(processed, {
                type     = "task-line",
                original = block_lines,
                block    = parsed[1],
            })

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
        elseif seg.type == "task-line" then
            table.insert(out, "[task-line:" .. name .. "]")
            if seg.block then
                for idx, st in ipairs(seg.block.subtasks) do
                    local checkbox = st.checked and "[x]" or "[ ]"
                    local summary = st.path or st.cmd or (st.steps and st.steps[1]) or ""
                    -- checkbox 行：列<=4 勾选，列>4 展开详情
                    table.insert(out, string.format("  %s :%s %s", checkbox, st.type, summary))
                    -- 子任务详情折叠块
                    table.insert(out, string.format("[subtask-detail:%d:%s]", idx, name))
                    if st.path    then table.insert(out, "    path:    " .. st.path) end
                    if st.symbol  then table.insert(out, "    symbol:  " .. st.symbol) end
                    if st.cmd     then table.insert(out, "    cmd:     " .. st.cmd) end
                    if st.content then
                        table.insert(out, "    content:")
                        for _, cl in ipairs(vim.split(st.content, "\n", { plain = true })) do
                            table.insert(out, "      " .. cl)
                        end
                    end
                    if st.steps then
                        table.insert(out, "    steps:")
                        for si, sv in ipairs(st.steps) do
                            table.insert(out, string.format("      %d. %s", si, sv))
                        end
                    end
                    if st.env then
                        local env_str = {}
                        for k, v in pairs(st.env) do table.insert(env_str, k .. "=" .. v) end
                        table.insert(out, "    env:     " .. table.concat(env_str, ", "))
                    end
                    if st.docker   then table.insert(out, "    docker:  " .. st.docker) end
                    if st.rollback then table.insert(out, "    rollback:" .. st.rollback) end
                    table.insert(out, string.format("[subtask-detail-end:%d:%s]", idx, name))
                end
            else
                for _, l in ipairs(seg.original) do table.insert(out, l) end
            end
            table.insert(out, "[task-line-end:" .. name .. "]")
        else
            table.insert(out, "[" .. seg.type .. ":" .. name .. "]")
            for _, l in ipairs(seg.original) do table.insert(out, l) end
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
    M.state.agent_id    = agent_id
    M.state.topic_id    = topic_id
    M.state.agent_name  = agent_name
    M.state.user_name   = user_name
    M.state.task_blocks = {}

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
    M.state.task_blocks = {}

    local raw = { "# VCP Chat: " .. tostring(M.state.agent_name), "" }
    for _, msg in ipairs(history) do
        if msg.role ~= "system" then
            local who = (msg.role == "user") and M.state.user_name or M.state.agent_name
            table.insert(raw, "### " .. (msg.role == "user" and "\xf0\x9f\x91\xa4 " or "\xf0\x9f\xa4\x96 ") .. tostring(who))
            local segments = process_message_content(msg.content or "", M.state.agent_name)
            -- 记录 task-line 块在 buffer 中的起始行
            for _, seg in ipairs(segments) do
                if seg.type == "task-line" and seg.block then
                    M.state.task_blocks[#raw + 1] = seg.block
                end
            end
            local seg_lines = segments_to_lines(segments, M.state.agent_name)
            for _, l in ipairs(seg_lines) do table.insert(raw, l) end
            table.insert(raw, "")
        end
    end

    vim.api.nvim_buf_set_lines(buf, 0, -1, false, flatten(raw))
    vim.bo[buf].modifiable = false
    compact_blank_lines(buf)
    vim.bo[buf].filetype = "markdown"

    local win = M.state.history_win
    vim.wo[win].foldmethod   = "expr"
    vim.wo[win].foldexpr     = "v:lua.VCPFoldExpr(v:lnum)"
    vim.wo[win].foldlevel    = 1
    vim.wo[win].foldminlines = 0
    vim.wo[win].foldtext     = "v:lua.VCPFoldText()"

    _G.VCPFoldExpr = function(lnum)
        local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
        -- task-line 块：level 1
        if line:match("^%[task%-line:[^%]]+%]$") then return ">1" end
        if line:match("^%[task%-line%-end:[^%]]+%]$") then return "<1" end
        -- subtask-detail 块：level 2（嵌套在 task-line 内）
        if line:match("^%[subtask%-detail:%d+:[^%]]+%]$") then return ">2" end
        if line:match("^%[subtask%-detail%-end:%d+:[^%]]+%]$") then return "<2" end
        -- 其他顶层块（vcp-tool、nvim-code 等）：level 1
        if line:match("^%[%a[%a%-]*:[^%]]+%]$") and not line:match("%-end:") then return ">1" end
        if line:match("^%[%a[%a%-]*%-end:[^%]]+%]$") then return "<1" end
        return "="
    end
    _G.VCPFoldText = function()
        local line = vim.api.nvim_buf_get_lines(buf, vim.v.foldstart - 1, vim.v.foldstart, false)[1] or ""
        return line .. "  [" .. (vim.v.foldend - vim.v.foldstart - 1) .. " lines]"
    end

    local opts = { buffer = buf, silent = true }

    vim.keymap.set("n", "<CR>", function()
        local lnum = vim.api.nvim_win_get_cursor(M.state.history_win)[1]
        local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
        if vim.trim(line) == "[reroll]" then
            M.do_reroll(); return
        end
        -- task-line 头行：za toggle（奇数展开，偶数折叠）
        if line:match("^%[task%-line:") then
            pcall(function() vim.cmd("normal! za") end)
            return
        end

        -- task-line 尾行 / subtask-detail 标记行：静默忽略
        if line:match("^%[task%-line%-end:") then return end
        if line:match("^%[subtask%-detail") then return end

        -- subtask checkbox 行：按列决定行为
        --   "  [ ] :set /path..."  列0~4(0-indexed) → 勾选/取消；列>4 → 展开/折叠详情
        if line:match("^%s*%[[ x]%]%s*:") then
            local col = vim.api.nvim_win_get_cursor(M.state.history_win)[2]
            if col <= 4 then
                M.toggle_subtask_checkbox(lnum)
            else
                -- 光标跳到下一行的 subtask-detail 头行执行 za，再跳回来
                local next_lnum = lnum + 1
                local total = vim.api.nvim_buf_line_count(buf)
                if next_lnum <= total then
                    local next_line = vim.api.nvim_buf_get_lines(buf, next_lnum - 1, next_lnum, false)[1] or ""
                    if next_line:match("^%[subtask%-detail:") then
                        vim.api.nvim_win_set_cursor(M.state.history_win, { next_lnum, 0 })
                        pcall(function() vim.cmd("normal! za") end)
                        vim.api.nvim_win_set_cursor(M.state.history_win, { lnum, col })
                    end
                end
            end
            return
        end

        -- 其余行：za，E490 静默忽略
        local ok, err = pcall(function() vim.cmd("normal! za") end)
        if not ok then
            vim.notify("[vcp] No fold at cursor: " .. tostring(err), vim.log.levels.DEBUG)
        end
    end, opts)

    vim.keymap.set("n", "<Space>", function()
        local lnum = vim.api.nvim_win_get_cursor(M.state.history_win)[1]
        local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
        if line:match("^%s*%[[ x]%]%s*:") then M.toggle_subtask_checkbox(lnum) end
    end, opts)

    vim.keymap.set("n", "a", function()
        local lnum = vim.api.nvim_win_get_cursor(M.state.history_win)[1]
        if M.cursor_in_task_block(lnum) then
            M.execute_checked_subtasks(lnum)
        else
            M.apply_block_to_editor()
        end
    end, opts)

    vim.keymap.set("n", "<F5>", function() M.stop_stream() end, opts)
    vim.keymap.set("i", "<F5>", function() M.stop_stream() end, { buffer = buf, silent = true })

    local function go_back()
        M.clear_all_vcp_buffers()
        pcall(vim.cmd, "only")
        require("vcp").select_topic()
    end
    vim.keymap.set("n", "<C-b>", go_back, opts)
    vim.keymap.set("n", "<Esc>", go_back, opts)
end

-- ============================================================
-- F5 截停
-- ============================================================
function M.stop_stream()
    if M.state.stream_job_id then
        vim.fn.jobstop(M.state.stream_job_id)
        M.state.stream_job_id = nil
        vim.notify("VCP: 流式输出已截停", vim.log.levels.INFO)
        local buf = M.state.history_buf
        if buf and vim.api.nvim_buf_is_valid(buf) then
            vim.bo[buf].modifiable = true
            local count = vim.api.nvim_buf_line_count(buf)
            vim.api.nvim_buf_set_lines(buf, count, count, false, { "", "[reroll]" })
            vim.bo[buf].modifiable = false
        end
    else
        vim.notify("VCP: 当前没有进行中的流式输出", vim.log.levels.WARN)
    end
end

-- ============================================================
-- [reroll] 重试
-- ============================================================
function M.do_reroll()
    local topics = require("vcp.topics")
    local history = topics.load_history(M.state.agent_id, M.state.topic_id)

    -- 移除最后一条 assistant 消息
    local removed_assistant = false
    local last_user_content = nil
    local new_history = {}
    for i = #history, 1, -1 do
        if not removed_assistant and history[i].role == "assistant" then
            removed_assistant = true
        else
            table.insert(new_history, 1, history[i])
        end
    end
    if not removed_assistant then
        vim.notify("VCP: 没有可重试的 assistant 消息", vim.log.levels.WARN); return
    end

    -- 找最后一条 user 消息，从 new_history 中取出
    for i = #new_history, 1, -1 do
        if new_history[i].role == "user" then
            last_user_content = new_history[i].content
            table.remove(new_history, i)
            break
        end
    end
    if not last_user_content then
        vim.notify("VCP: 找不到对应的 user 消息", vim.log.levels.WARN); return
    end

    local utils = require("vcp.utils")
    local path = require("vcp.config").topic_history_path(M.state.agent_id, M.state.topic_id)
    utils.write_json(path, new_history)

    M.render_history(new_history)
    vim.notify("VCP: 正在重试...", vim.log.levels.INFO)
    require("vcp").send_user_message(last_user_content)
end

-- ============================================================
-- task-line 复选框交互
-- ============================================================
function M.cursor_in_task_block(lnum)
    local buf = M.state.history_buf
    for l = lnum, 1, -1 do
        local line = vim.api.nvim_buf_get_lines(buf, l - 1, l, false)[1] or ""
        if line:match("^%[task%-line:") then return true, l end
        if line:match("^%[task%-line%-end:") then return false end
    end
    return false
end

function M.toggle_subtask_checkbox(lnum)
    local buf = M.state.history_buf
    local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
    local new_line
    if line:find("%[ %]") then
        new_line = line:gsub("%[ %]", "[x]", 1)
    elseif line:find("%[x%]") then
        new_line = line:gsub("%[x%]", "[ ]", 1)
    else return end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, lnum - 1, lnum, false, { new_line })
    vim.bo[buf].modifiable = false
    M.sync_checkbox_state_from_buf()
end

function M.sync_checkbox_state_from_buf()
    local buf = M.state.history_buf
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local current_block = nil
    local subtask_idx = 0
    for i, line in ipairs(lines) do
        if line:match("^%[task%-line:") then
            subtask_idx = 0
            current_block = M.state.task_blocks[i]
        elseif line:match("^%[task%-line%-end:") then
            current_block = nil
        elseif current_block and line:match("^%s*%[[ x]%]%s*:") then
            subtask_idx = subtask_idx + 1
            if current_block.subtasks[subtask_idx] then
                current_block.subtasks[subtask_idx].checked = line:find("%[x%]") ~= nil
            end
        end
    end
end

function M.execute_checked_subtasks(lnum)
    local block = nil
    for start_ln, b in pairs(M.state.task_blocks) do
        local end_approx = start_ln + #b.subtasks + 2
        if lnum >= start_ln and lnum <= end_approx then
            block = b; break
        end
    end
    if not block then
        vim.notify("VCP: 未找到 task-line 块", vim.log.levels.WARN); return
    end
    M.sync_checkbox_state_from_buf()
    local checked_count = 0
    for _, st in ipairs(block.subtasks) do
        if st.checked then checked_count = checked_count + 1 end
    end
    if checked_count == 0 then
        vim.notify("VCP: 没有勾选任何子任务（用 <Space>/<CR> 勾选）", vim.log.levels.WARN); return
    end
    local ctx = { agent_id = M.state.agent_id, topic_id = M.state.topic_id, agent_name = M.state.agent_name }
    local results = {}
    protocol.execute_block(block, ctx, function(st, result)
        table.insert(results, string.format(":%s %s → %s", st.type, st.path or st.cmd or "", result))
    end)
    vim.notify("VCP task-line 执行完成:\n" .. table.concat(results, "\n"), vim.log.levels.INFO)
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
        vim.notify("VCP: block is empty", vim.log.levels.WARN); return
    end

    local start_line = vim.api.nvim_buf_get_lines(buf, fold_start - 1, fold_start, false)[1] or ""
    local is_code = start_line:match("^%[nvim%-code:")

    -- plugin-main 特供块：落盘瞬间剥离 _NVIM 后缀，上下文历史保留原版
    local has_nvim_marker = false
    for _, cl in ipairs(content_lines) do
        if cl:find("TOOL_REQUEST_NVIM", 1, true) then
            has_nvim_marker = true
            break
        end
    end
    if has_nvim_marker then
        local stripped = {}
        for _, cl in ipairs(content_lines) do
            table.insert(stripped, (cl:gsub("TOOL_REQUEST_NVIM", "TOOL_REQUEST")))
        end
        if not M.state.editor_win or not vim.api.nvim_win_is_valid(M.state.editor_win) then
            vim.notify("VCP: editor window invalid", vim.log.levels.ERROR); return
        end
        vim.api.nvim_set_current_win(M.state.editor_win)
        local pos = vim.api.nvim_win_get_cursor(0)
        vim.api.nvim_buf_set_lines(vim.api.nvim_get_current_buf(), pos[1], pos[1], false, stripped)
        vim.notify("VCP: [TOOL_REQUEST_NVIM] 已剥离 _NVIM 后缀并写入", vim.log.levels.INFO)
        return
    end

    if is_code then
        if content_lines[1] and content_lines[1]:match("^```") then table.remove(content_lines, 1) end
        if content_lines[#content_lines] and content_lines[#content_lines]:match("^```") then table.remove(content_lines, #content_lines) end
        vim.ui.select({
            "1. Replace entire file",
            "2. Insert at cursor",
            "3. Replace specific function/class (LSP)",
        }, { prompt = "Apply code:" }, function(choice)
            if not choice then return end
            if not M.state.editor_win or not vim.api.nvim_win_is_valid(M.state.editor_win) then
                vim.notify("VCP: editor window invalid", vim.log.levels.ERROR); return
            end
            vim.api.nvim_set_current_win(M.state.editor_win)
            local ed = vim.api.nvim_get_current_buf()

            if choice:match("1") then
                -- 全量替换 + 全文重排版
                vim.api.nvim_buf_set_lines(ed, 0, -1, false, content_lines)
                vim.schedule(function() vim.cmd("normal! gg=G") end)

            elseif choice:match("2") then
                -- 光标处插入 + 局部排版
                local pos = vim.api.nvim_win_get_cursor(0)
                vim.api.nvim_buf_set_lines(ed, pos[1], pos[1], false, content_lines)
                vim.schedule(function()
                    vim.cmd(string.format("normal! %dG=%dG",
                        pos[1] + 1, pos[1] + #content_lines))
                end)

            elseif choice:match("3") then
                -- LSP 符号查询 → 选函数 → 精准替换 + 局部排版
                local params = { textDocument = vim.lsp.util.make_text_document_params(ed) }
                local results_dict = vim.lsp.buf_request_sync(ed, "textDocument/documentSymbol", params, 2000)

                if not results_dict or vim.tbl_isempty(results_dict) then
                    vim.notify("VCP: LSP 未就绪或无符号信息，请先确保 LSP 已启动", vim.log.levels.WARN)
                    return
                end

                local symbols = {}
                local function extract_symbols(items, prefix)
                    for _, item in ipairs(items) do
                        -- kind: 5=Class 6=Method 12=Function
                        if item.kind == 5 or item.kind == 6 or item.kind == 12 then
                            local range = item.range or (item.location and item.location.range)
                            if range then
                                table.insert(symbols, { name = prefix .. item.name, kind = item.kind, range = range })
                            end
                        end
                        if item.children then extract_symbols(item.children, prefix .. item.name .. ".") end
                    end
                end

                for _, res in pairs(results_dict) do
                    if res.result then extract_symbols(res.result, "") end
                end

                if #symbols == 0 then
                    vim.notify("VCP: 未找到可替换的函数或类", vim.log.levels.WARN); return
                end
                table.sort(symbols, function(a, b) return a.range.start.line < b.range.start.line end)

                vim.ui.select(symbols, {
                    prompt = "Select target to replace:",
                    format_item = function(item)
                        local k = item.kind == 5 and "[Class]" or (item.kind == 6 and "[Method]" or "[Func]")
                        return string.format("%s %s  (L%d)", k, item.name, item.range.start.line + 1)
                    end,
                }, function(selected)
                    if not selected then return end
                    local s = selected.range.start.line
                    local e = selected.range["end"].line
                    vim.api.nvim_buf_set_lines(ed, s, e + 1, false, content_lines)
                    vim.schedule(function()
                        vim.cmd(string.format("normal! %dG=%dG", s + 1, s + #content_lines))
                        vim.notify(string.format("VCP: 已替换 %s 并重新排版", selected.name), vim.log.levels.INFO)
                    end)
                end)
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
    vim.api.nvim_buf_set_lines(buf, count, count, false,
        { "", "### \xf0\x9f\xa4\x96 " .. (agent_name or M.state.agent_name or "Agent"), "" })
    vim.bo[buf].modifiable = false
    M.state.stream_started = true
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
    compact_blank_lines(buf)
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
    compact_blank_lines(buf)
    if M.state.history_win and vim.api.nvim_win_is_valid(M.state.history_win) then
        vim.api.nvim_win_set_cursor(M.state.history_win, { vim.api.nvim_buf_line_count(buf), 0 })
    end
end

-- ============================================================
-- 源码隔离带协议 (Isolation Belt Protocol)
-- 设计原则：
--   · 每条隔离带有唯一编号 [VCP_ERR_REGION:N]
--   · 由 lint 日记触发注入，自动分配最大编号+1
--   · 按编号精准拆除（改到哪里拆哪里），拆除后剩余编号自动重排
--   · :VCPErrRegion [n] 无参数列出索引，有参数跳转到第n条
--   · :VCPClearErr n    必须提供编号，防止误操作一次性清空
-- ============================================================

-- 内部：扫描 buffer 中所有隔离带，返回 { n, start_ln, end_ln, preview } 列表
local function scan_err_regions(buf)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local regions = {}
    local cur_region = nil
    for i, l in ipairs(lines) do
        local n = l:match("^%[VCP_ERR_REGION:(%d+)%]$")
        if n then
            cur_region = { n = tonumber(n), start_ln = i, end_ln = nil, preview = "" }
        elseif cur_region and l:match("^%[VCP_ERR_REGION_END:(%d+)%]$") then
            cur_region.end_ln = i
            table.insert(regions, cur_region)
            cur_region = nil
        elseif cur_region and cur_region.preview == "" and l:match("^-- ") and not l:match("^-- ⚠") then
            -- 取第一条实际报错行作为预览
            cur_region.preview = l:sub(4, 72)
        end
    end
    return regions
end

-- 注入：lint 日记调用此函数，自动分配编号追加到 buffer 末尾
function M.inject_err_region(err_text)
    local buf = M.state.history_buf
    if not buf or not vim.api.nvim_buf_is_valid(buf) then
        vim.notify("VCP: history buffer 不可用，隔离带注入失败", vim.log.levels.ERROR); return
    end
    -- 计算新编号 = 现有最大编号 + 1
    local regions = scan_err_regions(buf)
    local new_n = 1
    for _, r in ipairs(regions) do
        if r.n >= new_n then new_n = r.n + 1 end
    end
    local lines = {
        "",
        string.format("[VCP_ERR_REGION:%d]", new_n),
        string.format("-- ⚠ 隔离带 #%d — 修复此 Bug 后执行 :VCPClearErr %d 拆除", new_n, new_n),
    }
    for _, l in ipairs(vim.split(err_text, "\n", { plain = true })) do
        if vim.trim(l) ~= "" then
            table.insert(lines, "-- " .. l)
        end
    end
    table.insert(lines, string.format("[VCP_ERR_REGION_END:%d]", new_n))
    table.insert(lines, "")
    vim.bo[buf].modifiable = true
    local count = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_buf_set_lines(buf, count, count, false, lines)
    vim.bo[buf].modifiable = false
    vim.notify(
        string.format("VCP: 隔离带 #%d 已注入，修复后执行 :VCPClearErr %d 拆除", new_n, new_n),
        vim.log.levels.WARN)
end

-- 拆除：按编号精准拆除单条隔离带，剩余编号自动重排
function M.clear_err_region(n)
    local buf = M.state.history_buf
    if not buf or not vim.api.nvim_buf_is_valid(buf) then
        vim.notify("VCP: history buffer 不可用", vim.log.levels.ERROR); return
    end
    if not n or type(n) ~= "number" then
        vim.notify("VCP: :VCPClearErr 需要提供编号，如 :VCPClearErr 1", vim.log.levels.WARN); return
    end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    -- 删除第 n 号隔离带的所有行
    local new_lines = {}
    local inside = false
    local found = false
    for _, l in ipairs(lines) do
        local sn = l:match("^%[VCP_ERR_REGION:(%d+)%]$")
        local en = l:match("^%[VCP_ERR_REGION_END:(%d+)%]$")
        if sn and tonumber(sn) == n then
            inside = true; found = true
        elseif en and tonumber(en) == n then
            inside = false
        elseif not inside then
            table.insert(new_lines, l)
        end
    end
    if not found then
        vim.notify(string.format("VCP: 未找到隔离带 #%d", n), vim.log.levels.WARN); return
    end
    -- 重排剩余编号：扫描并将编号 > n 的全部减一
    local renumbered = {}
    local in_region = false
    local old_n_cur = nil
    for _, l in ipairs(new_lines) do
        local sn = l:match("^%[VCP_ERR_REGION:(%d+)%]$")
        local en = l:match("^%[VCP_ERR_REGION_END:(%d+)%]$")
        if sn and tonumber(sn) > n then
            old_n_cur = tonumber(sn)
            in_region = true
            table.insert(renumbered, string.format("[VCP_ERR_REGION:%d]", old_n_cur - 1))
        elseif en and in_region and tonumber(en) == old_n_cur then
            in_region = false
            table.insert(renumbered, string.format("[VCP_ERR_REGION_END:%d]", old_n_cur - 1))
            -- 同步更新提示行中的编号
        elseif in_region and l:match("^%-%- ⚠ 隔离带 #") then
            table.insert(renumbered, l:gsub("#%d+", "#" .. (old_n_cur - 1)):gsub(":VCPClearErr %d+", ":VCPClearErr " .. (old_n_cur - 1)))
        else
            table.insert(renumbered, l)
        end
    end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, renumbered)
    vim.bo[buf].modifiable = false
    vim.notify(string.format("VCP: 隔离带 #%d 已拆除，剩余编号已重排", n), vim.log.levels.INFO)
end

-- 导航：无参数时列出所有隔离带索引；有参数时跳转到第 n 条
function M.goto_err_region(n)
    local buf = M.state.history_buf
    local win = M.state.history_win
    if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
    if not win or not vim.api.nvim_win_is_valid(win) then return end
    local regions = scan_err_regions(buf)
    if #regions == 0 then
        vim.notify("VCP: 当前没有错误隔离带", vim.log.levels.INFO); return
    end
    if not n then
        -- 列出所有隔离带索引
        local index_lines = { "VCP 错误隔离带索引：" }
        for _, r in ipairs(regions) do
            table.insert(index_lines, string.format(
                "  #%d (L%d) %s", r.n, r.start_ln, r.preview ~= "" and r.preview or "(无预览)"))
        end
        vim.notify(table.concat(index_lines, "\n"), vim.log.levels.INFO)
        return
    end
    -- 跳转到第 n 条
    local target = nil
    for _, r in ipairs(regions) do
        if r.n == n then target = r.start_ln; break end
    end
    if target then
        vim.api.nvim_set_current_win(win)
        vim.api.nvim_win_set_cursor(win, { target, 0 })
        vim.notify(string.format("VCP: 跳转到隔离带 #%d (L%d)", n, target), vim.log.levels.INFO)
    else
        vim.notify(string.format("VCP: 未找到隔离带 #%d", n), vim.log.levels.WARN)
    end
end

-- ::time RAG：在 history buffer 顶部注入日期范围切片视图
-- date_start / date_end: "YYYY-MM-DD" 字符串
function M.show_time_rag(date_start, date_end)
    local buf = M.state.history_buf
    if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
    local topics = require("vcp.topics")
    local hits = topics.search_all_topics_by_range(
        M.state.agent_id, date_start, date_end)
    if #hits == 0 then
        vim.notify("VCP ::time: 该日期范围内无消息", vim.log.levels.INFO); return
    end
    local range_label = (date_start == date_end)
        and date_start
        or  (date_start .. " ~ " .. date_end)
    local lines = {
        "[VCP_TIME_RAG]",
        string.format("-- ⏱ ::time %s，共 %d 条", range_label, #hits),
    }
    for _, h in ipairs(hits) do
        local ts = os.date("%m-%d %H:%M", math.floor(h.timestamp / 1000))
        local preview = h.content:sub(1, 80):gsub("\n", " ")
        table.insert(lines, string.format(
            "  [%s][%s][%s] %s", ts, h.topic_name or h.topic_id, h.role, preview))
    end
    table.insert(lines, "[VCP_TIME_RAG_END]")
    table.insert(lines, "")
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, lines)
    vim.bo[buf].modifiable = false
    vim.notify(string.format("VCP ::time: 注入 %d 条", #hits), vim.log.levels.INFO)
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
    vim.keymap.set("n", "<F5>", function() M.stop_stream() end, { buffer = buf, silent = true })
    vim.keymap.set("i", "<F5>", function() M.stop_stream() end, { buffer = buf, silent = true })
end

return M

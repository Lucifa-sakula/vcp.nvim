# vcp.nvim 🚀

**VCP.nvim** 是 VCP (Variable & Command Protocol) 生态的 Neovim 接入端。它将高性能 Agent 的认知能力直接注入到你的编辑器中，实现代码感知、智能重构与多话题协同。

## 🛠️ 环境准备

在安装插件前，请确保你已经配置好 VCP 核心后端：

1. **VCPToolBox**: 核心工具箱，提供分布式工具调用支持。
   ```bash
   git clone https://github.com/lioensky/VCPToolBox.git
   ```
2. **VCPChat**: 桌面端 GUI 与数据管理中心。
   ```bash
   git clone https://github.com/lioensky/VCPChat.git
   ```
   *请确保 VCPChat 已启动，并记下其 `AppData` 所在路径。*

## 📦 安装 (Lazy.nvim)

创建 `~/.config/nvim/lua/plugins/vcp.lua` 并添加以下配置：

```lua
return {
  {
    "vcp.nvim",
    -- 如果你是本地开发调试，请确保路径指向你的项目目录
    -- dir = "~/projects/vcp.nvim", 
    dependencies = {
      "nvim-lua/plenary.nvim",
      "nvim-telescope/telescope.nvim",
    },
    config = function()
      require("vcp").setup({
        -- 也可以在这里传入配置覆盖 config.env
        -- data_root = "/path/to/your/VCPChat"
      })
    end,
  },
}
```

## ⚙️ 配置文件 (config.env)

在插件根目录下创建 `config.env`，填入你的 VCP 认证信息：

```env
VCP_API_URL=http://127.0.0.1:6005
VCP_KEY=your_vcp_key
VCP_DATA_ROOT=/home/user/path/to/VCPChat
```

## 🎮 使用指南

### 1. 载入 Agent 与 话题
按下快捷键或执行命令进入 VCP 交互：
- `:VCPAgent`: 唤起 Telescope 选择器，载入你想要对话的 Agent。
- 在选择 Agent 后，会进入话题列表。
- **快捷键 (话题列表内)**:
  - `n`: 创建新话题。
  - `x`: 删除选中的话题。
  - `Enter`: 进入对话工作区。

### 2. 代码联动与智能应用
VCP 会自动感知你当前正在编辑的文件内容（通过 `[nvim-view]` 注入上下文）。

当 Agent 返回代码块时，你可以直接在 VCP 窗口中进行操作：
- **全量替换**: 将光标移动到 `[nvim-code:AgentName]` 块上，按下 `a` 键。如果代码块包含文件路径信息，它将自动覆盖对应的源文件。
- **对应位置插入**: 在代码编辑器中停留在目标位置，回到 VCP 窗口选中代码块按下 `a` 键，内容将插入到光标处。

## 🎨 视觉通感
本插件支持 VCP 视觉通感协议，Agent 的回复将以美观的 TUI 形式呈现，并支持动态折叠上下文，确保你的编程视野清晰、纯净。
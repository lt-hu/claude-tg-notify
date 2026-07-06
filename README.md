# claude-tg-notify

把 Claude Code 的**权限询问 / 等待选择 / 等待输入 / 计划确认**实时推送到 Telegram,离开电脑也能第一时间知道会话在等你。

## 效果

**权限询问**(带具体命令,等宽代码块可长按复制):

> 🤖 **[temp]** 需要权限 · `Bash`
>
> 🗂 `/Users/you/project/temp` · 🆔 `05d88fc2`
> 💻 MacBook-Air · 🕒 2026-07-06 13:46:54
>
> ```
> npm test
> ```

**AskUserQuestion 等待选择**(标题带问题 header,选项含说明,多问题只推第一个):

> 🤖 **[05d88fc2]** 等待选择 ☐ 技术栈
>
> 🗂 `/Users/you/project`
> 💻 MacBook-Air · 🕒 2026-07-06 13:46:40
>
> (共 2 个问题,以下是第 1 个)
>
> ❓ 新项目的后端服务应该用哪种技术栈?
>   1) Node.js + Express
>      生态大,上手快
>   2) Python + FastAPI
>      异步友好,类型提示

**空闲等待输入**(自动附上 Claude 最后说的话,通常就是它正在等你回答的问题):

> 🤖 **[project]** 等待输入
>
> 我的推荐:①。先把唯一在用的功能稳稳搬过去、停掉 Kestra…… 你选哪个?

## 原理

利用 Claude Code 的两个 hook 事件,共用同一个脚本:

| Hook 事件 | 触发时机 | JSON 关键字段 | 用途 |
|---|---|---|---|
| `PermissionRequest` | 权限对话框弹出时 | `tool_name`、`tool_input` | 推送具体命令/文件/问题内容 |
| `Notification` | 各类通知(idle 等) | `message`、`notification_type` | 推送等待输入等提醒 |

标题一律以 `[方括号]` 开头用于区分多会话——默认是工作目录名,等待选择类显示短 session id(与 `claude --resume <id>` 通用)。标题规则:

| 场景 | 触发来源 | 标题格式 | 正文 |
|---|---|---|---|
| 权限询问 | `PermissionRequest` + 一般工具 | `[目录名] 需要权限 · 工具名` | Bash 命令放 `<pre>` 代码块;Edit/Write/Read 显示文件路径;其他工具显示缩进 JSON |
| 等待选择 | `PermissionRequest` + `AskUserQuestion` | `[短id] 等待选择 ☐ 问题header` | 第一个问题 + 编号选项(含 description);多问题标注总数 |
| 计划确认 | `PermissionRequest` + `ExitPlanMode` | `[目录名] 计划待确认` | 计划内容 |
| 等待输入 | `Notification` + `idle_prompt` | `[目录名] 等待输入` | transcript 里最后一条助手消息(通常是正在等你回答的问题) |

要点:

- `Notification` 事件**不携带**工具细节,权限询问时 `message` 只有笼统的 `Claude needs your permission`;具体命令必须从 `PermissionRequest` 事件的 `tool_input` 里拿。
- 脚本对 `notification_type == "permission_prompt"` 的 Notification 静默跳过,避免与 PermissionRequest 重复推送。
- `AskUserQuestion` / `ExitPlanMode` 虽走权限对话框机制,但语义是"等待选择/计划确认",脚本按 `tool_name` 单独映射标题。
- 空闲等待(`idle_prompt`)时,脚本从 payload 的 `transcript_path` 里提取最后一条助手文本消息作为正文,失败则回退到默认提示;超长时保留头尾各一段。
- 消息按 Telegram HTML 格式发送,工具内容截断 800 字符、idle 正文截断 2600 字符(单条上限 4096)。
- `PermissionRequest` 在非交互模式(`claude -p`)下不触发。

## 安装

依赖:`curl`、`jq`(macOS:`brew install jq`;脚本的 `date -v-7d` 为 BSD 语法,Linux 需改为 `date -d '7 days ago'`)。

1. 克隆到任意目录(下文以 `~/.claude/claude-tg-notify` 为例):

   ```bash
   git clone https://github.com/lt-hu/claude-tg-notify ~/.claude/claude-tg-notify
   chmod +x ~/.claude/claude-tg-notify/notify-tg.sh
   ```

2. 创建 Telegram bot 并拿到凭据:

   - 找 [@BotFather](https://t.me/BotFather) 发 `/newbot`,得到 **bot token**;
   - 给你的 bot 发一条任意消息,然后访问 `https://api.telegram.org/bot<TOKEN>/getUpdates`,从返回里找 `chat.id` 即 **chat id**。

3. 配置凭据(不会被提交到 git):

   ```bash
   cp ~/.claude/claude-tg-notify/tg.env.example ~/.claude/claude-tg-notify/tg.env
   chmod 600 ~/.claude/claude-tg-notify/tg.env
   # 编辑 tg.env 填入 TG_BOT_TOKEN 和 TG_CHAT_ID
   ```

4. 在 `~/.claude/settings.json` 注册 hooks:

   ```json
   {
     "hooks": {
       "Notification": [
         { "hooks": [ { "type": "command", "command": "~/.claude/claude-tg-notify/notify-tg.sh" } ] }
       ],
       "PermissionRequest": [
         { "hooks": [ { "type": "command", "command": "~/.claude/claude-tg-notify/notify-tg.sh" } ] }
       ]
     }
   }
   ```

5. **重开 Claude Code 会话**(hook 配置在会话启动时锁定;`claude --resume` 可保留上下文)。改动脚本本身则即时生效,无需重开。

验证:

```bash
echo '{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"echo hello"},"cwd":"'$PWD'"}' \
  | ~/.claude/claude-tg-notify/notify-tg.sh
```

手机收到消息即配置成功。

## 文件说明

| 文件 | 用途 | 是否提交 git |
|---|---|---|
| `notify-tg.sh` | 主脚本,hook 入口 | ✅ |
| `tg.env.example` | 凭据模板 | ✅ |
| `README.md` | 本文档 | ✅ |
| `.gitignore` | 排除凭据与日志 | ✅ |
| `LICENSE` | MIT 协议 | ✅ |
| `tg.env` | 真实凭据(`TG_BOT_TOKEN` / `TG_CHAT_ID`) | ❌ .gitignore |
| `hook-debug.log` | 运行时生成,记录收到的原始 hook JSON,自动只保留 7 天 | ❌ .gitignore |

## 自定义

- **消息样式**:改脚本末尾 `read -r -d '' TEXT <<EOF` 的模板;Telegram HTML 支持 `<b> <i> <code> <pre> <a>` 等标签。
- **按工具定制内容**:在 `case "$TOOL" in` 里加分支;未匹配的工具默认展示缩进 JSON。
- **不想要 idle 提醒**:在 Notification 分支对 `notification_type == "idle_prompt"` 直接 `exit 0`。
- **日志保留天数**:改 `date -v-7d` 中的天数;不想留日志就删掉 `DEBUG_LOG` 相关三行。

## 安全

- token/chat id 只存在于 `tg.env`(chmod 600)或环境变量,脚本与仓库中无任何明文凭据。
- 若 token 意外泄露,立即到 @BotFather 用 `/revoke` 重新生成。
- `hook-debug.log` 会记录工具调用参数(可能含敏感路径/命令),已被 .gitignore 排除,请勿手动提交。

## License

MIT

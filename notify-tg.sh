#!/usr/bin/env bash
#
# Claude Code -> Telegram 通知脚本
# 用法:作为 Claude Code 的 Notification / PermissionRequest hook 调用,
# hook 通过 stdin 传入 JSON(详见同目录 README.md)。
#
# 依赖:curl、jq
#   macOS 安装 jq:  brew install jq
#
# 安全:
#   token 和 chat_id 从环境变量读取,不要硬编码进本文件。
#   推荐写在同目录的 tg.env(chmod 600,已被 .gitignore 排除)。

# ---- 定位脚本所在目录(env/log 与脚本同目录,方便整体迁移)----
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---- 读取凭据 ----
# 方式一:直接依赖已 export 的环境变量
# 方式二:从同目录的 tg.env 读取(推荐):
[ -f "$SCRIPT_DIR/tg.env" ] && source "$SCRIPT_DIR/tg.env"

BOT_TOKEN="${TG_BOT_TOKEN:?环境变量 TG_BOT_TOKEN 未设置}"
CHAT_ID="${TG_CHAT_ID:?环境变量 TG_CHAT_ID 未设置}"

# ---- 读取 hook 传入的 JSON ----
INPUT=$(cat)
DEBUG_LOG="$SCRIPT_DIR/hook-debug.log"
echo "[$(date '+%Y-%m-%d %H:%M:%S')] $INPUT" >> "$DEBUG_LOG"
# 滚动清理:只保留最近 7 天的日志(按行首时间戳字符串比较)
CUTOFF="[$(date -v-7d '+%Y-%m-%d')"
awk -v c="$CUTOFF" '$1 >= c' "$DEBUG_LOG" > "${DEBUG_LOG}.tmp" && mv "${DEBUG_LOG}.tmp" "$DEBUG_LOG"

# 提取字段(字段缺失时给默认值)
CWD=$(printf '%s' "$INPUT"        | jq -r '.cwd // empty'             2>/dev/null)
HOOK_EVENT=$(printf '%s' "$INPUT" | jq -r '.hook_event_name // empty' 2>/dev/null)
SID=$(printf '%s' "$INPUT"        | jq -r '.session_id // empty'      2>/dev/null)
SID_SHORT="${SID:0:8}"

if [ "$HOOK_EVENT" = "PermissionRequest" ]; then
  # 权限询问事件:按工具类型格式化具体内容
  TITLE="需要权限"
  TOOL=$(printf '%s' "$INPUT" | jq -r '.tool_name // "未知工具"' 2>/dev/null)
  KIND=code   # code → 放 <pre> 等宽代码块;text → 普通文本
  case "$TOOL" in
    Bash)
      DETAIL=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // ""' 2>/dev/null)
      ;;
    Edit|Write|Read|NotebookEdit)
      DETAIL=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // (.tool_input|tojson)' 2>/dev/null)
      ;;
    AskUserQuestion)
      # 走的是权限对话框机制,但语义是"提问":标题用 [短id] 等待选择 ☐ 问题header
      QHEADER=$(printf '%s' "$INPUT" | jq -r '.tool_input.questions[0].header // empty' 2>/dev/null)
      TITLE="等待选择 ☐ ${QHEADER:-向你提问}"
      BRACKET_OVERRIDE="$SID_SHORT"
      TOOL=""
      KIND=text
      # 多个问题时只推第一个,开头标注总数;选项带 description
      DETAIL=$(printf '%s' "$INPUT" | jq -r '
        (.tool_input.questions // []) as $qs | ($qs | length) as $n |
        if $n == 0 then "(无问题内容)" else
          (if $n > 1 then "(共 \($n) 个问题,以下是第 1 个)\n\n" else "" end) +
          ($qs[0] | "❓ " + .question + "\n" +
            ([.options[]?] | to_entries | map(
              "  \(.key+1)) \(.value.label)" +
              (if (.value.description // "") != "" then "\n     \(.value.description)" else "" end)
            ) | join("\n")))
        end' 2>/dev/null)
      ;;
    ExitPlanMode)
      TITLE="计划待确认"
      TOOL=""
      KIND=text
      DETAIL=$(printf '%s' "$INPUT" | jq -r '.tool_input.plan // "计划已就绪,等待你确认"' 2>/dev/null)
      ;;
    *)
      # 其他工具:缩进 JSON 展示全部参数
      DETAIL=$(printf '%s' "$INPUT" | jq '.tool_input // {}' 2>/dev/null)
      ;;
  esac
  DETAIL="${DETAIL:0:800}"
else
  # Notification 事件:permission_prompt 类型交给 PermissionRequest 推送,跳过防重复
  NTYPE=$(printf '%s' "$INPUT" | jq -r '.notification_type // empty' 2>/dev/null)
  [ "$NTYPE" = "permission_prompt" ] && exit 0
  TITLE="等待输入"
  KIND=text
  DETAIL=$(printf '%s' "$INPUT" | jq -r '.message // "需要你的输入"' 2>/dev/null)

  # idle 时从 transcript 提取最后一条助手消息(通常就是正在等你回答的问题)
  if [ "$NTYPE" = "idle_prompt" ]; then
    TRANSCRIPT=$(printf '%s' "$INPUT" | jq -r '.transcript_path // empty' 2>/dev/null)
    if [ -n "$TRANSCRIPT" ] && [ -r "$TRANSCRIPT" ]; then
      LAST_MSG=$(tail -n 200 "$TRANSCRIPT" | jq -rs '
        [ .[]? | select(.type=="assistant") | .message.content[]? |
          select(.type=="text") | .text ] | last // empty' 2>/dev/null)
      if [ -n "$LAST_MSG" ]; then
        # 过长时保留头尾(问题一般在结尾),再清理截断可能产生的残缺 UTF-8 字节
        if [ ${#LAST_MSG} -gt 2600 ]; then
          LAST_MSG="${LAST_MSG:0:1800}
…(中间省略)…
${LAST_MSG: -600}"
        fi
        LAST_MSG=$(printf '%s' "$LAST_MSG" | iconv -f UTF-8 -t UTF-8 -c 2>/dev/null || printf '%s' "$LAST_MSG")
        DETAIL="$LAST_MSG"
      fi
    fi
  fi
fi

# 如果 hook 没给 cwd,退回到当前工作目录
[ -z "$CWD" ] && CWD="$(pwd)"

# 只显示目录名(而不是完整长路径),想看完整路径就把下面一行删掉
DIR_SHORT="$(basename "$CWD")"

# 标题方括号内容:默认目录名,事件分支可覆盖(如提问类用短 session id)
BRACKET="${BRACKET_OVERRIDE:-$DIR_SHORT}"

HOST="$(hostname -s 2>/dev/null || hostname)"
TS="$(date '+%Y-%m-%d %H:%M:%S')"

# ---- 组装消息(HTML 格式,Telegram 支持部分 HTML 标签)----
# 对可能含特殊字符的内容做 HTML 转义
html_escape() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

DETAIL_E="$(html_escape "$DETAIL")"
CWD_E="$(html_escape "$CWD")"
BRACKET_E="$(html_escape "$BRACKET")"
TITLE_E="$(html_escape "$TITLE")"
TOOL_E="$(html_escape "${TOOL:-}")"

# 标题里已是短 id 时,正文不再重复 🆔
ID_SUFFIX=""
if [ -n "$SID_SHORT" ] && [ "$BRACKET" != "$SID_SHORT" ]; then
  ID_SUFFIX=" · 🆔 <code>${SID_SHORT}</code>"
fi

# code 类内容放等宽代码块,text 类直接展示
if [ "$KIND" = "code" ]; then
  BODY="<pre>${DETAIL_E}</pre>"
else
  BODY="${DETAIL_E}"
fi

read -r -d '' TEXT <<EOF
🤖 <b>[${BRACKET_E}]</b> ${TITLE_E}${TOOL_E:+ · <code>${TOOL_E}</code>}

🗂 <code>${CWD_E}</code>${ID_SUFFIX}
💻 ${HOST} · 🕒 ${TS}

${BODY}
EOF

# ---- 发送 ----
RESP=$(curl -s -X POST "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" \
  --data-urlencode "chat_id=${CHAT_ID}" \
  --data-urlencode "text=${TEXT}" \
  -d "parse_mode=HTML" \
  -d "disable_web_page_preview=true")

# 失败时把错误写到 stderr,方便在 Claude Code 里排查
if ! printf '%s' "$RESP" | grep -q '"ok":true'; then
  echo "Telegram 发送失败: $RESP" >&2
  exit 1
fi

exit 0

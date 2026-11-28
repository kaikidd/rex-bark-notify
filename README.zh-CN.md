# Rex Bark Notify (OSC 7501)

**简体中文** · [English](README.md)

基于 **Rex 官方 Lua 事件脚本模型**与最新 **OSC 7501（Program Status Protocol）** 的 Bark 推送通知工具。当 Rex 终端中的 Coding Agent（Claude Code、Codex、Gemini CLI 等）或任意支持 OSC 7501 的命令行程序完成工作（`done`）、需要处理（`blocked`，含 `permission`/`question`/`auth` 细分）或执行出错（`error`）时，自动通过 Bark 向 iPhone 推送通知。

纯 **Rex 内置 Lua 5.1 + 系统 `curl`** 实现，**零 Node.js / npm 运行时依赖**，直接复用 Rex 服务端连接获取 Session、Window、Block 与终端标题上下文，并通过 `rex.exec.start(..., { detach = true })` 异步推送，不阻塞事件循环。

```text
✓ Claude Code · 完成
backend / Implement login API
Implemented login API and unit tests
App: claude-code
Block: …b68a9a

⚠ Claude Code · 需要授权
backend / Fix database migration
Approve running database migration?
App: claude-code
Block: …b68a9b

✕ terraform · 执行出错
infra / EU West
Apply failed: IAM permission denied
App: terraform
Block: …b68a9c
```

## 环境要求

- **Rex**（已在本机 `rex 0.1.0-preview.25`、API revision 24 核验通过），支持 `rex do` 与 `terminal.program_status_changed`（OSC 7501）。
- 系统自带 **`curl`**（macOS、主流 Linux、Windows 10/11 均默认内置）。
- iPhone 已安装 Bark、允许通知，并持有有效的设备推送密钥。
- 运行 Rex 的机器能够访问 `api.day.app` 或你的自建 Bark 服务。

## 快速开始

在仓库根目录执行（在 Rex 终端内 `rex` 已自动在 `PATH` 中；若在 Rex 外部终端运行，可使用 `/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex`）：

### 1. 初始化配置文件

```sh
rex do bark-notify.lua cmd=init
```

默认会在 `~/.config/rex/bark-notify.json`（若设置了 `XDG_CONFIG_HOME` 则为 `$XDG_CONFIG_HOME/rex/bark-notify.json`；Windows 为 `%AppData%\rex\bark-notify.json`）创建 `0600` 权限的配置，不会覆盖已有文件。

打开 `~/.config/rex/bark-notify.json`，替换 `YOUR_BARK_KEY`：

```json
{
  "bark_url": "https://api.day.app/YOUR_BARK_KEY",
  "locale": "zh-CN"
}
```

### 2. 检查配置、预览并发送测试通知

```sh
rex do bark-notify.lua cmd=check
rex do bark-notify.lua cmd=preview state=done
rex do bark-notify.lua cmd=preview event=fixtures/blocked.json
rex do bark-notify.lua cmd=test state=done
rex do bark-notify.lua cmd=test state=blocked
rex do bark-notify.lua cmd=test state=error
```

- `cmd=check`：严格校验配置与 Bark 地址，**不发送网络请求**。
- `cmd=preview`：打印最终渲染的 Bark JSON，**不发送网络请求**，也不输出密钥。
- `cmd=test`：发送带 `[TEST / 测试]` 前缀的真实测试通知（绕过 `enabled` 和状态开关）。

### 3. 启动常驻 OSC 7501 监听

按照 Rex 官方文档推荐的方式，使用 `rex do ... --all` 监听所有会话（包括之后新建的会话）：

```sh
rex do bark-notify.lua --all
```

> 说明：Rex 官方规定 `~/.config/rex/init.lua` 不会接收事件（`rex.on` 仅在 `rex do` 脚本中生效），因此监听进程需要通过 `rex do bark-notify.lua --all` 运行。

### 4. 可选：macOS 后台自启（LaunchAgent）

如果希望开机自动在后台监听、异常自动拉起：

```sh
./scripts/install-launchd.sh install
./scripts/install-launchd.sh status
# 卸载：
./scripts/install-launchd.sh uninstall
```

日志位于 `~/Library/Logs/rex-bark-notify/stderr.log`。修改 `~/.config/rex/bark-notify.json` 后下次事件自动生效，无需重启监听进程。

### 5. 可选：在 Rex 命令面板注册动作（`init.lua`）

将 [init.lua.example](init.lua.example) 合并到 `~/.config/rex/init.lua`：

```lua
local bark_notify_dir = os.getenv("HOME") .. "/rex-bark-notify"
package.path = bark_notify_dir .. "/?.lua;" .. package.path
require("src.actions").register()
```

然后执行 `rex config reload`，即可在命令面板（`Cmd+Shift+P`）或 CLI 直接调用：

```sh
rex do bark_check
rex do bark_preview state=blocked
rex do bark_test_done
rex do bark_test_blocked
rex do bark_test_error
rex do bark_mute            # 弹出 rex.ui.pick 免打扰选择菜单
rex do bark_mute choice=30m # 或直接 CLI 静音 30m / 1h / block / session / resume
```

也可在 `init.lua` 中为免打扰菜单绑定快捷键（例如 `rex.bind("cmd+shift+m", "bark_mute")`）。

## OSC 7501 协议支持特性

- **三态通知**：支持 `done`（完成）、`blocked`（需要处理）、`error`（执行出错）；`working` 与 `idle` 自动忽略并重置去重状态。
- **`blocked.kind` 精准文案**：
  - `permission` → `需要授权` / `Permission needed`
  - `question` → `等待回答` / `Input needed`
  - `auth` → `需要认证` / `Auth required`
- **真实上下文消息**：优先展示程序上报的 `record.msg`（已清理控制字符与 Unicode 双向覆盖符）；缺失时自动回退为双语默认文案。
- **多子记录与 `effective_app` 继承**：支持同一个终端内多个子 `id`（如 `worker/1`、`deploy/eu-west`）独立去重与限流，并直接使用 Rex 计算好的 `effective_app`。
- **锁屏自动已读撤回 + 原地更新（Bark `id` + `delete`）**：
  - 默认按 `(block_id, record_id)` 生成稳定且 ≤ 64 字节的 Bark `id`（`replace_by_record: true`），同一窗格从 `blocked → done` 原地刷新手机通知，不再叠加刷屏。
  - 当你在电脑上处理完审批、状态回到 `working`/`idle`，或记录被清除 / 窗格关闭时，自动发送 `{ id, delete: "1" }` 撤回锁屏通知（`auto_dismiss: true`；iOS 端需在系统设置中为 Bark 开启「后台 App 刷新」）。
- **宽限期防打扰（Grace Period）**：
  - 默认 `grace_ms: 8000`（8 秒，支持按 `states.<state>.grace_ms` 单独配置，如 `error` 设为 `0` 立即推送）。
  - 收到 `done`/`blocked` 先用 Rex 原生 `rex.after` 挂起倒计时；若宽限期内你在电脑上响应（回到 `working`/`idle` 或记录清除），直接取消推送，**手机零打扰**；超时未处理才正式推给手机。
- **任务耗时统计与短任务过滤**：
  - 自动记录每个 `(block_id, record_id)` 从首次 `working` 到结束的耗时（优先使用 Rex 事件自带微秒级 `record.updated_at`），提供 `{duration}` / `{duration_line}` 模板变量（如 `耗时: 4分18秒`）。
  - 默认 `min_working_ms: 15000`（15 秒）：运行不足 15 秒的 `done` 自动跳过不扰民；`blocked` 与 `error` 不受此限制照常提醒。
- **两段式分级催促（Gentle → Critical Escalation）**（按需开启）：
  - 设置 `"escalation": { "enabled": true }` 后，首次进入 `blocked` 先发送温和通知（默认 `timeSensitive` + `call: "0"`），不吓人。
  - 默认 60 秒后（`after_ms: 60000`）主动调用 `com.superlogical.terminal.program_status` 二次核实：若该记录仍卡在同一个 `blocked` 状态且未静音，则在同一 Bark `id` 上原地升级为 `critical` + `call: "1"` + `alarm` 强提醒。
- **一键免打扰（`rex.ui.pick` 原生菜单 + 状态文件联动）**：
  - 通过命令面板 `bark_mute`（可绑快捷键 `cmd+shift+m`）弹出原生列表：静音 30 分钟 / 静音 1 小时 / 静音或取消静音当前窗格 / 静音或取消静音当前会话 / 立即恢复。
  - 状态原子写入 `~/.config/rex/bark-notify-mute.json`（可用 `REX_BARK_MUTE_FILE` 覆盖），watcher 实时生效、到点自动恢复；也支持 CLI `rex do bark-notify.lua cmd=mute choice=30m|1h|resume|status`。
- **缺失 `msg` 时自动抓拍终端末行 + 脱敏（`com.superlogical.terminal.format`）**（默认关闭，按需开启）：
  - 设置 `"screen_excerpt": { "enabled": true }` 后，当程序上报状态未附带 `record.msg` 时，自动读取终端最后 N 行有效输出（过滤空行/分隔线/裸提示符），内置脱敏常见 API Key、Token、JWT、URL 凭据与密码字段，填入正文和/或 Bark `copy` 字段（长按通知一键复制）。
- **安全与隐私**：
  - 通过 `curl -q --config -` 从 `stdin` 传入 URL、Headers 和 JSON Body，**Bark 密钥和通知内容绝不出现在进程参数（`ps`）中**。
  - 禁用 `~/.curlrc` 与自动重定向，限制响应体 ≤ 64 KiB，错误日志脱敏不回显 URL 或密钥。
  - 监听 `terminal.program_status_removed`、`block_closed`、`session_destroyed` 自动清理内存状态。

## 默认方形头像

内置 23 种主流 Coding Agent 名称与 OSC 7501 `app` 别名（如 `claude-code`、`gemini-cli`、`cursor-agent` 等），其中 19 种附带经过 Bark 真机验证的 **LobeHub 640×640 PNG 图标**。详见 [docs/AVATARS.md](docs/AVATARS.md)。

关闭全部默认头像：

```json
{
  "notification": { "icon": false }
}
```

## 配置项详解

完整扩展示例见 [config.example.json](config.example.json)。

| 配置项 | 默认值 | 说明 |
| --- | --- | --- |
| `bark_url` | 发送时必填 | 含设备密钥的完整地址（如 `https://api.day.app/KEY`）或自建 `/push` 地址。 |
| `device_key` | 不设置 | `/push` 端点必填；密钥已在路径中时不能同时设置。 |
| `enabled` | `true` | 自动通知总开关。 |
| `locale` | `"zh-CN"` | 支持 `"zh-CN"`、`"en"`。 |
| `timeout_ms` | `5000` | 单次请求超时毫秒数（整数，100–10000）。 |
| `retries` | `1` | 临时错误（网络/超时/429/5xx）重试次数（整数，0–2，退避 250ms/500ms）。 |
| `dedup_window_ms` | `3000` | 同一 `(block_id, record_id)` 相同内容去重窗口（整数，0–60000）。 |
| `rate_limit_ms` | `1000` | 同一 `(block_id, record_id)` 最小通知间隔（整数，0–60000），防止刷屏。 |
| `grace_ms` | `8000` | 离开电脑才响的宽限期毫秒数（整数，0–300000，设 `0` 关闭）；可在 `states.<state>.grace_ms` 单独覆盖。 |
| `min_working_ms` | `15000` | 短任务过滤阈值毫秒数（整数，0–3600000，设 `0` 关闭）；仅过滤短耗时 `done`，不影响 `blocked`/`error`。 |
| `replace_by_record` | `true` | 是否按 `(block_id, record_id)` 自动生成 Bark `id` 以原地覆盖更新通知。 |
| `auto_dismiss` | `true` | 当终端恢复 `working`/`idle`、状态清除或窗格关闭时，自动发 `delete: "1"` 撤回已推送的锁屏通知。 |
| `escalation` | 关闭 | 两段式催促：`enabled`、`after_ms`（默认 `60000`）、`states`（默认 `["blocked"]`）、`initial_notification`、`notification`。 |
| `screen_excerpt` | 关闭 | 终端末行抓拍与脱敏：`enabled`、`only_when_msg_missing`（默认 `true`）、`lines`（1–10，默认 `3`）、`max_chars`（40–1000，默认 `240`）、`target`（`body`/`copy`/`both`）。 |
| `uuremote` | 关闭 | UU 远程一键跳转：`enabled`、`anonymous_device_id`、`window_type`（0 全屏 / 1 画中画）、可选 `callback`。 |
| `notification` | 内置模板 | 全局 Bark 字段与通知模板。 |
| `states` | 三态全开 | `done`、`blocked`、`error` 独立开关与 `notification` 覆盖。 |
| `apps` | 内置名称 | 按事件 `app_id`（精确区分大小写，如 `"claude-code"`、`"codex"`、`"terraform"`）配置 `name`、`notification`、`states`。 |

> **移除继承字段提示**：由于 Rex 内置 Lua 的 `rex.json.decode` 会将 JSON `null` 解析为 `nil`，本工具统一使用 **`false`** 移除任意继承的可选字段（如 `"icon": false`、`"url": false`、`"call": false`、`"volume": false`）；可选字符串字段也可使用 `""` 移除。

### 通知字段与覆盖优先级

支持全部常用 Bark 字段：`id`、`title`、`subtitle`、`body`、`group`、`sound`、`icon`、`url`、`level`（`active`/`passive`/`timeSensitive`/`critical`）、`call`（`0`/`1`/`"0"`/`"1"`，发送时自动转字符串）、`volume`（`0`–`10` 数字，发送时自动转字符串）、`badge`（`0`–`99999`）、`isArchive`（`0`/`1`）、`copy`。

5 层覆盖顺序（后者覆盖前者）：

1. 内置默认值（含匹配的 LobeHub PNG 头像和启用时的 UU 远程链接）
2. 全局 `notification`
3. `states.<state>.notification`
4. `apps.<app_id>.notification`
5. `apps.<app_id>.states.<state>.notification`

### 模板变量

| 变量 | 说明 |
| --- | --- |
| `{app}` | 配置 `apps.<id>.name` → 内置友好名称 → `app_id` → `App` |
| `{app_id}` | `effective_app` → `app` → `owner.name` → `unknown` |
| `{state}` | `done`、`blocked` 或 `error` |
| `{state_label}` | 本地化状态标签（`blocked` 带 `kind` 时显示对应细分标签，如 `需要授权`） |
| `{emoji}` | `✓` / `⚠` / `✕` |
| `{kind}` / `{kind_label}` | `permission` / `question` / `auth` 及其本地化标签 |
| `{msg}` | 清理后的原始 OSC 7501 `record.msg`（缺失为空） |
| `{message}` | `{msg}` 非空时取 `{msg}`，否则取本地化默认说明句 |
| `{title}` / `{record_id}` | 子记录标题与路径 ID（如 `EU West`、`deploy/eu-west`） |
| `{progress}` | 进度百分比（如 `40%`，缺失为空） |
| `{session}` / `{session_id}` | Rex Session 名称与完整 ID |
| `{window}` / `{window_id}` | 所在 Window（Tab）名称与完整 ID |
| `{block}` | `record.title` → 自定义 Block 标签 → 终端标题 → 默认标签 → 短 ID |
| `{block_id}` / `{block_short_id}` | 完整 Block ID 与末尾 6 位短 ID（如 `…b68a9a`） |
| `{block_label}` / `{terminal_title}` | 原始 Block 标签与终端标题 |
| `{duration}` / `{duration_line}` | 任务耗时（如 `4分18秒`）与带换行的 `耗时: 4分18秒`（未知时为空，不留空行） |
| `{screen_excerpt}` | 开启 `screen_excerpt` 时抓拍并脱敏后的终端末行文本（未启用或未抓拍时为空） |

模板单次替换，防止二次展开；`title`/`subtitle`/`group` 限制 240 字节、`body` 限制 1600 字节（UTF-8 字符安全截断），总 JSON 不超过 3000 字节。

### 点击通知跳转到 UU 远程

在 `~/.config/rex/bark-notify.json` 中合并以下字段（支持全屏 `window_type: 0` 与画中画 `window_type: 1`）：

```json
{
  "uuremote": {
    "enabled": true,
    "anonymous_device_id": "绑定回调返回的原始设备标识",
    "window_type": 0,
    "callback": ""
  }
}
```

- 仅打开 App 不指定电脑时，可简写为 `"uuremote": { "enabled": true }`（生成 `uuremote://external`）。
- 填写 `anonymous_device_id`（原始未 URL 编码值）后自动生成 `uuremote://external/device/control?anonymous_device_id=...&window_type=0&callback=`。
- 如需获取 `anonymous_device_id`，可参照 [UU 远程官方集成指南](https://github.com/netease-uuyc/uuremote-integration-guide) 发起 `uuremote://external/device/authorize?callback=...&nonce=...` 绑定流程。

### 重复响铃与重要警告音量

```json
{
  "states": {
    "blocked": {
      "enabled": true,
      "notification": {
        "level": "critical",
        "call": "1",
        "sound": "alarm",
        "volume": 5
      }
    }
  }
}
```

### 环境变量覆盖

- `REX_BARK_CONFIG`：指定配置文件路径。
- `BARK_URL` / `BARK_DEVICE_KEY`：覆盖配置文件中的推送端点与密钥。

## 测试与验证

```sh
# 1. 运行纯 Lua 单元测试（LuaJIT 或 Rex Lua 5.1 均可）
luajit test/run.lua
rex do test/run.lua

# 2. 运行隔离的真实 Rex + OSC 7501 + Mock HTTP 全链路集成测试（不触碰日常 Rex 会话与配置）
python3 scripts/verify_rex.py
```

详细验证记录见 [docs/VALIDATION.md](docs/VALIDATION.md)。

## 项目结构

```text
bark-notify.lua          主入口（watch 常驻监听 + init/check/preview/test/event）
init.lua.example         可选的 ~/.config/rex/init.lua 命令面板动作接入示例
config.example.json      完整配置示例
src/
  util.lua               UTF-8 安全截断、不可信文本过滤、URL 解析/编码、JSON 编解码
  agents.lua             23 种 Agent 名称、OSC 7501 别名与 LobeHub PNG 头像映射
  config.lua             配置加载、0600 初始化、严格校验与脱敏报错
  message.lua            OSC 7501 解析、双语文案、5 层覆盖与单次模板渲染
  bark.lua               curl -q -K - 同步/异步非阻塞推送、禁重定向、超时与重试
  watcher.lua            Rex OSC 7501 实时监听、上下文补全、去重、限流与内存清理
  actions.lua            Rex init.lua 命令面板动作注册模块
scripts/
  install-launchd.sh     macOS LaunchAgent 后台自启管理脚本
  verify_rex.py          独立隔离 Rex 服务端 + OSC 7501 + 本地 HTTP Mock 集成测试
fixtures/                OSC 7501 done / blocked / error 示例事件
test/                    纯 Lua 单元测试套件
```

使用 [MIT 许可证](LICENSE)。

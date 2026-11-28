# Square Avatars / 方形头像

Default avatars use pinned **LobeHub 640×640 PNG** brand icons (`@lobehub/icons-static-png@1.97.0/light/<slug>.png`). PNG is used rather than WebP because Bark's iOS notification extension passes cached raw image bytes to `INImage(imageData:)`, where WebP failed on real iOS devices while PNG rendered reliably.

默认使用固定版本的 **LobeHub 640×640 PNG** 品牌图标（`@lobehub/icons-static-png@1.97.0/light/<slug>.png`），避开 Bark 通知扩展在 iOS 真机上 WebP 头像不显示的问题。

## Coverage / 覆盖清单

| Canonical ID | Display Name | OSC 7501 Aliases | LobeHub PNG Slug |
| --- | --- | --- | --- |
| `claude` | Claude Code | `claude-code`, `claude_code` | `claudecode` |
| `codex` | Codex | — | `codex` |
| `gemini` | Gemini CLI | `gemini-cli`, `gemini_cli` | `geminicli` |
| `cursor` | Cursor Agent | `cursor-agent`, `cursor_agent` | `cursor` |
| `agy` | Antigravity CLI | `antigravity`, `antigravity-cli` | `antigravity` |
| `opencode` | OpenCode | — | `opencode` |
| `pi` | Pi | — | `pi` |
| `copilot` | GitHub Copilot CLI | `github-copilot`, `github_copilot`, `copilot-cli` | `githubcopilot` |
| `cline` | Cline | — | `cline` |
| `devin` | Devin CLI | `devin-cli` | `devin` |
| `mastracode` | MastraCode | `mastra` | `mastra` |
| `kimi` | Kimi Code CLI | `kimi-code`, `kimi_code` | `kimi` |
| `kiro` | Kiro CLI | `kiro-cli` | `kiro` |
| `amp` | Amp | — | `amp` |
| `grok` | Grok CLI | `grok-cli` | `grok` |
| `hermes` | Hermes Agent | `hermes-agent`, `hermes_agent` | `hermesagent` |
| `kilo` | Kilo Code CLI | `kilo-code`, `kilo_code` | `kilocode` |
| `qodercli` | Qoder CLI | `qoder` | `qoder` |
| `qwen` | Qwen Code | `qwen-code`, `qwen_code` | `qwen` |
| `omp` | OMP | — | *(none / Bark default)* |
| `droid` | Droid | — | *(none / Bark default)* |
| `maki` | Maki | — | *(none / Bark default)* |
| `muse` | Muse | — | *(none / Bark default)* |

## Override or Disable / 覆盖或关闭

Disable all default avatars / 关闭全部默认头像：

```json
{
  "notification": { "icon": false }
}
```

Override a specific OSC 7501 `app` / 为指定 `app` 设置自定义图标：

```json
{
  "apps": {
    "terraform": {
      "name": "Terraform",
      "notification": { "icon": "https://your-domain.example/icons/terraform.png" }
    }
  }
}
```

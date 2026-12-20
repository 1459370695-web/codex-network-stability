# Codex Network Stability

一个面向 macOS 的 **Codex / ChatGPT 反复 `Reconnecting 1/5…` 的公开排查方法**，包含可安装的 Agent Skill、可复用脚本和一次经过日志验证的实测记录。

独立维护，不是 OpenAI 官方项目。只使用你自己已有的合规网络与订阅；本项目不提供代理节点或订阅。

[Skill 入口](skills/codex-network-stability/SKILL.md) · [实测复盘](skills/codex-network-stability/references/2026-12-20-case.md) · [指标快照](skills/codex-network-stability/references/metrics-snapshots.json) · [日志统计脚本](skills/codex-network-stability/scripts/codex_log_metrics.py) · [探针脚本](skills/codex-network-stability/scripts/probe.sh)

## 30 秒结论

如果 Codex 日志里同时出现 `failed to connect to Responses WebSocket`、`retrying response stream`、`falling back to HTTP`，不要先怪模型或账号。**先检查“系统代理已开启”是否真的接管了 Codex 的每一条连接。**

本次现场看到：

- 一部分 Codex socket 走系统代理 `127.0.0.1:7993`，另一部分却直接连接外部 443，停在 `SYN_SENT`；直连 4–5 秒超时，显式走代理则 HTTP 200。
- 把接管方式从“HTTP/HTTPS 系统代理”换成 **Packet Tunnel / TUN + 全局代理**后，默认路由走 `utun7`，真实 Codex Responses WebSocket 握手得到 **101**。
- 切换后连续 27 分 30 秒：**116 次完成模型响应，0 重试、0 WebSocket 建连失败、0 HTTP 回退**；切换前同口径 30 分钟为 97 次响应、35 重试、18 次 WS 失败、7 次 HTTP 回退。

> 核心不是“换了一个更快的节点”，而是 **让包括 WebSocket 在内的所有 Codex 出站流量完整进入一个已验证可用的隧道**，并清理旧代理残留。同一服务商、同名节点「美国 aw1」即可完成这次切换；旧客户端用 UniClash，新客户端用 Shadowrocket（仅为本机实测环境，不要求必须用同款）。

## 排查路径

```text
Reconnecting / failed WebSocket / retry / fallback
        │
        ├─ 记录基准：时间、代理、节点、路由、DNS、socket、日志计数
        │
        ├─ lsof -nP -iTCP | grep -iE 'codex|chatgpt'
        │     ├─ 只有 127.0.0.1:7993  ── 继续看日志/节点/服务端
        │     └─ 代理连接 + 到外部 443 的 SYN_SENT 同时出现
        │           └─ 系统代理接管不完整的强线索
        │
        ├─ 用显式 -x 测代理，直接测直连；比较 DNS/TCP/TLS
        ├─ 准备 TUN 客户端（不动原客户端配置）
        ├─ 断开旧客户端 → 确认系统代理归零 → 启动 TUN → 确认 utun 与 DNS
        ├─ 清理旧客户端残留连接（断开不等于旧 socket 消失）
        │
        └─ 验收：Codex 日志出现 Responses WebSocket 101
              + 连续 10 次以上模型响应 0 重试
              + 尽量 30 分钟 0 WS 失败 / 0 HTTP 回退
              + 真实开发任务（或原线程）继续成功
```

## 三个最容易踩的坑

1. **curl 不会自动使用 macOS 系统代理。** 必须显式 `curl -x http://127.0.0.1:<port>` 才是代理路径；普通 curl 测的是直连。
2. **网页能开 ≠ WebSocket 正常。** 无认证访问 Codex 的 WS 路径通常是 401/403；最终要看 Codex 自己的日志：`successfully connected to Responses WebSocket status=101`，以及之后真的有模型响应。
3. **断开系统代理后仍有残留连接。** 本次 UniClash 显示「未连接」后 7993 无监听，但 `lsof` / `netstat -anv` 显示旧连接仍 `ESTABLISHED` 且字节数在增长。正常退出旧客户端后，7993 的监听和连接才归零。只关开关不够干净。

## 实测对照

| 指标（同口径） | 切换前 30 分钟 | 切换后 27 分 30 秒 |
|---|---:|---:|
| 完成模型响应（`post sampling token usage` 计数） | 97 | **116** |
| 重试 | 35 | **0** |
| Responses WebSocket 建连失败 | 18 | **0** |
| HTTP 回退 | 7 | **0** |
| 每 100 次完成响应对应的重试数 | 36.1 | **0** |
| 每 100 次完成响应对应的 WS 失败数 | 18.6 | **0** |
| 每 100 次完成响应对应的 HTTP 回退数 | 7.2 | **0** |

说明：

- 日志没有单一“模型请求次数”字段；上表用相同定义的 `post sampling token usage` 记录数表示「完成模型响应」作为计数代理，前后一致。
- 「优化后」窗口从第一次 WS 101 开始；VPN 授权过渡期单独看，不计入。
- 日志会轮转删除旧行。基准和中间快照已冻结在 `metrics-snapshots.json`；最终 116 的计数重建方法也写在里面。
- **提前停止了观察：只有 27 分 30 秒，不是完整 30 分钟。** 21:29:45 时已经完成 12 次响应、0 重试，超过“连续 10 次”的验收点。

详细证据、前后探针摘要、失败信息与限制见[实测复盘](skills/codex-network-stability/references/2026-12-20-case.md)。

## 安装与使用

仓库中的 `skills/codex-network-stability/` 是符合 Agent Skill 目录结构的技能（`SKILL.md` + `references` + `scripts`）。

**安装：** 把 `skills/codex-network-stability` 复制到你的 Agent 的 skills 目录即可。本机 DSH 的用户级目录是 `~/.dsh/skills`；Codex 是 `${CODEX_HOME:-$HOME/.codex}/skills`。若已有同名 skill，先检查再覆盖。

```sh
# 例：DSH
mkdir -p ~/.dsh/skills
cp -R skills/codex-network-stability ~/.dsh/skills/

# 例：Codex
mkdir -p "${CODEX_HOME:-$HOME/.codex}/skills"
cp -R skills/codex-network-stability "${CODEX_HOME:-$HOME/.codex}/skills/"
```

然后在新会话中这样请求：

> 使用 `codex-network-stability`，先只读排查我的 macOS Codex 为什么反复 Reconnecting。请给出基线、网络接管证据和 WebSocket 验收结果；切换前先确认是否有正在运行的 Codex 任务并取得我的授权。

## 单独使用脚本

需要 Python 3.9+ 和 macOS 的 `scutil`、`lsof`、`curl` 等系统工具。脚本只读本地日志/网络状态，不写配置。

```sh
# 最近 30 分钟日志聚合；不会输出日志正文或凭据
python3 skills/codex-network-stability/scripts/codex_log_metrics.py --last-minutes 30

# 指定稳定窗口（时间按本机本地时区）
python3 skills/codex-network-stability/scripts/codex_log_metrics.py \
  --since '2026-12-20 21:26:52' --until '2026-12-20 21:54:22'

# 网络探针：label, 可选显式代理 URL；结果保存在 PROBE_OUT
PROBE_OUT="$PWD/probe-before.txt" \
  bash skills/codex-network-stability/scripts/probe.sh before http://127.0.0.1:7993

# 测试本仓库的统计脚本
python3 -m unittest discover -s tests -v
```

`codex_log_metrics.py` 不会把 `feedback_log_body` 打出来。注意它的窗口计数也会受日志轮转影响：**做前后比较时按时间连续截图/保存指标，不要看到数变小就误以为改善了。**

## 这个方法不是什么

- 不是“改一下超时/多试几次”的掩盖。没有改 Codex 内部程序，也没有隐藏重连提示。
- 不是保证所有 `Reconnecting` 都是系统代理问题。若没有“代理连接 + 直连 SYN_SENT”的线索，继续按 `SKILL.md` 的顺序单变量排查：原节点确认 → 其他美国节点 → 日本 → 新加坡，再检查服务商 WS 支持与 Codex 版本已知问题。
- 本次未做完整的因果隔离：同时换了客户端与接管方式，无法单独断言旧节点服务商是否限 WebSocket。没有测试 30 分钟以上的长稳定性或睡眠切换。
- 切换后观察到非模型遥测 Statsig（`ab.chatgpt.com`）的 `network request failed` 日志；该域 DNS/TCP/TLS 可达，未影响已验收的模型 Responses，根因未查。
- 不包含原始订阅链接、账号、凭据或用户会话 ID；本仓库的脚本也不会读取或输出这些内容。

## 参考

- OpenAI Help Center：[Network recommendations for ChatGPT errors on web and apps](https://help.openai.com/en/articles/9247338-network-recommendations-for-chatgpt-errors-on-web-and-apps)。其中列出了 ChatGPT/Codex 的 WebSocket 要求（TCP 443，允许 `Upgrade: websocket`，以及不得被 TLS 检查提前关闭等）。
- 具体版本、路径与数字：见 [实测复盘](skills/codex-network-stability/references/2026-12-20-case.md) 和 [指标快照](skills/codex-network-stability/references/metrics-snapshots.json)。

## License

MIT，见 [LICENSE](LICENSE)。

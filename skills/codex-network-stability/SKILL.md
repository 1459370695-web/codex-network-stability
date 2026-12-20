---
name: codex-network-stability
description: 当 macOS 上的 Codex/ChatGPT 频繁显示“Reconnecting 1/5…”或日志出现 Responses WebSocket 建连失败、connection reset/timeout、HTTP 回退，或需要确认系统代理/VPN 是否完整接管 Codex 流量时使用。包含可复用的基准测量、UniClash→Shadowrocket(TUN) 对照切换、WebSocket 验收与回退流程。
---

# Codex / ChatGPT 网络稳定性诊断与修复

这个 skill 来自 2026-12-20 在本机 macOS 上的一次成功实测。目标不是“网页能打开”，而是让 **Codex 的真实 Responses WebSocket 回路稳定**。普通 HTTPS 200、测速成功、甚至未认证的 HTTP 请求，都不能证明 WebSocket 问题已解决。

## 安全与边界

- 先只读采基准。切换网络前，确认是否有正在运行的 Codex 回合，并取得用户明确授权；运行中的任务可能被打断。
- 使用现有付费订阅和本机客户端。不购买服务，不删除/覆盖已有订阅、节点、配置，不把订阅链接写入终端日志、文档或聊天，不使用在线订阅转换。
- 一次只改一个因素；未变好就恢复原连接。不要修改 Codex 内部程序、隐藏重连提示或简单增加重试次数。
- 订阅 URL 只留在本机剪贴板/目标客户端内。读取时只校验长度/哈希/协议，绝不打印原值。
- 不要未经授权重启电脑或强制退出正在执行任务的 Codex。

## 先记住三个判断

1. **系统代理开启 ≠ Codex 所有连接都被接管。** 用 `lsof -nP -iTCP | grep -iE 'codex|chatgpt'` 找两类证据：正常走 `127.0.0.1:<proxy-port>` 的连接，以及**直连外部 443 且停在 `SYN_SENT`** 的连接。两者同时出现是「接管不完整」的强线索。
2. **系统代理设置不等于 curl 的默认代理。** curl 不读 macOS `scutil --proxy`；要测代理路径需显式 `curl -x http://127.0.0.1:<port>`。必要时分别测 direct 和 explicit-proxy。
3. **能打开网页 ≠ WebSocket 正常。** 成功验收必须看到 Codex 日志里 `successfully connected to Responses WebSocket status=101`，并看到真实模型响应继续到达。

## 1. 只读基线

记录时间、OS、代理软件版本、节点、模式；保存到工作区，别覆盖原配置：

```bash
date '+%F %T %Z'
scutil --proxy
scutil --nc list
route -n get default
scutil --dns | sed -n '1,80p'
ifconfig
lsof -nP -iTCP | grep -iE 'codex|chatgpt'
lsof -nP -iTCP -sTCP:LISTEN | grep -E ':(7993|1082)\b'
```

同时看 `~/Library/Logs/com.openai.codex/`，但主要指标在 `~/.codex/logs_2.sqlite`（只读打开）。用户给出的基础聚合 SQL 是：

```sql
SELECT date(ts,'unixepoch','localtime') AS day,
  SUM(target='codex_core::responses_retry' AND feedback_log_body LIKE '%retrying response stream%') AS retries,
  SUM(target='codex_core::client' AND feedback_log_body LIKE '%falling back to HTTP%') AS http_fallbacks,
  SUM(target='codex_api::endpoint::responses_websocket' AND feedback_log_body LIKE '%failed to connect%') AS ws_failures
FROM logs GROUP BY day ORDER BY day DESC LIMIT 7;
```

**冻结基准**：Codex 日志会滚动删旧行；24 小时累计数字在查询后会变。把原始聚合结果和查询时间写入报告副本，或周期性把只含数字的 JSON 快照写到工作区。不要依赖事后重跑同一段历史。`scripts/codex_log_metrics.py` 可按时间窗口输出指标。

**统一口径**（前后必须一样）：

- 「模型请求次数」没有单一原生字段；用 `codex_core::session::turn` 中含 `post sampling token usage` 的记录数作为**完成模型响应数**，并明确标注这是计数代理。
- 重试：`target='codex_core::responses_retry'`（收到 `retrying response stream` 的一致）。
- WS 失败：`target='codex_api::endpoint::responses_websocket'` 且 body 含 `failed to connect`。
- HTTP 回退：`target='codex_core::client'` 且 body 含 `falling back to HTTP`。
- 比较**同长度窗口**或按完成响应数归一化（每 100 次完成响应对应的重试/失败数），不要直接比 1 小时和 5 分钟累计量。
- **「优化后」窗口从第一次 101 成功建连开始**，不要把断网/授权过渡期的失败算进去，也不要只截取一小段成功时间来美化结果。

## 2. 诊断顺序

1. 先确认不是账号/模型/服务状态问题；查看 Codex 重试的真实 error kind（`request_timeout`、`stream`、`Connection reset by peer (os error 54)` 等）。
2. 看 Codex socket：找直连 `SYN_SENT`；看是否只部分走系统代理。
3. 检查原客户端节点、模式、DNS、IPv6、代理端口是否残留。/etc/hosts、网络扩展、第二个 VPN 也排除掉。
4. 做小范围、可比较的探针：
   - DNS：系统解析、`dig <host> A`；注意 DNS 污染或假 IP。
   - TCP 443：`nc -vz -G 4 -w 4 <host> 443`。
   - TLS：curl 的 `time_appconnect`、`ssl_verify_result`，或 `openssl s_client`。
   - WebSocket：对 `https://chatgpt.com/backend-api/codex/responses` 做 HTTP/1.1 Upgrade 探测；无认证通常是 401/403，这是路径可达性，**不是** 101 成功。
   - `github.com` 用普通 HTTPS 和 `git ls-remote https://github.com/openai/codex.git HEAD` 验证。
5. 只有在单变量切换后，用真实 Codex 请求并持续看日志验证。不要只测网站/测速；不要编造或预填用户没有提供的数字。

## 3. 准备替代接管（本次用 Shadowrocket）

1. 保留原客户端所有配置，记录当前状态，然后查看替代客户端是否已有订阅/节点，避免覆盖。
2. 从原客户端（本次为 UniClash「我的 → 小火箭订阅（扫码 / 复制）」）复制现有订阅本机链接；只在本机剪贴板/目标 app 内使用，不输出、不转换、不上传。
3. 在 Shadowrocket 新增 **Subscribe** 类型订阅（备注可用「原订阅」），更新后确认节点加载。
4. 选和原节点同名的「美国aw1」。设置：全局路由=代理；启用回退（自动节点切换）=关；按需连接=关；HTTPS 解密/MITM=关；DNS 先保留默认。
5. 记下旧代理端口（本次 7993）和新客户端端口（本次 1082）。在切换前将所有准备做好，避免长时间断网。

## 4. 切换与清理残留

1. 确认授权后，关闭原客户端连接：本次 UniClash 首页「点击断开」后显示「未连接」。
2. 立刻确认：

```bash
scutil --proxy                              # HTTP/HTTPS/SOCKS/PAC 应为 0
lsof -nP -iTCP:7993 -sTCP:LISTEN             # 应无监听
scutil --nc list                             # 应没有已连接的替代 VPN
route -n get default                         # 仍 en0/原网关
```

3. 打开 Shadowrocket VPN 开关。macOS 会先弹 Shadowrocket「安装 VPN 配置文件」确认；随后 **`UserNotificationCenter` 的系统 VPN 授权提示**会要求用户点「允许」。在 DSH CUA 中，普通 `cua.listApps()` 不一定列出这个后台进程，别因为没看到就以为没弹窗。若授权被拒绝，系统日志会出现
   `NEConfigurationErrorDomain Code=10 "permission denied"`；再次开关并请用户点「允许」即可。
4. 授权后验证，不要只看 app 显示：

```bash
scutil --nc list                              # * (Connected) ... "Shadowrocket"
route -n get default                           # interface: utun7（编号可能变）
ifconfig utun7                                 # inet 198.18.0.1 --> ...
scutil --dns | head -30                        # 198.18.0.2 on utunX
scutil --proxy                                 # Shadowrocket 会同时设 HTTP/HTTPS 127.0.0.1:1082
lsof -nP -iTCP -sTCP:LISTEN | grep 1082        # MacPacketTunnel 监听
```

`scutil --proxy` 此时有 1082 不是“原代理残留”，而是 Shadowrocket 的正常接管。关键看 7993 与 UniClash 是否退场。

5. **旧客户端断开后仍可能有旧已接受连接残留**。用 `lsof -nP -iTCP:7993 | grep ESTABLISHED` 和字节计数（`netstat -anv -p tcp | grep '\.7993 '`，隔几秒采样）确认是否仍有流量增长。若有，正常退出旧客户端（菜单 Quit，不删应用/订阅/配置），再确认 7993 的监听和 established 都为 0、VPN 仍 Connected、系统代理仍 1082。这样才能避免两个代理同时服务。

## 5. 验收：用真实 Codex 而不是只看 200

1. 看日志是否出现 `successfully connected to Responses WebSocket status=101`。实际 URL（日志中）是 `wss://chatgpt.com/backend-api/codex/responses`，`api.path="/responses"`。
2. 等模型流恢复后，持续统计。达标建议：
   - 至少 **连续 10 次完成的模型请求**，重试 0；
   - 尽量观察 **30 分钟**：重试、WS 失败、HTTP 回退为 0；
   - HTTP `/backend-api/codex/responses` 的成功/失败计数也为 0（表示继续走 WS）；
   - 原 Codex 线程恢复或新建真实开发任务成功；GitHub 可访问；普通 web 200 不是验收替代品。
3. 用真实任务验证：让 Codex 在当前工作区建一个简单程序并跑测试，或继续原线程。启动 `codex` CLI 失败时注意：
   - sandbox 内可能出现 `failed to initialize in-process app-server client: Operation not permitted`；应从可用的非沙箱终端运行，别误判为网络故障。
   - CLI 若默认拿桌面 App 专用模型 `gpt-6.3-astra`，服务端可能 400 `model_not_found`；这是模型目录不匹配不是网络问题。可从 `~/.codex/models_cache.json` 的 `models[].slug` 选 CLI 支持的模型（本次用 `gpt-5.6-sol`）。
4. 若 0 失败在观察窗中持续，就保留改善后的配置；若没有改善，恢复原 UniClash 美国 aw1 的连接。不要偷偷保留未验证的设置。

## 为什么这次不再频繁断线

**已证实的差别**：

- 切换前：Codex 一部分 socket 走 `127.0.0.1:7993`，同时另有到外部 443 的 `SYN_SENT`；直连 curl 5 秒超时，显式走 7993 则 200。说明部分 Codex 流量没有走系统代理，直连路径打不通，于是产生超时、重试和 HTTP 回退。
- 切换后：默认路由走 `utun7`，DNS 由 utun 上的 `198.18.0.2` 分配本地假 IP，之前漏掉的直连也被路由进隧道；Codex socket 变成 `198.18.0.1 -> 198.18.0.X:443` 与 `127.0.0.1:1082`。日志出现真实 `WS 101`，之后 27 分 30 秒内 116 次完成模型响应，0 重试、0 WS 失败、0 HTTP 回退。
- 清理掉 UniClash 断开后仍在传字节的旧 7993 连接，确保只有一个代理在服务。

**本质**：不是“换了个节点速度变快”，而是把 **Codex 所有出站流量（包括不尊重系统代理的 WebSocket 路径）都放到已验证可用的隧道上**。WebSocket 握手成功并保持，重试循环自然消失。

**未证实的部分**：本次同时换了客户端与接管层，不能证明旧节点服务商限 WS、或单一根因是 DNS 污染；不要宣称“Shadowrocket 一定比 UniClash 快”或“这个节点支持更好”。只能说这套组合在当前环境经真实日志验证有效。若失败，按 原节点确认→其他美国节点→日本→新加坡 继续做单变量，别立刻改 Codex。

## 常见坑

- Codex 日志有轮转：`logs_2.sqlite` 行数/累计值会减小。用 30 秒滚动快照，记录达到过的正向增量或重建；别把变小当成成功率提高。
- 不要把切换等待授权的 5–7 分钟算到“优化后”，也不要把过渡期旧线程的失败算到新配置上；单独列出过渡期。
- 只用 `/usr/bin/log show` 可能被 sandbox 拒绝（`Cannot run while sandboxed`）；如需系统日志，用临时 Terminal 窗口运行，然后读输出文件。不要从工具输出中泄漏订阅链接。
- 不要因为 `ws.chatgpt.com/` 根路径 404 或 Codex WS 无凭证返回 401 就断言失败；无认证 401/404 只测到路径，最终以真实 Codex 的 101 和模型响应为准。
- 若旧客户端断开后 `lsof` 显示旧 7993 连接还在且字节增长，必须正常退出它；否则两个代理路径并存。
- 结束后告知用户当前保留了什么；回退步骤：关 Shadowrocket VPN → 启动原 UniClash → 确认「美国aw1」+ 全局 → 连接 → `scutil --proxy` 回 7993 且 `scutil --nc list` 不再显示 Shadowrocket。

## 参考与脚本

- `references/2026-12-20-case.md`：本次完整对照报告、数字、时间线与限制。
- `references/metrics-snapshots.json`：切换前/后冻结指标与滚动日志下的计数重建。
- `scripts/codex_log_metrics.py`：按时间窗只读统计；不输出 prompt 正文或凭据。
- `scripts/probe.sh`：DNS/TCP/TLS/WS 探针。`PROBE_OUT=/path/report.txt ./probe.sh <label> <http://proxy>`

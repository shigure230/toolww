# toolww

[English](README.md) | 简体中文

个人 VPS 拓荒常用脚本，适用于 Ubuntu 26 amd64。

## 运行

以 root 身份执行（如果用其他用户登录，先执行 `sudo -i`）：

```bash
curl -fsSL https://raw.githubusercontent.com/shigure230/toolww/main/toolww.sh -o /root/toolww.sh && bash /root/toolww.sh
```

之后再次进入：

```bash
bash ~/toolww.sh
```

脚本先询问语言（回车 = English，`2` = 简体中文），然后显示菜单。选择某一项之前不会改动任何东西，每个提问都会在方括号里标出默认值。

## 菜单

| 按键 | 作用 |
|---|---|
| 1 | 更新系统并安装常用工具 |
| 2 | 防火墙、时区、swap、白名单、SSH 端口 |
| 3 | 安装 Node.js 最新长期支持版 |
| 4 | 安装 Docker Engine |
| 5 | 查看当前状态 |
| 6 | 在英文和简体中文之间切换 |
| 9 | 退出 |

## 1. 更新系统

1. `apt-get update`
2. `apt-get upgrade`。你改过的配置文件会保留，升级过程不会停下来提问。
3. 安装 `git vim nano unzip curl`。

如果有其他 apt 进程占用着软件包锁（新服务器刚开机的几分钟内很常见），脚本会等待最多 10 分钟，而不是直接失败。

## 2. ufw / swap / SSH

按下面的顺序依次执行。ufw 在最后一步才启用，中途退出不会改变防火墙的生效状态。

### 2.1 基础防火墙规则

- 未安装 `ufw` 时先安装。
- 默认策略：拒绝入站，允许全部出站。
- 从 `cloudflare.com/ips-v4` 和 `ips-v6` 拉取 Cloudflare 最新的 IPv4、IPv6 网段，对每个网段放行 `443/tcp`。下载失败，或其中任何一行不是网段、范围大得不合理时，443 规则保持不变。
- 询问是否对全网开放 `123/udp`（NTP）。回车或 `y` 开放；`n` 不开放，并删除之前运行时添加的这条规则。

### 2.2 时区

输入时区名，例如 `Europe/Berlin`。直接回车设为 `Asia/Tokyo`。名称无效时不做改动。

### 2.3 Swap

- 已有活跃的 swap 时只显示，不做改动。
- 否则询问是否创建（回车 = 创建，`n` = 跳过），再询问大小，单位 GB（回车 = 4，1 GB = 1024 MB，可输入小数）。
- 创建 `/swapfile`，权限 `600`，启用后写入 `/etc/fstab`，重启后自动挂载。
- 优先级和 `vm.swappiness` 保持系统默认。
- 如果创建后磁盘剩余不足 1 GB，或 `/swapfile` 已存在，则拒绝执行。

### 2.4 白名单

输入一个 IPv4 或 IPv6 地址（也可以是 CIDR 网段）。输入后按 `y` 添加一条规则，让该地址可以访问所有端口，然后回到提问继续添加下一个。直接回车或输入 `n` 结束。确认之前，地址会按防火墙实际保存的形式显示（`203.0.113.77/24` 会变成 `203.0.113.0/24`）。`/0` 网段等于整个互联网，会被拒绝。

### 2.5 SSH 端口

1. 询问新端口。
   - 回车：在 49152-65530 之间随机挑一个未被占用的端口，并告诉你是哪个。
   - 输入数字：在 1-65535 之间且未被占用就使用，否则重新提问。
   - 输入当前端口：保持不变。
2. 询问该端口是否对全网开放。回车或 `y` = 对全网开放；`n` = 只有白名单地址能连接。白名单为空时会拒绝 `n`；否则显示你当前的来源地址和白名单，让你确认。
3. 先添加新端口的防火墙规则，再写入 `/etc/ssh/sshd_config.d/00-toolww.conf`，把其他 `Port` 行注释掉（以 `#toolww#` 标记），然后重启 SSH。
4. 检查 SSH 是否真的在新端口监听。如果没有，恢复原配置，旧端口保持开放。
5. 删除旧端口的 `allow` 和 `limit` 规则。选择“仅白名单”时，新端口的同类规则也会删除。

当前会话不会断开。请先保持它不要关闭，用新端口另开一个连接测试成功后再关。

### 2.6 启用 ufw

提问之前脚本会先检查两件事，任何一项不满足都拒绝启用 ufw：SSH 必须真的在配置的端口上监听；必须有规则（或白名单条目）放行该端口。

接着列出不是本脚本创建的规则（它们仍然生效），以及当前在公网地址上监听的端口，让你看清哪些即将无法从外部访问。最后询问是否启用 ufw（回车或 `y` = 启用）。启用的同时设为开机自启。

## 3. Node.js

先把 NodeSource 的 `setup_lts.x` 脚本完整下载下来，再运行它添加软件源，然后安装 `nodejs` 包，即当前的长期支持版，自带 `npm`。

## 4. Docker

按照 [Ubuntu 官方安装步骤](https://docs.docker.com/engine/install/ubuntu/)执行：

1. 如果装有冲突的软件包（`docker.io`、`docker-compose`、`podman-docker`、`containerd`、`runc` 等），先列出来，你回答 `y` 后才卸载。
2. 把 Docker 的 GPG 密钥写入 `/etc/apt/keyrings/docker.asc`，软件源写入 `/etc/apt/sources.list.d/docker.sources`。
3. 安装 `docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin`。如果 apt 无法读取新加的软件源，会把源文件删掉，保证 apt 仍可正常使用。

## 5. 查看当前状态

不做任何改动，只显示：

- 防火墙：是否活跃、默认策略、是否开机自启，以及带序号的规则列表
- 时区
- Swap：是否活跃、大小、已用、优先级、是否写入 `/etc/fstab`，以及 `vm.swappiness`
- SSH 端口
- Node.js 和 Docker 的版本，或显示“未安装”

## 须知

- 80 端口关闭，443 只对 Cloudflare 开放。通过 HTTP-01 续签证书以及 Cloudflare 的“灵活”SSL 模式将无法使用；请改用 DNS-01，或使用 Cloudflare Origin 证书配合“完全（严格）”模式。
- 如果服务商有自己的防火墙或安全组，新的 SSH 端口也要在那里放行，否则新端口连不上。
- 之前已有的防火墙规则不会被删除。旧的 `ufw allow 443` 会让服务器继续对全网开放；选项 2 在启用前会列出这类规则。
- Docker 容器发布的端口会绕过 ufw。请把端口绑定到 `127.0.0.1`，或在 `DOCKER-USER` 链中过滤。
- 再次运行选项 2 可以更新 Cloudflare 网段。Cloudflare 已停用的网段不会自动删除，可根据选项 5 显示的序号用 `ufw delete <序号>` 删除。
- 本脚本添加的规则都带有以 `toolww-` 开头的备注，便于区分。
- `bash test.sh` 会用模拟命令跑一遍脚本，不会改动任何东西。

# Remote-Loopback · 远程回环

原理很简单：SideStore 刷新时要连一个叫 `10.7.0.1` 的地址（平时靠 LocalDevVPN 在手机内部绕回来）。本方案把这个请求经 Tailscale 送回家里一台常开的设备，再由它转回手机自己。手机上只开 Surge 就够了。

没有常开设备、只想用手机完成，见 [本地回环](local-loopback.md)：在 Surge 内用 WireGuard 客户端加服务端在本机回环，不经 Tailscale。

> 注意：**纯蜂窝网络（只用流量）不行**，必须连 Wi-Fi，别人开的热点也可以。

## 你需要准备

| 东西 | 说明 |
|---|---|
| iPhone + Surge 6.1 以上 | 必须是 Surge，Loon / Stash / Shadowrocket 没有需要的功能 |
| SideStore | 已经配对好、平时能正常刷新 |
| 家里一台常开设备 | OpenWrt / iStoreOS 路由器，或 Debian / Ubuntu 电脑/小主机（二选一，下称「家里设备」） |
| Tailscale 账号 | 免费注册即可，你要能登录它的管理后台 |

全程大约 10 分钟，只需做下面四步，**按顺序来**。

## 第 1 步：生成两个登录密钥

Tailscale 靠「auth key」让设备免登录加入。手机和家里设备各需要一个。

1. 打开 [Tailscale 后台 → Settings → Keys](https://login.tailscale.com/admin/settings/keys)，登录
2. 点 **Generate auth key**，选项保持默认或选 **One-off**（一次性）、有效期选最短，生成
3. 把生成的 key（`tskey-auth-` 开头）复制下来，记为 **手机的 key**
4. 再重复一次，生成第二个，记为 **家里设备的 key**

两个 key 别混用、别发给别人。

## 第 2 步：手机上配 Surge

1. 打开 Surge 的配置文件，在 `[Proxy]` 段加一行：

```ini
Tailscale = tailscale, section-name=ts-home
```

2. 在配置文件末尾加一段，把 `tskey-auth-yyyy` 换成**手机的 key**：

```ini
[Tailscale ts-home]
auth-key = tskey-auth-yyyy
allow-peer-access = true
peer-passthrough-ports = 49152-65535
```

3. 保存，重新加载配置，**启动 Surge 的 VPN 开关**
4. 装一个模块：Surge → 模块 → 从 URL 安装，粘贴下面这行（在 GitHub 页面上点不动，只能复制粘贴）：

```text
https://raw.githubusercontent.com/iLuxb/Remote-Loopback/main/surge-remote-loop.sgmodule
```

装好后确认模块是启用状态。这一步做完，手机已经加入你的 Tailscale 网络了。

> 一个提醒：模块会改 `skip-proxy` 这一行。如果你原来的配置里这行有别的内容，会被覆盖，需要把模块下载下来改成自己的版本，把原内容补回去。没改过这行的人不用管。

## 第 3 步：家里设备跑一条命令

登录家里设备的终端（路由器是 SSH，Debian / Ubuntu 是终端），粘贴运行：

```sh
curl -fsSL https://raw.githubusercontent.com/iLuxb/Remote-Loopback/main/install.sh | sh
```

Debian / Ubuntu 在 `sh` 前加 `sudo`，即结尾是 `| sudo sh`。

脚本会自动装好 Tailscale 并配置好转发，你只需要回答两个问题：

1. **粘贴 auth key**：粘**家里设备的 key**，回车。输入时屏幕上不显示，这是正常的
2. **选手机节点编号**：列表里选你的手机（一般名字类似 `surge-ios`），输入编号回车

看到「主机侧配置完成」就是跑通了。家里设备已经登录过 Tailscale 的，脚本不会再问 key。

## 第 4 步：去后台点两下批准

打开 [Tailscale 后台 → Machines](https://login.tailscale.com/admin/machines)，你会看到手机和家里设备两台机器：

1. 点家里设备那行的 **⋯** → **Edit route settings** → 勾上 `10.7.0.1/32` → 保存（这步不做，流量回不了家）
2. 两台机器都点 **⋯** → **Disable key expiry**（不关的话，过段时间会被踢下线）

## 验证

手机连 Wi-Fi（最好连一个非家里的，模拟出门），打开 SideStore 手动刷新一个 App。成功，就完成了。以后出门连任意 Wi-Fi、Surge 开着，SideStore 就能自己刷新。

## 刷不了？按这个顺序查

1. **是不是只用了流量？** 纯蜂窝不行，连 Wi-Fi 再试
2. **Surge 的 VPN 开着吗？模块启用了吗？**
3. **第 4 步的路由批准勾了吗？** 最常见的漏项
4. **两台机器都在后台在线吗？** 打开 Machines 页面看状态
5. **手机换了节点/IP？** 在家里设备上把第 3 步的命令再跑一遍，重新选手机即可
6. 还不行：家里设备上运行 `nft list chain inet fw4 loopback_natprerouting`（Debian 用 `nft list chain ip loopback prerouting`），刷新一次 SideStore 再看计数涨没涨。涨了说明请求到了家里、问题在回程；没涨说明请求没送到，回到第 2、3 项查

## 其他说明

- **重启不用重配**，家里设备和手机重启后都自动恢复
- **卸载**：家里设备运行 `sh install.sh --uninstall` 删转发规则；手机删掉模块和那段配置即可
- **安全**：这个方案会把发往 `10.7.0.1` 的流量转到你手机，并放行手机的高位端口入站。如果你的 Tailscale 网络里有别人的设备，建议在后台 ACL 里限制谁能访问你的手机
- 不走 Tailscale、只用手机的写法见 [本地回环](local-loopback.md)

<details>
<summary>不想用一键脚本？手动版步骤</summary>

家里设备手动做三件事：装 Tailscale（OpenWrt 25.12+ 用 `apk add tailscale`，24.10 及更早用 `opkg install tailscale`，装完 `/etc/init.d/tailscale enable && /etc/init.d/tailscale start`；Debian / Ubuntu 用 `curl -fsSL https://tailscale.com/install.sh | sh`）；登录并宣告路由（key 别直接写在命令行，会进 shell 历史）：

```sh
umask 077; cat > /tmp/tskey   # 粘贴家里设备的 key 后按 Ctrl+D
tailscale up --authkey=file:/tmp/tskey --advertise-routes=10.7.0.1/32; rm /tmp/tskey
tailscale ip -4               # 记下，这是家里设备的 Tailscale IP
```

已登录的机器用 `tailscale set --advertise-routes=10.7.0.1/32` 即可。Debian / Ubuntu 还要开转发：`echo 'net.ipv4.ip_forward=1' | sudo tee /etc/sysctl.d/99-loopback.conf && sudo sysctl -w net.ipv4.ip_forward=1`。

最后加转发规则：OpenWrt 把 [`10-loopback.nft`](10-loopback.nft) 写入 `/etc/nftables.d/10-loopback.nft`，把里面的 `PHONE_TS_IP` 换成手机的 Tailscale IP（后台 Machines 里能看到）、`HOST_TS_IP` 换成上面记下的 IP，然后 `fw4 check && /etc/init.d/firewall restart`。Debian / Ubuntu 的规则写法见 install.sh 里生成的文件（未实测），建议直接跑脚本。

</details>

> 思路来自 Telegram 分享（[t.me/linkpass666](https://t.me/linkpass666)），本文为结合实测的整理版。实测环境：iStoreOS + Surge 6.1。

## License

[MIT](LICENSE)

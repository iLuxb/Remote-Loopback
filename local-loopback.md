# Surge iOS WireGuard 本地回环

在 Surge iOS 内同时建立 WireGuard 客户端和服务端，让发往 `10.7.0.1` 的流量在本机内部绕一圈，再交给 iPhone 自己的开发者服务。全程只用 iPhone，不需要电脑，也不需要常开主机转发。

```text
应用 → 10.7.0.1 → Surge 规则 → WireGuard 客户端（10.7.0.2）
     → UDP 127.0.0.1:51920 → WireGuard 服务端（10.7.0.1）→ 本机开发者服务
```

## 前提

- Surge iOS **6.1.0+**（`peer-passthrough-ports` 从此版本开始支持）。
- 配置必须合并进 Surge **主配置**，不能只做成模块，模块不能新增 `[Proxy]` 策略。
- 官方 WireGuard App，只用来在手机上生成密钥，配置完成后可删除。
- 使用时启动 Surge 并保持 VPN 开着；刷新签名仍需连接 Wi-Fi。

## 第一步：合并配置模板

先在 Surge 配置列表里复制一份当前配置，只改副本。托管配置先复制成普通配置。打开副本的文本编辑，把各段合并进已有的对应段，不要重复出现两个 `[General]`、`[Proxy]` 或 `[Rule]`；两个 `[WireGuard ...]` 段加在配置末尾。

```ini
[General]
ipv6-vif = disabled
tun-included-routes = 10.7.0.1/32

[Proxy]
Loopback-WG = wireguard, section-name=loopback-client
Loopback-WG-Server = wireguard, section-name=loopback-server

[Rule]
AND,((SRC-IP,10.7.0.2/32),(IP-CIDR,10.7.0.1/32,no-resolve)),DIRECT
IP-CIDR,10.7.0.1/32,Loopback-WG,no-resolve

[WireGuard loopback-client]
private-key = <客户端私钥>
self-ip = 10.7.0.2
mtu = 1280
peer = (public-key = <服务端公钥>, allowed-ips = 10.7.0.1/32, endpoint = 127.0.0.1:51920)

[WireGuard loopback-server]
private-key = <服务端私钥>
self-ip = 10.7.0.1
listen-port = 51920
allow-peer-access = true
peer-passthrough-ports = 49152-65535
mtu = 1280
peer = (public-key = <客户端公钥>, allowed-ips = 10.7.0.2/32)
```

注意：

- `[General]` 已有 `ipv6-vif` 或 `tun-included-routes` 时改现有行，不要重复写同名键；`tun-included-routes` 已有其他值时用逗号追加 `10.7.0.1/32`。主配置里不要用模块写法的 `%INSERT%`。
- 两条规则放在 `[Rule]` 靠前，排在局域网直连、`10.0.0.0/8` 直连和 `FINAL` 之前。第一条防止服务端解密后的流量再次绕回客户端，第二条把 `10.7.0.1` 送进 WireGuard 客户端。
- `bypass-tun`、`skip-proxy` 里不能有 `10.7.0.1`。
- `Loopback-WG-Server` 不要手动选中，也不要放进策略组，它只负责把服务端跑起来。
- 本地回环和远程回环不要同时启用，模块规则排在主配置前面，会先抢走 `10.7.0.1`。

## 第二步：在手机上生成密钥

需要两对不同的密钥，交叉填写：客户端私钥配服务端公钥，服务端私钥配客户端公钥。按下面步骤替换模板里的四个占位符：

1. 打开 WireGuard App，点 `+`，选择 **Create from scratch**（手动创建），点 **Generate keypair**（生成密钥对）。这一对当作客户端密钥。
2. 复制私钥，切回 Surge，替换 `<客户端私钥>`；再复制同一对的公钥，替换服务端 `peer` 里的 `<客户端公钥>`。
3. 回到 WireGuard 取消创建，不要保存、不要开启这个隧道，开启会和 Surge 抢 VPN。
4. 重复以上步骤再生成一对，当作服务端密钥，替换 `<服务端私钥>` 和客户端 `peer` 里的 `<服务端公钥>`。
5. 替换完后随手复制一段无关文字，覆盖剪贴板里残留的私钥。

填好私钥的配置不要公开分享。每台设备用自己的一套密钥。

## 第三步：验证

1. 保存配置，把 Surge 的 VPN 关掉再重新打开。
2. 对 `Loopback-WG` 做一次延迟测试，测通说明客户端已和本机服务端握手成功。
3. 连接 Wi-Fi，打开需要回环的应用刷新一次，成功即整条通道可用。直通端口的流量不出现在 Surge 请求列表里，属正常现象。

## 关键参数

- 服务端 `self-ip = 10.7.0.1`：服务端就是回环目标，发往该地址的连接交付给本机服务。
- 客户端 `self-ip = 10.7.0.2`：开发者服务看到的对端地址。
- `endpoint = 127.0.0.1:51920`：客户端连接本机服务端的入口，改端口须与服务端 `listen-port` 同步。
- `peer-passthrough-ports = 49152-65535`：配对和隧道使用动态高端口，直通后保留对端地址 `10.7.0.2`，避免开发者服务拒绝本机回环来源。不要改窄。此设置会替代默认的屏幕共享直通端口，需要时改成 `5900-5909, 49152-65535`。
- `tun-included-routes = 10.7.0.1/32`：让发往 `10.7.0.1` 的流量进入 Surge 虚拟网卡。
- 服务端 `listen-port` 在局域网接口上监听，已用 `allowed-ips = 10.7.0.2/32` 限制对端，但私钥仍须保密。

## 常见问题

- **参数无效**：看报错指明的行，确认 Surge 不低于 6.1.0；主配置不能用 `%INSERT%`；`no-resolve` 要写在 `IP-CIDR` 子规则里。
- **延迟测试超时**：握手失败。检查密钥有没有交叉填反、`endpoint` 与 `listen-port` 是否一致，必要时换一个端口，两处同步改。
- **握手成功但刷新超时**：检查规则位置、远程回环模块是否还开着、`tun-included-routes` 是否包含 `10.7.0.1/32`、手机是否连着 Wi-Fi 并保持解锁。
- **刷新到一半断开**：确认 `peer-passthrough-ports` 是完整的 `49152-65535`。

## 回滚

删掉加入的两条规则、两个策略和两个 `[WireGuard ...]` 段，恢复 `tun-included-routes` 原值，重启 Surge。或直接切回备份的原配置。

## 参考

- [Surge 手册：WireGuard](https://manual.nssurge.com/policies/wireguard.html)

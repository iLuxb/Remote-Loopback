#!/bin/sh
# Remote-Loopback 一键安装（回环主机侧）
#   curl -fsSL https://raw.githubusercontent.com/iLuxb/Remote-Loopback/main/install.sh | sh
#   curl -fsSL .../install.sh | sh -s -- 100.x.x.x   # 直接指定手机 Tailscale IP
#   sh install.sh --uninstall
# 手机 Surge 配置不在本脚本范围,见 README 第 2 步。
set -eu

NFT_FILE=/etc/nftables.d/10-loopback.nft
UNIT_FILE=/etc/systemd/system/loopback-nft.service
SYSCTL_FILE=/etc/sysctl.d/99-loopback.conf
ROUTE=10.7.0.1/32

say() { printf '%s\n' "$*"; }
die() { printf '错误: %s\n' "$*" >&2; exit 1; }

if [ -f /etc/openwrt_release ]; then
	OS=openwrt
elif [ -f /etc/debian_version ]; then
	OS=debian
else
	die "只支持 OpenWrt/iStoreOS 和 Debian/Ubuntu,其他系统请按 README 手动配置"
fi
[ "$(id -u)" = 0 ] || die "请用 root 运行(Debian/Ubuntu: curl ... | sudo sh)"

# ---------- 卸载 ----------
if [ "${1:-}" = "--uninstall" ]; then
	rm -f "$NFT_FILE"
	if [ "$OS" = openwrt ]; then
		/etc/init.d/firewall restart </dev/null
	else
		systemctl disable --now loopback-nft.service </dev/null 2>/dev/null || true
		rm -f "$UNIT_FILE" "$SYSCTL_FILE"
		systemctl daemon-reload </dev/null
		nft delete table ip loopback 2>/dev/null || true
		say "注: net.ipv4.ip_forward 本次开机内仍为 1,重启后恢复系统默认。"
	fi
	say "已删除回环规则(备份 $NFT_FILE.bak 如有保留)。Tailscale 登录与路由宣告未动。"
	exit 0
fi

PHONE_IP="${1:-}"
if [ -n "$PHONE_IP" ]; then
	printf '%s' "$PHONE_IP" | awk -F. 'NF==4 && $1==100 {for(i=1;i<=4;i++) if($i<0||$i>255) exit 1; exit 0} {exit 1}' \
		|| die "手机 IP 应是 100.x 的 Tailscale 地址,收到: $PHONE_IP"
fi

# ---------- 安装并启动 Tailscale ----------
# 所有子命令都 </dev/null:脚本本身经管道喂给 sh,子命令读 stdin 会吃掉脚本剩余内容
if ! command -v tailscale >/dev/null 2>&1; then
	say "未检测到 Tailscale,开始安装..."
	if [ "$OS" = openwrt ]; then
		if command -v apk >/dev/null 2>&1; then
			apk update </dev/null && apk add tailscale </dev/null
		else
			opkg update </dev/null && opkg install tailscale </dev/null
		fi
	else
		curl -fsSL https://tailscale.com/install.sh | sh
	fi
fi
command -v tailscale >/dev/null 2>&1 || die "Tailscale 安装失败,请按 README 第 1 步手动安装"

if [ "$OS" = openwrt ]; then
	# 部分固件(UCI enabled=0)装了包也不启动守护进程
	if [ -f /etc/config/tailscale ] && command -v uci >/dev/null 2>&1; then
		uci set tailscale.settings.enabled='1' 2>/dev/null && uci commit tailscale 2>/dev/null || true
	fi
	/etc/init.d/tailscale enable </dev/null 2>/dev/null || true
	/etc/init.d/tailscale start </dev/null 2>/dev/null || true
else
	systemctl enable --now tailscaled </dev/null 2>/dev/null || true
fi

# 等守护进程就绪:status --json 能返回 BackendState 即就绪(未登录也算就绪)
STATE=""
i=0
while [ "$i" -lt 15 ]; do
	STATE="$(tailscale status --json </dev/null 2>/dev/null | sed -n 's/.*"BackendState": *"\([^"]*\)".*/\1/p' | head -n1)"
	[ -n "$STATE" ] && break
	i=$((i + 1)); sleep 1
done
[ -n "$STATE" ] || die "tailscaled 未就绪,请检查服务状态(OpenWrt: /etc/init.d/tailscale status;Debian: systemctl status tailscaled)"

# 现有子网路由宣告 + 本方案路由,避免 tailscale set 覆盖掉用户原有宣告
merged_routes() {
	existing="$(tailscale debug prefs </dev/null 2>/dev/null | sed -n '/"AdvertiseRoutes"/,/\]/p' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+' | grep -vx "$ROUTE" | paste -sd, - || true)"
	if [ -n "$existing" ]; then printf '%s,%s' "$existing" "$ROUTE"; else printf '%s' "$ROUTE"; fi
}

# ---------- 登录 / 启动并宣告路由 ----------
case "$STATE" in
Running | Starting)
	HOST_IP="$(tailscale ip -4 </dev/null 2>/dev/null | head -n1 || true)"
	say "Tailscale 已登录,本机 IP: $HOST_IP"
	tailscale set --advertise-routes="$(merged_routes)" </dev/null
	;;
Stopped)
	say "Tailscale 已登录但处于停止状态,启动中..."
	tailscale up --advertise-routes="$(merged_routes)" </dev/null
	;;
NeedsLogin | NeedsMachineAuth | NoState)
	say "Tailscale 尚未登录。auth key 在后台 Settings -> Keys 生成:"
	say "  https://login.tailscale.com/admin/settings/keys"
	say "(主机、手机各一个,选 One-off + 最短有效期,别共用)"
	# auth key 只从终端不回显读入(不接受参数/环境变量,不进 shell 历史);
	# 再经 600 权限临时文件以 file: 形式传入,key 不出现在任何进程的 cmdline 里。
	[ -r /dev/tty ] || die "无终端可读 auth key,请在交互终端里运行本脚本"
	printf '粘贴 auth key(输入不回显): ' >/dev/tty
	stty -echo </dev/tty 2>/dev/null || true
	IFS= read -r KEY </dev/tty || true
	stty echo </dev/tty 2>/dev/null || true
	printf '\n' >/dev/tty
	[ -n "$KEY" ] || die "auth key 为空"
	KEY_FILE="$(mktemp /tmp/.loopback-authkey.XXXXXX)"
	chmod 600 "$KEY_FILE"
	trap 'rm -f "$KEY_FILE"' EXIT INT TERM
	printf '%s' "$KEY" >"$KEY_FILE"
	unset KEY
	tailscale up --authkey="file:$KEY_FILE" --advertise-routes="$(merged_routes)" </dev/null
	rm -f "$KEY_FILE"
	trap - EXIT INT TERM
	;;
*)
	die "Tailscale 状态异常: $STATE,请先手动处理(tailscale status)"
	;;
esac
HOST_IP="$(tailscale ip -4 </dev/null | head -n1)"
[ -n "$HOST_IP" ] || die "拿不到本机 Tailscale IP,登录可能未完成(机器待批准时去后台 Machines 批准)"

# ---------- 确定手机 IP ----------
if [ -z "$PHONE_IP" ]; then
	PEERS="$(tailscale status </dev/null 2>/dev/null | awk -v self="$HOST_IP" '$1 ~ /^100\./ && $1 != self {print $1, $2, $4}')"
	[ -n "$PEERS" ] || die "tailnet 里还没有其他节点。先完成 README 第 2 步(手机 Surge 启动 VPN)再重跑;或直接传手机 IP: sh install.sh 100.x.x.x"
	say "tailnet 里的其他节点:"
	printf '%s\n' "$PEERS" | awk '{printf "  %d) %s  %s  (%s)\n", NR, $1, $2, $3}'
	[ -r /dev/tty ] || die "无终端可选择,请直接传手机 IP: sh install.sh 100.x.x.x"
	printf '选手机节点编号: ' >/dev/tty
	IFS= read -r CHOICE </dev/tty || true
	PHONE_IP="$(printf '%s\n' "$PEERS" | awk -v n="$CHOICE" 'NR == n {print $1}')"
	[ -n "$PHONE_IP" ] || die "编号无效: $CHOICE"
fi
printf '%s' "$PHONE_IP" | awk -F. 'NF==4 && $1==100 {for(i=1;i<=4;i++) if($i<0||$i>255) exit 1; exit 0} {exit 1}' \
	|| die "手机 IP 应是 100.x 的 Tailscale 地址,收到: $PHONE_IP"
[ "$PHONE_IP" != "$HOST_IP" ] || die "手机 IP 不能是回环主机自己($HOST_IP)"
say "手机 IP: $PHONE_IP"

# ---------- 写 NAT 规则 ----------
mkdir -p /etc/nftables.d
[ -f "$NFT_FILE" ] && cp "$NFT_FILE" "$NFT_FILE.bak" && say "旧规则已备份为 $NFT_FILE.bak"

if [ "$OS" = openwrt ]; then
	cat >"$NFT_FILE" <<EOF
# 由 Remote-Loopback install.sh 生成,重跑脚本即可更新手机 IP
chain loopback_natprerouting {
	type nat hook prerouting priority dstnat; policy accept;
	iifname "tailscale0" ip daddr 10.7.0.1 counter dnat to $PHONE_IP
}
chain loopback_natpostrouting {
	type nat hook postrouting priority srcnat; policy accept;
	iifname "tailscale0" ip saddr $PHONE_IP ip daddr $PHONE_IP counter snat to $HOST_IP
}
EOF
	fw4 check </dev/null || die "fw4 check 未通过,规则文件已写入 $NFT_FILE,请检查"
	/etc/init.d/firewall restart </dev/null
else
	cat >"$NFT_FILE" <<EOF
# 由 Remote-Loopback install.sh 生成,重跑脚本即可更新手机 IP
table ip loopback {
	chain prerouting {
		type nat hook prerouting priority dstnat; policy accept;
		iifname "tailscale0" ip daddr 10.7.0.1 counter dnat to $PHONE_IP
	}
	chain postrouting {
		type nat hook postrouting priority srcnat; policy accept;
		iifname "tailscale0" ip saddr $PHONE_IP ip daddr $PHONE_IP counter snat to $HOST_IP
	}
}
EOF
	echo 'net.ipv4.ip_forward=1' >"$SYSCTL_FILE"
	sysctl -w net.ipv4.ip_forward=1 </dev/null >/dev/null
	cat >"$UNIT_FILE" <<'EOF'
[Unit]
Description=Remote loopback NAT rules
After=tailscaled.service
Wants=tailscaled.service

[Service]
Type=oneshot
ExecStartPre=-/usr/sbin/nft delete table ip loopback
ExecStart=/usr/sbin/nft -f /etc/nftables.d/10-loopback.nft
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
	systemctl daemon-reload </dev/null
	systemctl enable loopback-nft.service </dev/null
	# restart 而非 enable --now:重跑更新手机 IP 时,已 active 的 oneshot 不会自己重载
	systemctl restart loopback-nft.service </dev/null
fi

say ""
say "主机侧配置完成。还剩三件手动的事:"
say "  1. 后台 Machines 里给本机批准 $ROUTE 路由,并 Disable key expiry"
say "     https://login.tailscale.com/admin/machines"
say "  2. 手机节点同样 Disable key expiry"
say "  3. 手机 Surge 装模块(见 README 第 2 步):"
say "     https://raw.githubusercontent.com/iLuxb/Remote-Loopback/main/surge-remote-loop.sgmodule"
say ""
say "验证: 手机连 Wi-Fi 手动刷新一个 App;主机上看 DNAT 计数是否增长:"
if [ "$OS" = openwrt ]; then
	say "  nft list chain inet fw4 loopback_natprerouting"
else
	say "  nft list chain ip loopback prerouting"
fi

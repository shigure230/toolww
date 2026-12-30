#!/usr/bin/env bash
# toolww: first-run setup for a fresh Ubuntu VPS (written for 26.04 amd64).
# Run as root: bash /root/toolww.sh
set -uo pipefail
umask 022

R="${TOOLWW_ROOT:-}"   # test hook: prefix for the files this script writes
SSH_CONF="$R/etc/ssh/sshd_config.d/00-toolww.conf"
CF_TAG=toolww-cloudflare WL_TAG=toolww-whitelist SSH_TAG=toolww-ssh
L=en

t()      { if [ "$L" = zh ]; then printf '%s\n' "$2"; else printf '%s\n' "$1"; fi; }
ask()    { local _p; _p=$(t "$2" "$3"); read -r -p "$_p " "$1" || exit 0; }   # closed stdin ends the script
is_no()  { case "$1" in n|N) return 0 ;; esac; return 1; }
is_yes() { case "$1" in y|Y) return 0 ;; esac; return 1; }
# a fresh VPS is often still running its own first-boot apt job: wait for the lock instead of failing
apt_get() { apt-get -o DPkg::Lock::Timeout=600 "$@"; }
failed()  { t "That step did NOT finish. See the messages above." "该步骤未完成，请查看上面的信息。"; }

# ---------- 1: update ----------
opt_update() {
  export DEBIAN_FRONTEND=noninteractive
  apt_get update &&
    # confold: an upgrade must not stop on a "keep your config file?" question
    apt_get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold upgrade &&
    apt_get -y install git vim nano unzip curl
}

# ---------- 2: ufw / swap / ssh ----------
cf_ranges() {   # prints Cloudflare's ranges, fails when the download does not look like a range list
  local r
  r=$({ curl -fsS --max-time 20 https://www.cloudflare.com/ips-v4 && echo &&
        curl -fsS --max-time 20 https://www.cloudflare.com/ips-v6; } | tr -d '\r' | sed '/^$/d') || return 1
  [ "$(wc -l <<<"$r")" -ge 15 ] || return 1
  # every line must be a range, and none wider than /8 (IPv4) or /16 (IPv6): Cloudflare's widest are /12 and /29
  awk -F/ '!/^[0-9a-fA-F:.]+\/[0-9]+$/ || $2 < ($1 ~ /:/ ? 16 : 8) || $2 > 128 { bad = 1 } END { exit bad }' <<<"$r" || return 1
  printf '%s\n' "$r"
}

norm_ip() {   # prints the address or range the way ufw will read it; rejects /0, scoped and IPv4-mapped forms
  python3 -c 'import ipaddress, sys
n = ipaddress.ip_network(sys.argv[1], strict=False)
if n.prefixlen == 0 or "%" in sys.argv[1] or getattr(n.network_address, "ipv4_mapped", None): sys.exit(1)
print(n.network_address if n.num_addresses == 1 else n)' "$1" 2>/dev/null
}
ssh_ports() { sshd -T 2>/dev/null | awk '$1=="port"{print $2}' | xargs; }
ssh_port()  { local p; p=$(ssh_ports); p=${p%% *}; echo "${p:-22}"; }
port_busy() { ss -Htln "sport = :$1" 2>/dev/null | grep -q .; }
# here-strings, not pipes: with pipefail a pipe into `grep -q` can report failure on a match
has_whitelist() { grep -q "$WL_TAG" <<<"$(ufw show added 2>/dev/null)"; }
ufw_active()    { grep -q '^Status: active' <<<"$(LC_ALL=C ufw status 2>/dev/null)"; }
ssh_rule_pat()  { local pat="$1(/tcp)?"; if [ "$1" = 22 ]; then pat="$pat|OpenSSH"; fi; echo "^ufw (allow|limit) ($pat)( |\$)"; }
show_node() {
  if ! command -v node >/dev/null 2>&1; then t "not installed" "未安装"; return 0; fi
  echo "node $(node -v)"; echo "npm $(npm -v 2>/dev/null || echo -)"
}
show_docker() {
  if ! command -v docker >/dev/null 2>&1; then t "not installed" "未安装"; return 0; fi
  docker --version
  docker compose version 2>/dev/null || t "Docker Compose: not installed" "Docker Compose：未安装"
}

fw_base() {
  command -v ufw >/dev/null 2>&1 || apt_get install -y ufw || return 1
  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  local ranges r a n=0
  if ranges=$(cf_ranges); then
    # shortcut: ranges Cloudflare retires are not removed, delete them by hand (option 5 lists the numbers) if that ever happens
    while read -r r; do
      ufw allow proto tcp from "$r" to any port 443 comment "$CF_TAG" >/dev/null && n=$((n + 1))
    done <<<"$ranges"
    t "443/tcp is open for $n Cloudflare ranges." "已对 $n 个 Cloudflare 网段开放 443/tcp。"
  else
    t "Could not fetch the Cloudflare ranges. The 443 rules were NOT changed." "无法获取 Cloudflare 网段，443 规则未改动。"
  fi
  ask a "Open 123/udp to everyone for NTP time sync? [Enter/y = yes, n = no]:" "是否对全网开放 123/udp（NTP 时间同步）？[回车/y = 开放，n = 不开放]："
  if is_no "$a"; then
    ufw delete allow 123/udp >/dev/null 2>&1   # a rule left by an earlier run
    t "123/udp is not open." "未开放 123/udp。"
  else
    ufw allow 123/udp comment toolww-ntp >/dev/null
    t "123/udp is open to everyone (NTP)." "已对全网开放 123/udp（NTP）。"
  fi
}

step_timezone() {
  local tz cur
  cur=$(timedatectl show -p Timezone --value 2>/dev/null)
  ask tz "Timezone, current is $cur [Enter = Asia/Tokyo]:" "时区，当前为 $cur [回车 = Asia/Tokyo]："
  tz=${tz:-Asia/Tokyo}
  if timedatectl set-timezone -- "$tz"; then
    t "Timezone set to $tz." "时区已设置为 $tz。"
  else
    t "Unknown timezone: $tz (list them with: timedatectl list-timezones)" "未知时区：$tz（可用 timedatectl list-timezones 查看）"
  fi
}

fstab_swap() {   # adds the swap line once, and never glued onto an unterminated last line
  local tab="$R/etc/fstab"
  if grep -qE '^/swapfile[[:space:]]' "$tab" 2>/dev/null; then return 0; fi
  if [ -s "$tab" ] && [ -n "$(tail -c1 "$tab")" ]; then echo >>"$tab" || return 1; fi
  echo "/swapfile none swap sw 0 0" >>"$tab"
}

step_swap() {
  local a g mb avail f="$R/swapfile"
  if swapon --show --noheadings 2>/dev/null | grep -q .; then
    t "Swap already exists:" "已存在 swap："; swapon --show; return 0
  fi
  ask a "No swap found. Create one? [Enter = yes, n = no]:" "未发现 swap，是否创建？[回车 = 创建，n = 跳过]："
  if is_no "$a"; then return 0; fi
  ask g "Size in GB, 1 GB = 1024 MB [Enter = 4]:" "大小（GB，1 GB = 1024 MB）[回车 = 4]："
  g=${g:-4}
  if ! [[ "$g" =~ ^[0-9]{1,4}(\.[0-9]{1,3})?$ ]]; then t "Not a number: $g" "不是有效数字：$g"; return 1; fi
  mb=$(awk -v g="$g" 'BEGIN { printf "%d", g * 1024 }')
  avail=$(df --output=avail -m "$R/" | tail -n 1 | tr -d ' ')
  if [ "$mb" -lt 1 ] || [ "$mb" -gt $((avail - 1024)) ]; then
    t "Size must be above 0 and leave 1 GB of disk free (free now: $avail MB)." "大小必须大于 0，且需保留 1 GB 磁盘空间（当前可用：$avail MB）。"
    return 1
  fi
  if [ -e "$f" ]; then t "$f already exists, not touching it." "$f 已存在，不做改动。"; return 1; fi
  # dd instead of fallocate: a swap file made by fallocate fails on some filesystems
  if (umask 077; dd if=/dev/zero of="$f" bs=1M count="$mb" status=progress) && chmod 600 "$f" &&
    mkswap "$f" >/dev/null && swapon "$f" && fstab_swap; then
    t "Swap of $mb MB is active and will come back after reboot (default priority)." "已启用 $mb MB swap，重启后自动挂载（默认优先级）。"
  else
    swapoff "$f" 2>/dev/null; rm -f "$f"   # do not leave a multi-GB file behind
    t "Creating swap failed." "创建 swap 失败。"; return 1
  fi
}

step_whitelist() {
  local ip net a
  while :; do
    ask ip "Whitelist an IPv4/IPv6 address for ALL ports [Enter or n = done]:" "添加白名单 IPv4/IPv6，对其放行所有端口 [回车或 n = 结束]："
    case "$ip" in '' | n | N) break ;; esac
    if ! net=$(norm_ip "$ip"); then t "Not a valid address: $ip" "不是有效地址：$ip"; continue; fi
    ask a "Add $net? [Enter/y = add, n = discard]:" "添加 $net？[回车/y = 添加，n = 放弃]："
    if ! is_no "$a" && ufw allow from "$net" comment "$WL_TAG" >/dev/null; then t "Added $net." "已添加 $net。"; fi
  done
}

restart_ssh() {
  systemctl daemon-reload   # Ubuntu's ssh.socket takes its port from sshd_config through a generator
  if systemctl is-active --quiet ssh.socket; then systemctl restart ssh.socket; else systemctl restart ssh; fi
}

set_ssh_port() {   # $1 = port; puts everything back and returns 1 if sshd does not end up listening there
  local p=$1 prev f touched=() restarted=
  prev=$(cat "$SSH_CONF" 2>/dev/null)
  # sshd listens on every Port line it finds, so the other ones are commented out
  for f in "$R/etc/ssh/sshd_config" "$R"/etc/ssh/sshd_config.d/*.conf; do
    [ -f "$f" ] && [ "$f" != "$SSH_CONF" ] && grep -qiE '^[[:space:]]*Port[[:space:]]' "$f" || continue
    sed -i -E 's/^[[:space:]]*Port[[:space:]]/#toolww# &/I' "$f"
    touched+=("$f")
  done
  mkdir -p "${SSH_CONF%/*}" && echo "Port $p" >"$SSH_CONF"
  if sshd -t && [ "$(ssh_ports)" = "$p" ]; then
    restarted=1
    if restart_ssh && sleep 1 && port_busy "$p"; then return 0; fi
  fi
  for f in "${touched[@]}"; do sed -i -E 's/^#toolww# //' "$f"; done
  if [ -n "$prev" ]; then echo "$prev" >"$SSH_CONF"; else rm -f "$SSH_CONF"; fi
  # a daemon that was never restarted is still running the old settings: leave it alone
  if [ -n "$restarted" ]; then restart_ssh; fi
  return 1
}

drop_ssh_rules() {   # removes every "open to everyone" rule for SSH port $1
  local r act
  for act in allow limit; do
    for r in "$1/tcp" "$1"; do ufw delete "$act" "$r" >/dev/null 2>&1; done
    if [ "$1" = 22 ]; then ufw delete "$act" OpenSSH >/dev/null 2>&1; fi
  done
  return 0
}

step_ssh() {
  local old new a from expose=y moved=
  old=$(ssh_port)
  if [ -f "$SSH_CONF" ]; then moved=1; fi   # this tool already moved the port: Enter must not move it again
  while :; do
    if [ -n "$moved" ]; then
      ask new "SSH port, current is $old [Enter = keep $old, r = random 49152-65530, or type a port]:" "SSH 端口，当前为 $old [回车 = 保持 $old，r = 在 49152-65530 中随机，或输入端口号]："
      case "$new" in '') new=$old ;; r | R) new= ;; esac
    else
      ask new "New SSH port, current is $old [Enter = random 49152-65530, $old = keep]:" "新的 SSH 端口，当前为 $old [回车 = 在 49152-65530 中随机，输入 $old = 不改]："
    fi
    if [ -z "$new" ]; then
      new=$(shuf -i 49152-65530 -n 1)
      while port_busy "$new"; do new=$(shuf -i 49152-65530 -n 1); done
      t "Random port: $new" "随机端口：$new"
      break
    fi
    if ! [[ "$new" =~ ^[0-9]{1,5}$ ]] || [ "$((10#$new))" -lt 1 ] || [ "$((10#$new))" -gt 65535 ]; then
      t "Not a port number (1-65535): $new" "不是有效端口（1-65535）：$new"; continue
    fi
    new=$((10#$new))
    if [ "$new" != "$old" ] && port_busy "$new"; then t "Port $new is already in use." "端口 $new 已被占用。"; continue; fi
    break
  done

  if ufw_active && has_whitelist && ! grep -qE "$(ssh_rule_pat "$old")" <<<"$(ufw show added 2>/dev/null)"; then
    # already whitelist-only: Enter must not quietly reopen SSH to the world
    ask a "SSH is whitelist-only right now. Keep it that way? [Enter/y = keep, n = open to everyone]:" "SSH 当前仅白名单可访问，是否保持？[回车/y = 保持，n = 对全网开放]："
    if ! is_no "$a"; then expose=n; fi
    a=
  else
    ask a "Keep the SSH port open to the whole internet? [Enter/y = yes, n = whitelist only]:" "SSH 端口是否对全网开放？[回车/y = 开放，n = 仅白名单]："
  fi
  if is_no "$a" && [ "$expose" = y ]; then
    if ! has_whitelist; then
      t "There is no whitelisted address, closing SSH would lock you out. Keeping it open." "当前没有白名单地址，关闭会把你锁在外面，保持开放。"
    else
      from=${SSH_CLIENT:-}; from=${from%% *}
      # sudo drops SSH_CLIENT, so fall back to the peers of the live SSH connections
      [ -n "$from" ] || from=$(ss -Htn state established "sport = :$old" 2>/dev/null | awk '{print $NF}' | sort -u | xargs)
      t "You are connected from: ${from:-unknown}. Whitelisted addresses:" "你当前的连接来自：${from:-unknown}。白名单地址："
      ufw show added | grep "$WL_TAG"
      ask a "Is your address in that list? [y = yes, close SSH to everyone else; Enter = keep it open]:" "你的地址在上面的名单内吗？[y = 在，对其他人关闭 SSH；回车 = 保持开放]："
      if is_yes "$a"; then expose=n; else t "Keeping it open." "保持开放。"; fi
    fi
  fi

  # the new port is opened before sshd moves, so a failed move cannot lock anyone out
  if [ "$expose" = y ] && ! ufw allow "$new/tcp" comment "$SSH_TAG" >/dev/null; then
    t "Could not add the firewall rule for port $new. SSH was not changed." "无法添加端口 $new 的防火墙规则，SSH 未改动。"
    return 1
  fi
  if [ "$new" != "$old" ]; then
    if ! set_ssh_port "$new"; then
      ufw delete allow "$new/tcp" >/dev/null 2>&1
      ufw allow "$old/tcp" comment "$SSH_TAG" >/dev/null
      if port_busy "$old"; then
        t "Could not move SSH to $new. Everything was put back: SSH is still on $old and open to everyone." "无法将 SSH 改到 $new，已全部还原：SSH 仍在 $old 且对全网开放。"
      else
        t "Could not move SSH to $new, and nothing is listening on $old either. Do NOT close this session. Check: systemctl status ssh" "无法将 SSH 改到 $new，且 $old 也没有在监听。请不要关闭当前会话，检查：systemctl status ssh"
      fi
      return 1
    fi
    drop_ssh_rules "$old"
    t "SSH now listens on port $new. Keep this session open and test a NEW connection first:  ssh -p $new user@server" "SSH 现在监听端口 $new。请保持当前会话不要关闭，先用新端口另开一个连接测试：ssh -p $new 用户@服务器"
  fi
  if [ "$expose" = n ]; then
    drop_ssh_rules "$new"
    t "SSH port $new is reachable from whitelisted addresses only." "SSH 端口 $new 仅白名单地址可访问。"
  else
    t "SSH port $new is open to everyone." "SSH 端口 $new 对全网开放。"
  fi
}

step_enable() {
  local a p rules other
  p=$(ssh_port); rules=$(ufw show added 2>/dev/null)
  # last gate: never switch the firewall on while SSH would be unreachable
  if ! port_busy "$p"; then
    t "sshd is configured for port $p but nothing is listening there. ufw was NOT enabled. Fix SSH first." "sshd 配置的端口是 $p，但该端口没有在监听。未启用 ufw，请先修复 SSH。"
    return 1
  fi
  if ! grep -qE "$(ssh_rule_pat "$p")|$WL_TAG" <<<"$rules"; then
    t "No firewall rule lets anyone reach SSH port $p. ufw was NOT enabled." "没有任何规则放行 SSH 端口 $p，未启用 ufw。"
    return 1
  fi
  other=$(grep '^ufw ' <<<"$rules" | grep -v 'toolww-')
  if [ -n "$other" ]; then
    t "Rules NOT created by this tool. They stay in force, delete them by hand if unwanted:" "以下规则不是本工具创建的，它们仍然生效，如不需要请手动删除："
    printf '  %s\n' "$other"
  fi
  t "Listening on public addresses right now. Whatever is not allowed by a rule becomes unreachable from outside:" "当前在公网地址上监听的端口。未被规则放行的，启用后外部将无法访问："
  ss -tulnH 2>/dev/null | awk '$5 !~ /^(127\.|\[::1\])/ { print "  " $1, $5 }' | sort -u
  ask a "Enable ufw now and at every boot? [Enter/y = yes, n = no]:" "现在启用 ufw 并设为开机自启？[回车/y = 启用，n = 不启用]："
  if is_no "$a"; then return 0; fi
  if ufw --force enable >/dev/null && systemctl enable ufw >/dev/null 2>&1; then
    t "ufw is active and starts at boot." "ufw 已启用并设为开机自启。"
  else
    t "Enabling ufw failed." "启用 ufw 失败。"; return 1
  fi
}

opt_base() {
  fw_base || return 1
  step_timezone
  step_swap
  step_whitelist
  step_ssh
  step_enable
}

keep_installed() {   # $1 = node | docker; true when it is there already and should not be installed again
  command -v "$1" >/dev/null 2>&1 || return 1
  local a
  t "Already installed:" "已安装："
  "show_$1"
  ask a "Install it again? [Enter/n = no, y = yes]:" "是否重新安装？[回车/n = 不重装，y = 重新安装]："
  ! is_yes "$a"
}

# ---------- 3: Node.js ----------
opt_node() {
  local s rc
  if keep_installed node; then return 0; fi
  s=$(mktemp) || return 1
  # downloaded whole before it runs, so a dropped connection cannot execute half a script
  curl -fsSL https://deb.nodesource.com/setup_lts.x -o "$s" && bash "$s" && apt_get install -y nodejs && show_node
  rc=$?; rm -f "$s"; return $rc
}

# ---------- 4: Docker (steps from docs.docker.com/engine/install/ubuntu) ----------
opt_docker() {
  local old a
  if keep_installed docker; then return 0; fi
  old=$(dpkg --get-selections docker.io docker-compose docker-compose-v2 docker-doc docker-buildx podman-docker containerd runc 2>/dev/null | cut -f1 | xargs)
  if [ -n "$old" ]; then
    ask a "These conflicting packages must be removed first: $old. Remove them? [Enter/y = remove, n = cancel]:" "需要先卸载这些冲突的软件包：$old。是否卸载？[回车/y = 卸载，n = 取消]："
    if is_no "$a"; then return 1; fi
    # shellcheck disable=SC2086
    apt_get remove -y $old || return 1
  fi
  apt_get update && apt_get install -y ca-certificates curl || return 1
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc || return 1
  chmod a+r /etc/apt/keyrings/docker.asc
  cat >/etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF
  # a repository apt cannot read would break every later apt-get update
  apt_get update || { rm -f /etc/apt/sources.list.d/docker.sources; return 1; }
  apt_get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin && show_docker
}

# ---------- 5: status ----------
opt_check() {
  t "== Firewall ==" "== 防火墙 =="
  if command -v ufw >/dev/null 2>&1; then
    ufw status verbose | sed '/^$/q'   # the header: status and default policies
    t "Starts at boot: $(systemctl is-enabled ufw 2>/dev/null || echo no)" "开机自启：$(systemctl is-enabled ufw 2>/dev/null || echo no)"
    if ufw_active; then ufw status numbered | sed '1,/^$/d'; else ufw show added; fi
  else
    t "ufw is not installed" "未安装 ufw"
  fi
  t "== Timezone ==" "== 时区 =="
  timedatectl show -p Timezone --value
  t "== Swap ==" "== Swap =="
  if swapon --show --noheadings 2>/dev/null | grep -q .; then
    t "Active: yes" "活跃：是"
    swapon --show=NAME,TYPE,SIZE,USED,PRIO
  else
    t "Active: no" "活跃：否"
  fi
  t "In /etc/fstab (comes back after reboot): $(grep -cE '^[^#].*[[:space:]]swap[[:space:]]' "$R/etc/fstab" 2>/dev/null || true) entry(ies)" "/etc/fstab 中的条目（重启后自动挂载）：$(grep -cE '^[^#].*[[:space:]]swap[[:space:]]' "$R/etc/fstab" 2>/dev/null || true) 条"
  t "vm.swappiness: $(cat /proc/sys/vm/swappiness 2>/dev/null)" "vm.swappiness：$(cat /proc/sys/vm/swappiness 2>/dev/null)"
  t "== SSH port ==" "== SSH 端口 =="
  ssh_ports
  t "== Node.js ==" "== Node.js =="
  show_node
  t "== Docker ==" "== Docker =="
  show_docker
}

# ---------- 10: delete this script ----------
opt_remove() {
  local a self
  self=$(realpath -- "$0" 2>/dev/null || echo "$0")
  # only ever delete a file that really is this script
  if [ ! -f "$self" ] || ! head -n 2 "$self" | grep -q '^# toolww:'; then
    t "Not running from a script file, nothing to delete." "当前不是从脚本文件运行的，没有可删除的文件。"; return 0
  fi
  ask a "Delete $self? Settings already applied are NOT undone. [Enter/y = delete, n = cancel]:" "删除 $self？已经做过的设置不会被撤销。[回车/y = 删除，n = 取消]："
  if is_no "$a"; then return 0; fi
  rm -f -- "$self" && t "Deleted. Download it again from the repository whenever you need it." "已删除。需要时可从仓库重新下载。"
  exit 0
}

main() {
  if [ "$EUID" -ne 0 ] && [ -z "${TOOLWW_TEST:-}" ]; then echo "Run as root: sudo bash $0"; exit 1; fi
  local a
  echo "Language / 语言:  1) English (default)   2) 简体中文"
  read -r -p "> " a || exit 0
  if [ "$a" = 2 ]; then L=zh; fi
  while :; do
    echo
    echo "---------------- toolww ----------------"
    t " 1) Update the system, install git vim nano unzip curl" " 1) 更新系统并安装 git vim nano unzip curl"
    t " 2) ufw / swap / SSH" " 2) ufw / swap / SSH"
    t " 3) Install Node.js (latest LTS)" " 3) 安装 Node.js（最新长期支持版）"
    t " 4) Install Docker (official repository)" " 4) 安装 Docker（官方源）"
    t " 5) Show firewall, timezone, swap, SSH port, Node.js/npm and Docker/Compose" " 5) 查看防火墙、时区、swap、SSH 端口、Node.js/npm 与 Docker/Compose"
    t " 6) 切换为简体中文" " 6) Switch to English"
    t " 9) Quit" " 9) 退出"
    t "10) Delete this script" "10) 删除脚本"
    ask a "Choose [1-6, 9, 10]:" "请选择 [1-6, 9, 10]："
    case "$a" in
      1) opt_update || failed ;;
      2) opt_base || failed ;;
      3) opt_node || failed ;;
      4) opt_docker || failed ;;
      5) opt_check ;;
      6) if [ "$L" = zh ]; then L=en; else L=zh; fi ;;
      9) exit 0 ;;
      10) opt_remove ;;
      '') ;;
      *) t "Unknown choice: $a" "无效选项：$a" ;;
    esac
  done
}

main "$@"

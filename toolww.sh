#!/usr/bin/env bash
# toolww: first-run setup for a fresh Ubuntu VPS (written for 26.04 amd64).
# Run as root: bash /root/toolww.sh
set -uo pipefail
umask 022

R="${TOOLWW_ROOT:-}"   # test hook: prefix for the files this script writes
SSH_CONF="$R/etc/ssh/sshd_config.d/00-toolww.conf"
F2B_CONF="$R/etc/fail2ban/jail.d/toolww.local"   # read after the package's own jail.d/*.conf, so it wins
SWAP_FILE="$R/swapfile"
LANG_FILE="$R/root/.toolww-lang"   # remembers the language picked in the menu
CF_TAG=toolww-cloudflare WL_TAG=toolww-whitelist SSH_TAG=toolww-ssh QUICK_TAG=toolww-quick ALL_TAG=toolww-allow-all
L=en

t()      { if [ "$L" = zh ]; then printf '%s\n' "$2"; else printf '%s\n' "$1"; fi; }
ask()    { local _p; _p=$(t "$2" "$3"); read -r -p "$_p " "$1" || exit 0; }   # closed stdin ends the script
is_no()  { case "$1" in n|N) return 0 ;; esac; return 1; }
is_yes() { case "$1" in y|Y) return 0 ;; esac; return 1; }
# a fresh VPS is often still running its own first-boot apt job: wait for the lock instead of failing
apt_get() { apt-get -o DPkg::Lock::Timeout=600 "$@"; }
failed()  { t "That step did NOT finish. See the messages above." "该步骤未完成，请查看上面的信息。"; }
unknown() { t "Unknown choice: $1" "无效选项：$1"; }
fw_used() {   # true when ufw is part of this server's setup: switched on, or holding rules
  command -v ufw >/dev/null 2>&1 && { ufw_active || grep -q '^ufw ' <<<"$(ufw show added 2>/dev/null)"; }
}
step_go() {   # announces one step of option 2; false when the user skips it
  local a
  echo
  ask a "$1 [Enter/y = start, n = skip]:" "$2 [回车/y = 开始，n = 跳过]："
  ! is_no "$a"
}
need_ufw() {   # true when ufw is there, or the user agreed to install it
  if command -v ufw >/dev/null 2>&1; then return 0; fi
  local a
  ask a "ufw is not installed. Install it now? [Enter/y = install, n = cancel]:" "未安装 ufw，是否现在安装？[回车/y = 安装，n = 取消]："
  if is_no "$a"; then return 1; fi
  apt_get install -y ufw
}

# ---------- 1: update ----------
opt_update() {
  export DEBIAN_FRONTEND=noninteractive
  apt_get update &&
    # confold: an upgrade must not stop on a "keep your config file?" question
    apt_get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold upgrade &&
    apt_get -y install git vim nano unzip curl fail2ban &&
    systemctl enable --now fail2ban >/dev/null 2>&1   # the package does this itself; this makes sure of it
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
  need_ufw || return 1
  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  local ranges r n=0
  if ranges=$(cf_ranges); then
    # shortcut: ranges Cloudflare retires are not removed, delete them with option 5 if that ever happens
    while read -r r; do
      ufw allow proto tcp from "$r" to any port 443 comment "$CF_TAG" >/dev/null && n=$((n + 1))
    done <<<"$ranges"
    t "443/tcp is open for $n Cloudflare ranges." "已对 $n 个 Cloudflare 网段开放 443/tcp。"
  else
    t "Could not fetch the Cloudflare ranges. The 443 rules were NOT changed." "无法获取 Cloudflare 网段，443 规则未改动。"
  fi
}

TZ_LIST=(UTC Asia/Tokyo Asia/Shanghai Asia/Hong_Kong Asia/Taipei Asia/Singapore Asia/Seoul Asia/Kolkata Asia/Dubai
  Europe/London Europe/Berlin Europe/Paris Europe/Moscow America/New_York America/Chicago America/Denver
  America/Los_Angeles America/Sao_Paulo Australia/Sydney Pacific/Auckland)

step_timezone() {
  local tz cur i
  cur=$(timedatectl show -p Timezone --value 2>/dev/null)
  for i in "${!TZ_LIST[@]}"; do   # the offset is today's, so it follows daylight saving time
    printf '%2d) %-20s UTC%s\n' $((i + 1)) "${TZ_LIST[i]}" "$(TZ=${TZ_LIST[i]} date +%:z)"
  done
  ask tz "Timezone, current is $cur [Enter = 1 (UTC), or a number above, or a name like Europe/Rome]:" "时区，当前为 $cur [回车 = 1（UTC），或输入上面的序号，或输入名称如 Europe/Rome]："
  tz=${tz:-1}
  if [[ "$tz" =~ ^[0-9]{1,3}$ ]]; then
    i=$((10#$tz))
    if [ "$i" -lt 1 ] || [ "$i" -gt "${#TZ_LIST[@]}" ]; then
      t "Not in the list: $tz. The timezone was not changed." "序号不在列表中：$tz。时区未改动。"; return 0
    fi
    tz=${TZ_LIST[i - 1]}
  fi
  if timedatectl set-timezone -- "$tz"; then
    t "Timezone set to $tz." "时区已设置为 $tz。"
  else
    t "Unknown timezone: $tz (list them with: timedatectl list-timezones)" "未知时区：$tz（可用 timedatectl list-timezones 查看）"
  fi
}

swap_tab() { echo "${SWAP_FILE#"$R"}"; }   # the swap file's path as /etc/fstab names it
fstab_swap() {   # adds the swap line once, and never glued onto an unterminated last line
  local tab="$R/etc/fstab" p
  p=$(swap_tab)
  if awk -v p="$p" '$1 == p { f = 1 } END { exit !f }' "$tab" 2>/dev/null; then return 0; fi
  if [ -s "$tab" ] && [ -n "$(tail -c1 "$tab")" ]; then echo >>"$tab" || return 1; fi
  echo "$p none swap sw 0 0" >>"$tab"
}
fstab_pri() {   # $1 = priority, "" for the system default, or "drop" to remove the line; other options on it are kept
  local tab="$R/etc/fstab" tmp rc
  tmp=$(mktemp) || return 1
  awk -v p="$(swap_tab)" -v pri="$1" '
    $1 == p {
      if (pri == "drop") next
      n = split($4, o, ","); s = ""
      for (i = 1; i <= n; i++) if (o[i] !~ /^pri=/) s = s (s == "" ? "" : ",") o[i]
      if (pri != "") s = s (s == "" ? "" : ",") "pri=" pri
      $4 = (s == "" ? "sw" : s)
    }
    { print }' "$tab" >"$tmp" && cat "$tmp" >"$tab"   # cat, not mv: fstab keeps its owner and mode
  rc=$?
  rm -f "$tmp"
  return $rc
}
swap_active() { swapon --show --noheadings 2>/dev/null | grep -q .; }
swap_target() {   # sets SWAP_FILE: the active swap file, whatever its path, or /swapfile when no swap is active
  local list
  list=$(swapon --show=NAME,TYPE --noheadings 2>/dev/null)
  SWAP_FILE="$R/swapfile"
  if [ -z "$list" ]; then return 0; fi
  # a partition, zram, or several swaps at once: not something to delete and recreate
  if [ "$(grep -c . <<<"$list")" != 1 ] || [ "$(awk '{print $2}' <<<"$list")" != file ]; then return 1; fi
  SWAP_FILE=$(awk '{print $1}' <<<"$list")
}
not_a_file() {
  t "This tool can only change a swap FILE, and only when it is the one active swap. Yours is a partition, zram, or more than one swap, so it is left alone:" "本工具只能修改 swap 文件，而且它必须是唯一活跃的 swap。当前的 swap 是分区、zram，或不止一个，因此不做改动："
  swapon --show
}
swap_pri() {
  awk -v p="$(swap_tab)" '$1 == p { n = split($4, o, ","); for (i = 1; i <= n; i++) if (o[i] ~ /^pri=[0-9]+$/) { print substr(o[i], 5); exit } }' "$R/etc/fstab" 2>/dev/null
}
swap_on() {   # with the priority recorded in /etc/fstab, when there is one
  local p; p=$(swap_pri)
  if [ -n "$p" ]; then swapon -p "$p" "$SWAP_FILE"; else swapon "$SWAP_FILE"; fi
}
swap_size_mb() {   # asks for a size and sets MB; $1 = MB the current swap file gives back when it is replaced
  local g avail
  ask g "Size in GB, 1 GB = 1024 MB [Enter = 4]:" "大小（GB，1 GB = 1024 MB）[回车 = 4]："
  g=${g:-4}
  if ! [[ "$g" =~ ^[0-9]{1,4}(\.[0-9]{1,3})?$ ]]; then t "Not a number: $g" "不是有效数字：$g"; return 1; fi
  MB=$(awk -v g="$g" 'BEGIN { printf "%d", g * 1024 }')
  avail=$(($(df --output=avail -m "$(dirname "$SWAP_FILE")" | tail -n 1 | tr -d ' ') + ${1:-0}))
  if [ "$MB" -lt 1 ] || [ "$MB" -gt $((avail - 1024)) ]; then
    t "Size must be above 0 and leave 1 GB of disk free (available: $avail MB)." "大小必须大于 0，且需保留 1 GB 磁盘空间（可用：$avail MB）。"
    return 1
  fi
}
make_swap() {   # $1 = MB; creates and enables the swap file, and removes it again if any step fails
  local f=$SWAP_FILE
  # dd instead of fallocate: a swap file made by fallocate fails on some filesystems
  if (umask 077; dd if=/dev/zero of="$f" bs=1M count="$1" status=progress) && chmod 600 "$f" &&
    mkswap "$f" >/dev/null && swap_on && fstab_swap; then return 0; fi
  swapoff "$f" 2>/dev/null; rm -f "$f"   # do not leave a multi-GB file behind
  return 1
}
show_swap() {
  if swap_active; then
    t "Active: yes" "活跃：是"
    swapon --show=NAME,TYPE,SIZE,USED,PRIO
  else
    t "Active: no" "活跃：否"
  fi
  t "In /etc/fstab (comes back after reboot): $(grep -cE '^[^#].*[[:space:]]swap[[:space:]]' "$R/etc/fstab" 2>/dev/null || true) entry(ies)" "/etc/fstab 中的条目（重启后自动挂载）：$(grep -cE '^[^#].*[[:space:]]swap[[:space:]]' "$R/etc/fstab" 2>/dev/null || true) 条"
  t "vm.swappiness: $(cat /proc/sys/vm/swappiness 2>/dev/null)" "vm.swappiness：$(cat /proc/sys/vm/swappiness 2>/dev/null)"
}

step_swap() {
  if swap_active; then t "Swap already exists, nothing to do:" "已存在 swap，无需操作："; swapon --show; return 0; fi
  SWAP_FILE="$R/swapfile"
  t "No swap found, creating $SWAP_FILE." "未发现 swap，将创建 $SWAP_FILE。"
  swap_size_mb 0 || return 1
  if [ -e "$SWAP_FILE" ]; then t "$SWAP_FILE already exists, not touching it. Option 6 can replace it." "$SWAP_FILE 已存在，不做改动。可用选项 6 替换。"; return 1; fi
  if make_swap "$MB"; then
    t "Swap of $MB MB is active and will come back after reboot (default priority)." "已启用 $MB MB swap，重启后自动挂载（默认优先级）。"
  else
    t "Creating swap failed." "创建 swap 失败。"; return 1
  fi
}

step_whitelist() {
  local ip net a
  need_ufw || return 0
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

f2b_ssh() {   # guards the port SSH is on right now: 5 failures within 1 hour ban the address for 24 hours
  local p i ignore="127.0.0.1/8 ::1"
  p=$(ssh_port)
  command -v fail2ban-client >/dev/null 2>&1 || apt_get install -y fail2ban || return 1
  # whitelisted addresses are never banned, so a few mistyped passwords cannot lock their owner out for a day
  if command -v ufw >/dev/null 2>&1; then
    ignore="$ignore $(ufw show added 2>/dev/null | grep "$WL_TAG" | awk '{print $4}' | xargs)"
  fi
  # only what differs from the package's [sshd] jail, which already reads the journal
  mkdir -p "${F2B_CONF%/*}" && printf '%s\n' "# toolww: SSH brute-force protection, written by option 2" \
    "[sshd]" "enabled = true" "port = $p" "maxretry = 5" "findtime = 1h" "bantime = 24h" "ignoreip = ${ignore% }" >"$F2B_CONF" || return 1
  systemctl enable fail2ban >/dev/null 2>&1
  if systemctl restart fail2ban; then
    for i in 1 2 3 4 5 6 7 8 9 10; do   # the server needs a moment before it answers
      if fail2ban-client status sshd >/dev/null 2>&1; then
        t "fail2ban guards SSH port $p: 5 failures within 1 hour ban the address for 24 hours. Unban with: fail2ban-client set sshd unbanip ADDRESS" "fail2ban 已防护 SSH 端口 $p：1 小时内失败 5 次，封禁该地址 24 小时。解封命令：fail2ban-client set sshd unbanip 地址"
        return 0
      fi
      sleep 1
    done
  fi
  rm -f "$F2B_CONF"
  systemctl restart fail2ban >/dev/null 2>&1
  t "fail2ban did not start with these settings, so they were removed again. Check: journalctl -u fail2ban" "fail2ban 无法以这些设置启动，已将其移除。请检查：journalctl -u fail2ban"
  return 1
}

step_ssh() {
  local a rc=0 on=
  if [ -e "$F2B_CONF" ]; then
    on=1
    ask a "fail2ban already guards SSH. Keep it? [Enter/y = keep, n = remove]:" "fail2ban 已在防护 SSH，是否保留？[回车/y = 保留，n = 移除]："
  else
    ask a "Protect SSH against brute force with fail2ban? 5 failures within 1 hour ban the address for 24 hours. [Enter/y = yes, n = no]:" "是否用 fail2ban 防护 SSH 防爆破？1 小时内失败 5 次，封禁该地址 24 小时。[回车/y = 是，n = 否]："
  fi
  ssh_move || rc=1
  # after the move, so that fail2ban guards the port SSH really ended up on
  if ! is_no "$a"; then
    f2b_ssh || rc=1
  elif [ -n "$on" ]; then
    rm -f "$F2B_CONF"
    systemctl restart fail2ban >/dev/null 2>&1
    t "The fail2ban settings of this tool were removed. The package's own defaults remain." "已移除本工具的 fail2ban 设置，软件包自带的默认设置仍然保留。"
  fi
  return $rc
}

ssh_move() {
  local old new a from expose=y moved= fw=
  if fw_used; then fw=1; fi   # empty: this server does not use ufw, so only the port moves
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

  if [ -z "$fw" ]; then
    a=
  elif ufw_active && has_whitelist && ! grep -qE "$(ssh_rule_pat "$old")" <<<"$(ufw show added 2>/dev/null)"; then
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
  if [ -n "$fw" ] && [ "$expose" = y ] && ! ufw allow "$new/tcp" comment "$SSH_TAG" >/dev/null; then
    t "Could not add the firewall rule for port $new. SSH was not changed." "无法添加端口 $new 的防火墙规则，SSH 未改动。"
    return 1
  fi
  if [ "$new" != "$old" ]; then
    if ! set_ssh_port "$new"; then
      if [ -n "$fw" ]; then
        ufw delete allow "$new/tcp" >/dev/null 2>&1
        ufw allow "$old/tcp" comment "$SSH_TAG" >/dev/null
      fi
      if port_busy "$old"; then
        t "Could not move SSH to $new. Everything was put back: SSH is still on $old and open to everyone." "无法将 SSH 改到 $new，已全部还原：SSH 仍在 $old 且对全网开放。"
      else
        t "Could not move SSH to $new, and nothing is listening on $old either. Do NOT close this session. Check: systemctl status ssh" "无法将 SSH 改到 $new，且 $old 也没有在监听。请不要关闭当前会话，检查：systemctl status ssh"
      fi
      return 1
    fi
    if [ -n "$fw" ]; then drop_ssh_rules "$old"; fi
    t "SSH now listens on port $new. Keep this session open and test a NEW connection first:  ssh -p $new user@server" "SSH 现在监听端口 $new。请保持当前会话不要关闭，先用新端口另开一个连接测试：ssh -p $new 用户@服务器"
  fi
  if [ -z "$fw" ]; then
    t "ufw is not in use on this server, so no firewall rule was changed. If your provider has a firewall, allow port $new there." "本机没有使用 ufw，未改动任何防火墙规则。如果服务商有防火墙，请在那里放行端口 $new。"
  elif [ "$expose" = n ]; then
    drop_ssh_rules "$new"
    t "SSH port $new is reachable from whitelisted addresses only." "SSH 端口 $new 仅白名单地址可访问。"
  else
    t "SSH port $new is open to everyone." "SSH 端口 $new 对全网开放。"
  fi
}

ssh_gate() {   # last gate: refuses, with the reason, when switching the firewall on would cut SSH off
  local p
  p=$(ssh_port)
  if ! port_busy "$p"; then
    t "sshd is configured for port $p but nothing is listening there. ufw was NOT enabled. Fix SSH first." "sshd 配置的端口是 $p，但该端口没有在监听。未启用 ufw，请先修复 SSH。"
    return 1
  fi
  if ! grep -qE "$(ssh_rule_pat "$p")|$WL_TAG|$ALL_TAG" <<<"$(ufw show added 2>/dev/null)"; then
    t "No firewall rule lets anyone reach SSH port $p. ufw was NOT enabled. Allow it first: option 2, or \"Allow a port\" in option 5." "没有任何规则放行 SSH 端口 $p，未启用 ufw。请先放行：选项 2，或选项 5 中的“放行端口”。"
    return 1
  fi
}
ufw_on()   { ufw --force enable >/dev/null && systemctl enable ufw >/dev/null 2>&1; }
unit_state() {   # $1 = is-active or is-enabled, $2 = unit; systemctl's own word, or "no" when it has none
  local s
  s=$(systemctl "$1" "$2" 2>/dev/null)
  echo "${s:-no}"
}
fw_state() {   # running or not, default policies, and whether it comes up at boot
  ufw status verbose | sed '/^$/q'
  t "Starts at boot: $(unit_state is-enabled ufw)" "开机自启：$(unit_state is-enabled ufw)"
}
show_f2b() {
  local st
  if ! command -v fail2ban-client >/dev/null 2>&1; then t "fail2ban is not installed" "未安装 fail2ban"; return 0; fi
  t "Running: $(unit_state is-active fail2ban)" "运行状态：$(unit_state is-active fail2ban)"
  t "Starts at boot: $(unit_state is-enabled fail2ban)" "开机自启：$(unit_state is-enabled fail2ban)"
  if ! st=$(fail2ban-client status sshd 2>/dev/null); then
    t "SSH brute-force protection: off" "SSH 防爆破：未开启"; return 0
  fi
  t "SSH brute-force protection: on" "SSH 防爆破：已开启"
  if [ -e "$F2B_CONF" ]; then
    grep -E '^(port|maxretry|findtime|bantime|ignoreip) ' "$F2B_CONF" | sed 's/^/  /'
  else
    t "  with the package's default values (set your own in step 5 of option 2)" "  使用软件包的默认数值（可在选项 2 的步骤 5 中设置）"
  fi
  sed -nE 's/^[^A-Za-z]*((Currently banned|Banned IP list):.*)/  \1/p' <<<"$st"
}
fw_list() {   # state first, then every rule with its number (saved rules when ufw is off, they have no numbers)
  fw_state
  if ufw_active; then ufw status numbered | sed '1,/^$/d'; else ufw show added; fi
}

step_enable() {
  local a other p add=
  need_ufw || return 0
  p=$(ssh_port)
  # ufw is off and no rule covers SSH (the SSH step was skipped): SSH is open to everyone right now,
  # so enabling adds a rule that keeps it that way. In every other case the gate decides.
  if ! ufw_active && port_busy "$p" && ! grep -qE "$(ssh_rule_pat "$p")|$WL_TAG|$ALL_TAG" <<<"$(ufw show added 2>/dev/null)"; then
    add=1
  else
    ssh_gate || return 1
  fi
  other=$(grep '^ufw ' <<<"$(ufw show added 2>/dev/null)" | grep -v 'toolww-')
  if [ -n "$other" ]; then
    t "Rules NOT created by this tool. They stay in force, delete them by hand if unwanted:" "以下规则不是本工具创建的，它们仍然生效，如不需要请手动删除："
    printf '  %s\n' "$other"
  fi
  t "Listening on public addresses right now. Whatever is not allowed by a rule becomes unreachable from outside:" "当前在公网地址上监听的端口。未被规则放行的，启用后外部将无法访问："
  ss -tulnH 2>/dev/null | awk '$5 !~ /^(127\.|\[::1\])/ { print "  " $1, $5 }' | sort -u
  if [ -n "$add" ]; then
    t "No rule allows SSH port $p yet. One will be added so that SSH stays open to everyone, as it is now." "目前没有规则放行 SSH 端口 $p。启用时会添加一条，让 SSH 像现在一样对全网开放。"
  fi
  ask a "Enable ufw now and at every boot? [Enter/y = yes, n = no]:" "现在启用 ufw 并设为开机自启？[回车/y = 启用，n = 不启用]："
  if is_no "$a"; then return 0; fi
  if [ -n "$add" ] && ! ufw allow "$p/tcp" comment "$SSH_TAG" >/dev/null; then
    t "Could not add the rule for SSH port $p. ufw was NOT enabled." "无法添加 SSH 端口 $p 的规则，未启用 ufw。"; return 1
  fi
  if ufw_on; then
    t "ufw is active and starts at boot." "ufw 已启用并设为开机自启。"
  else
    t "Enabling ufw failed." "启用 ufw 失败。"; return 1
  fi
}

opt_base() {   # every step waits for its own go-ahead, and a step that fails does not stop the ones after it
  if step_go "Step 1/6: firewall rules. Sets ufw to deny incoming and allow outgoing, and allows 443/tcp from Cloudflare. This does NOT switch ufw on." "步骤 1/6：防火墙规则。将 ufw 设为拒绝入站、允许出站，并对 Cloudflare 放行 443/tcp。这一步不会开启 ufw。"; then fw_base || failed; fi
  if step_go "Step 2/6: timezone." "步骤 2/6：时区。"; then step_timezone; fi
  if step_go "Step 3/6: swap. Creates a swap file when the server has none." "步骤 3/6：swap。服务器没有 swap 时创建一个 swap 文件。"; then step_swap || failed; fi
  if step_go "Step 4/6: whitelist. Adds ufw rules that let the addresses you name reach every port." "步骤 4/6：白名单。添加 ufw 规则，让你指定的地址可以访问所有端口。"; then step_whitelist; fi
  if step_go "Step 5/6: SSH port. Moves SSH to another port." "步骤 5/6：SSH 端口。把 SSH 改到其他端口。"; then step_ssh || failed; fi
  if step_go "Step 6/6: switch ufw on, now and at every boot." "步骤 6/6：开启 ufw，并设为开机自启。"; then step_enable || failed; fi
}

keep_installed() {   # $1 = node | docker; true when it is there already and stays. False after y: the caller purges it, then installs
  command -v "$1" >/dev/null 2>&1 || return 1
  local a
  t "Already installed:" "已安装："
  "show_$1"
  if [ "$1" = node ]; then
    ask a "Uninstall it completely and install again? Global npm packages (npm -g) are deleted too. [Enter/n = no, y = yes]:" "是否彻底卸载后重新安装？全局 npm 包（npm -g）也会一并删除。[回车/n = 否，y = 是]："
  else
    ask a "Uninstall it completely and install again? Containers stop while this runs. Images, containers and volumes in /var/lib/docker are kept. [Enter/n = no, y = yes]:" "是否彻底卸载后重新安装？期间容器会停止。/var/lib/docker 中的镜像、容器和数据卷会保留。[回车/n = 否，y = 是]："
  fi
  ! is_yes "$a"
}

# ---------- 3: Node.js ----------
opt_node() {
  local s rc
  if keep_installed node; then return 0; fi
  if command -v node >/dev/null 2>&1; then   # still here: the user asked for a clean reinstall
    apt_get purge -y nodejs && rm -rf "$R/usr/lib/node_modules" || return 1
  fi
  s=$(mktemp) || return 1
  # downloaded whole before it runs, so a dropped connection cannot execute half a script
  curl -fsSL https://deb.nodesource.com/setup_lts.x -o "$s" && bash "$s" && apt_get install -y nodejs && show_node
  rc=$?; rm -f "$s"; return $rc
}

# ---------- 4: Docker (steps from docs.docker.com/engine/install/ubuntu) ----------
opt_docker() {
  local old a
  if keep_installed docker; then return 0; fi
  if command -v docker >/dev/null 2>&1; then   # still here: the user asked for a clean reinstall
    # only what is installed, apt-get fails on a name it does not know. /var/lib/docker is not touched by a purge
    old=$(dpkg --get-selections docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin docker-ce-rootless-extras 2>/dev/null | cut -f1 | xargs)
    # shellcheck disable=SC2086
    if [ -n "$old" ]; then apt_get purge -y $old || return 1; fi
  fi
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
show_ips() {   # the addresses on this machine's own interfaces, public ones first; nothing is asked of an outside service
  local v a pub priv o_pub= o_priv=
  for v in 4 6; do
    pub= priv=
    for a in $(ip -o -"$v" addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | sort -u); do
      case "$a" in   # 10/8, 192.168/16, 169.254/16, 172.16/12, 100.64/10 (carrier NAT), fc00::/7
        10.* | 192.168.* | 169.254.* | 172.1[6-9].* | 172.2[0-9].* | 172.3[01].* | 100.6[4-9].* | 100.[7-9][0-9].* | 100.1[01][0-9].* | 100.12[0-7].* | f[cd]??:*) priv+=" $a" ;;
        *) pub+=" $a" ;;
      esac
    done
    o_pub+="$(t "Public" "公网") IPv$v:${pub:- -}"$'\n'
    o_priv+="$(t "Private" "内网") IPv$v:${priv:- -}"$'\n'
  done
  printf '%s%s' "$o_pub" "$o_priv"
}

opt_check() {
  t "== IP ==" "== IP =="
  show_ips
  t "== Firewall ==" "== 防火墙 =="
  if need_ufw; then fw_list; else t "ufw is not installed" "未安装 ufw"; fi
  t "== fail2ban ==" "== fail2ban =="
  show_f2b
  t "== Timezone ==" "== 时区 =="
  timedatectl show -p Timezone --value
  t "== Swap ==" "== Swap =="
  show_swap
  t "== SSH port ==" "== SSH 端口 =="
  ssh_ports
  t "== Node.js ==" "== Node.js =="
  show_node
  t "== Docker ==" "== Docker =="
  show_docker
}

# ---------- 6: ufw quick commands ----------
fw_delete() {
  local n line a p
  if ! ufw_active; then
    t "ufw is inactive, so its rules have no numbers. Enable it with option 2 first." "ufw 未启用，规则没有序号。请先用选项 2 启用。"; return 1
  fi
  ufw status numbered
  ask n "Number of the rule to delete [Enter = cancel]:" "要删除的规则序号 [回车 = 取消]："
  if [ -z "$n" ]; then return 0; fi
  if ! [[ "$n" =~ ^[0-9]{1,4}$ ]]; then t "Not a rule number: $n" "不是有效序号：$n"; return 1; fi
  n=$((10#$n))
  if ! line=$(ufw status numbered | grep -E "^\[ *$n\]"); then t "There is no rule $n." "没有序号为 $n 的规则。"; return 1; fi
  echo "$line"
  p=$(ssh_port)
  if grep -qE "(^|[^0-9])$p(/tcp)?([^0-9]|\$)|$WL_TAG|$ALL_TAG|OpenSSH" <<<"${line#*]}"; then
    t "WARNING: this may be the rule that lets YOU reach SSH (port $p). Deleting it can lock you out." "警告：这可能正是你连接 SSH（端口 $p）所依赖的规则，删除后可能把自己锁在外面。"
  fi
  ask a "Delete this rule? [y = delete, Enter/n = keep]:" "删除这条规则？[y = 删除，回车/n = 保留]："
  if ! is_yes "$a"; then return 0; fi
  ufw --force delete "$n"
}

ask_proto() {   # sets PROTO to "" (all), tcp, udp or icmp
  local a
  while :; do
    ask a "Protocol [Enter/y = all, 1 = tcp, 2 = udp, 3 = icmp]:" "协议 [回车/y = 全部，1 = tcp，2 = udp，3 = icmp]："
    case "$a" in '' | y | Y) PROTO= ;; 1) PROTO=tcp ;; 2) PROTO=udp ;; 3) PROTO=icmp ;; *) unknown "$a"; continue ;; esac
    return 0
  done
}

ask_ports() {   # sets PORTS to "" (all), N or N:M. With "need" a port is required and Enter cancels (returns 1)
  local a lo hi need=${1:-}
  while :; do
    if [ -n "$need" ]; then
      ask a "Port or range, like 8080 or 8000-8100 [Enter = cancel]:" "端口或范围，例如 8080 或 8000-8100 [回车 = 取消]："
      if [ -z "$a" ]; then return 1; fi
    else
      ask a "Ports [Enter/y = all, or a port like 8080, or a range like 8000-8100]:" "端口 [回车/y = 全部，或端口号如 8080，或范围如 8000-8100]："
      case "$a" in '' | y | Y) PORTS=; return 0 ;; esac
    fi
    if [[ "$a" =~ ^([0-9]{1,5})([:-]([0-9]{1,5}))?$ ]]; then
      lo=$((10#${BASH_REMATCH[1]})); hi=$((10#${BASH_REMATCH[3]:-$lo}))
      if [ "$lo" -ge 1 ] && [ "$hi" -le 65535 ] && [ "$lo" -le "$hi" ]; then
        if [ "$lo" = "$hi" ]; then PORTS=$lo; else PORTS="$lo:$hi"; fi
        return 0
      fi
    fi
    t "Not a port or range: $a" "不是有效的端口或范围：$a"
  done
}

icmp_note() {
  t "No rule was added: ufw rules cannot name ICMP. Ping (ICMP echo) is already accepted from everyone by ufw's built-in rules in /etc/ufw/before.rules." "没有添加规则：ufw 的规则不支持指定 ICMP。ping（ICMP echo）已由 ufw 的内置规则（/etc/ufw/before.rules）对所有来源放行。"
}

ufw_allow() {   # $1 = address or "" for everyone, $2 = protocol or "", $3 = ports or ""
  local addr=${1:-any} tag=$QUICK_TAG p protos=("$2") rc=0
  if [ -z "$2$3" ]; then tag=$WL_TAG; fi   # every port and protocol for one address: that is a whitelist entry
  # ufw wants a protocol with a port range, so "all protocols" becomes one rule each for tcp and udp
  if [ -z "$2" ] && [[ "$3" == *:* ]]; then protos=(tcp udp); fi
  for p in "${protos[@]}"; do
    if [ -z "$1" ]; then
      ufw allow "$3${p:+/$p}" comment "$tag" || rc=1   # everyone: the short form, 8080 or 8080/tcp
    else
      ufw allow ${p:+proto "$p"} from "$addr" to any ${3:+port "$3"} comment "$tag" || rc=1
    fi
  done
  return $rc
}

fw_allow_addr() {
  local ip net
  ask ip "Address to allow, IPv4 or IPv6 (a range like 203.0.113.0/24 works too) [Enter = cancel]:" "要放行的地址，IPv4 或 IPv6（也可以是 203.0.113.0/24 这样的网段）[回车 = 取消]："
  if [ -z "$ip" ]; then return 0; fi
  if ! net=$(norm_ip "$ip"); then t "Not a valid address: $ip" "不是有效地址：$ip"; return 1; fi
  case "$net" in *:*) echo "IPv6: $net" ;; *) echo "IPv4: $net" ;; esac
  ask_proto
  if [ "$PROTO" = icmp ]; then icmp_note; return 0; fi
  ask_ports
  ufw_allow "$net" "$PROTO" "$PORTS"
}

fw_allow_port() {
  local ip net=
  ask_ports need || return 0
  ask_proto
  if [ "$PROTO" = icmp ]; then icmp_note; return 0; fi
  ask ip "Source address, IPv4 or IPv6 [Enter = everyone]:" "来源地址，IPv4 或 IPv6 [回车 = 对所有 IPv4 和 IPv6 放行]："
  if [ -n "$ip" ] && ! net=$(norm_ip "$ip"); then t "Not a valid address: $ip" "不是有效地址：$ip"; return 1; fi
  ufw_allow "$net" "$PROTO" "$PORTS"
}

fw_toggle() {
  local a
  if ufw_active; then
    ask a "ufw is ON. Turn it off? Every listening port becomes reachable from outside. [Enter/y = turn off, n = keep on]:" "ufw 当前已开启，是否关闭？关闭后所有监听端口都能从外部访问。[回车/y = 关闭，n = 保持开启]："
    if ! is_no "$a"; then ufw disable >/dev/null || return 1; fi
  else
    ask a "ufw is OFF. Turn it on? [Enter/y = turn on, n = keep off]:" "ufw 当前已关闭，是否开启？[回车/y = 开启，n = 保持关闭]："
    if ! is_no "$a"; then ssh_gate && ufw_on || return 1; fi
  fi
  fw_state
}

fw_allow_all() {   # ufw switched on, but letting everything in: for servers filtered by the provider's firewall
  local a
  ask a "Allow ALL incoming traffic (every address, IPv4 and IPv6, every protocol, every port) and make sure ufw is on? The other rules stay, but they no longer keep anyone out. [Enter/y = yes, n = cancel]:" "允许所有入站流量（所有地址，IPv4 和 IPv6，全部协议，全部端口）并确保 ufw 已开启？其他规则仍会保留，但不再起限制作用。[回车/y = 是，n = 取消]："
  if is_no "$a"; then return 0; fi
  # the rule goes in before ufw comes up, so nothing is cut off in between
  ufw allow from any to any comment "$ALL_TAG" || return 1
  if ! ufw_active; then ufw_on || return 1; fi
  fw_state
  t "Everything is allowed in now. To filter again, delete the rule marked $ALL_TAG with 2 in this menu." "现在所有入站流量都已放行。想恢复限制时，用本菜单的 2 删除备注为 $ALL_TAG 的规则。"
}

opt_ufw() {
  local a
  need_ufw || return 1
  while :; do
    echo
    echo "------------- toolww / ufw --------------"
    t " 1) Show ufw status and list all rules with their numbers" " 1) 显示 ufw 状态并按序号列出所有规则"
    t " 2) Delete a rule by number" " 2) 按序号删除规则"
    t " 3) Allow an address" " 3) 放行地址"
    t " 4) Allow a port" " 4) 放行端口"
    t " 5) Turn ufw on or off" " 5) 打开或关闭 ufw"
    t " 6) Allow all incoming traffic and turn ufw on" " 6) 允许所有入站流量并开启 ufw"
    t " 7) Back to the main menu" " 7) 回到主菜单"
    ask a "Choose [1-7]:" "请选择 [1-7]："
    case "$a" in
      1) fw_list ;;
      2) fw_delete || failed ;;
      3) fw_allow_addr || failed ;;
      4) fw_allow_port || failed ;;
      5) fw_toggle || failed ;;
      6) fw_allow_all || failed ;;
      7) return 0 ;;
      '') ;;
      *) unknown "$a" ;;
    esac
  done
}

# ---------- 7: swap quick commands ----------
swap_resize() {
  local old=0
  if ! swap_target; then not_a_file; return 1; fi
  if [ -e "$SWAP_FILE" ]; then old=$(($(stat -c %s "$SWAP_FILE") / 1048576)); fi
  t "Swap file: $SWAP_FILE, now $old MB" "swap 文件：$SWAP_FILE，当前 $old MB"
  swap_size_mb "$old" || return 1
  # what is in swap has to fit back into RAM before the file can go
  if swap_active && ! swapoff "$SWAP_FILE"; then
    t "Could not switch the current swap off (not enough free memory?). Nothing was changed." "无法关闭当前 swap（可用内存不足？）。未做任何改动。"; return 1
  fi
  rm -f "$SWAP_FILE"
  if make_swap "$MB"; then
    t "Swap is now $MB MB." "swap 现在为 $MB MB。"; show_swap
  else
    t "Creating the new swap failed. There is NO swap right now, run this step again." "创建新的 swap 失败。当前没有 swap，请重新执行这一步。"; return 1
  fi
}

swap_priority() {
  local p
  if ! swap_active; then t "No swap is active. Create one first: 2 in this menu." "当前没有活跃的 swap。请先用本菜单的 2 创建。"; return 1; fi
  if ! swap_target; then not_a_file; return 1; fi
  t "Swap file: $SWAP_FILE" "swap 文件：$SWAP_FILE"
  ask p "Priority 0-32767, higher is used first [Enter = system default]:" "优先级 0-32767，数值越大越优先使用 [回车 = 系统默认]："
  if [ -n "$p" ]; then
    if ! [[ "$p" =~ ^[0-9]{1,5}$ ]] || [ "$((10#$p))" -gt 32767 ]; then t "Not a priority (0-32767): $p" "不是有效优先级（0-32767）：$p"; return 1; fi
    p=$((10#$p))
  fi
  fstab_swap && fstab_pri "$p" || return 1
  # a priority only takes effect when the swap is switched on again
  if ! swapoff "$SWAP_FILE"; then
    t "Saved in /etc/fstab, but the swap could not be switched off now (not enough free memory?). It applies after a reboot." "已写入 /etc/fstab，但现在无法关闭 swap（可用内存不足？）。重启后生效。"; return 1
  fi
  if ! swap_on; then
    t "The swap did not come back on. Run: swapon $SWAP_FILE" "swap 没有重新启用，请执行：swapon $SWAP_FILE"; return 1
  fi
  show_swap
}

swap_delete() {
  local a
  if ! swap_active; then t "There is no swap right now." "当前没有 swap。"; return 0; fi
  if ! swap_target; then not_a_file; return 1; fi
  swapon --show
  ask a "Delete this swap? $SWAP_FILE and its line in /etc/fstab are removed. [Enter/y = delete, n = cancel]:" "确认删除这个 swap？将删除 $SWAP_FILE 以及 /etc/fstab 中对应的那一行。[回车/y = 删除，n = 取消]："
  if is_no "$a"; then return 0; fi
  # what is in swap has to fit back into RAM first
  if ! swapoff "$SWAP_FILE"; then
    t "Could not switch the swap off (not enough free memory?). Nothing was changed." "无法关闭 swap（可用内存不足？）。未做任何改动。"; return 1
  fi
  rm -f "$SWAP_FILE"
  fstab_pri drop || return 1
  t "Swap deleted." "swap 已删除。"
}

opt_swap() {
  local a
  while :; do
    echo
    echo "------------- toolww / swap -------------"
    t " 1) Show the swap status" " 1) 查看当前 swap 状态"
    t " 2) Change the swap size" " 2) 修改 swap 大小"
    t " 3) Set the swap priority" " 3) 设置 swap 优先级"
    t " 4) Delete the swap" " 4) 删除 swap"
    t " 5) Back to the main menu" " 5) 回到主菜单"
    ask a "Choose [1-5]:" "请选择 [1-5]："
    case "$a" in
      1) show_swap ;;
      2) swap_resize || failed ;;
      3) swap_priority || failed ;;
      4) swap_delete || failed ;;
      5) return 0 ;;
      '') ;;
      *) unknown "$a" ;;
    esac
  done
}

# ---------- 3: Node.js and Docker ----------
opt_install() {
  if step_go "Step 1/2: install Node.js (latest LTS)." "步骤 1/2：安装 Node.js（最新长期支持版）。"; then opt_node || failed; fi
  if step_go "Step 2/2: install Docker (latest stable)." "步骤 2/2：安装 Docker（最新稳定版）。"; then opt_docker || failed; fi
}

# ---------- 7: fail2ban quick commands ----------
f2b_log() {   # bans and unbans go to fail2ban's own log file; the journal only has the service starting and stopping
  if [ -r "$R/var/log/fail2ban.log" ]; then tail -n 30 "$R/var/log/fail2ban.log"; else journalctl -u fail2ban -n 30 --no-pager; fi
}

f2b_toggle() {
  local a i
  if [ "$(unit_state is-active fail2ban)" = active ]; then
    ask a "fail2ban is ON. Turn it off, now and at boot? Bans stop being enforced and SSH is no longer protected against brute force. [Enter/y = turn off, n = keep on]:" "fail2ban 当前已开启，是否关闭并取消开机自启？关闭后封禁不再生效，SSH 也不再有防爆破保护。[回车/y = 关闭，n = 保持开启]："
    if ! is_no "$a"; then systemctl disable --now fail2ban >/dev/null 2>&1 || return 1; fi
  else
    ask a "fail2ban is OFF. Turn it on, now and at every boot? [Enter/y = turn on, n = keep off]:" "fail2ban 当前已关闭，是否开启并设为开机自启？[回车/y = 开启，n = 保持关闭]："
    if ! is_no "$a"; then
      systemctl enable --now fail2ban >/dev/null 2>&1 || return 1
      for i in 1 2 3 4 5 6 7 8 9 10; do   # the server needs a moment before the status below can be read
        if fail2ban-client ping >/dev/null 2>&1; then break; fi
        sleep 1
      done
    fi
  fi
  show_f2b
}

f2b_unban() {
  local ip net
  ask ip "Address to unban [Enter = cancel]:" "要解封的地址 [回车 = 取消]："
  if [ -z "$ip" ]; then return 0; fi
  if ! net=$(norm_ip "$ip"); then t "Not a valid address: $ip" "不是有效地址：$ip"; return 1; fi
  t "Bans lifted for $net:" "为 $net 解除的封禁数："
  fail2ban-client unban "$net"
}

opt_f2b() {
  local a
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    ask a "fail2ban is not installed. Install it now? [Enter/y = install, n = cancel]:" "未安装 fail2ban，是否现在安装？[回车/y = 安装，n = 取消]："
    if is_no "$a"; then return 1; fi
    apt_get install -y fail2ban || return 1
  fi
  while :; do
    echo
    echo "----------- toolww / fail2ban -----------"
    t " 1) Show status and banned addresses" " 1) 查看状态和封禁中的地址"
    t " 2) Show the log (last 30 lines)" " 2) 查看日志（最近 30 行）"
    t " 3) Turn fail2ban on or off" " 3) 打开或关闭 fail2ban"
    t " 4) Unban an address" " 4) 解封地址"
    t " 5) Back to the main menu" " 5) 回到主菜单"
    ask a "Choose [1-5]:" "请选择 [1-5]："
    case "$a" in
      1) show_f2b ;;
      2) f2b_log ;;
      3) f2b_toggle || failed ;;
      4) f2b_unban || failed ;;
      5) return 0 ;;
      '') ;;
      *) unknown "$a" ;;
    esac
  done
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
  rm -f -- "$self" "$LANG_FILE" && t "Deleted. Download it again from the repository whenever you need it." "已删除。需要时可从仓库重新下载。"
  exit 0
}

main() {
  if [ "$EUID" -ne 0 ] && [ -z "${TOOLWW_TEST:-}" ]; then echo "Run as root: sudo bash $0"; exit 1; fi
  local a
  if [ "$(cat "$LANG_FILE" 2>/dev/null)" = zh ]; then L=zh; fi
  while :; do
    echo
    echo "---------------- toolww ----------------"
    t " 1) Update the system, install git vim nano unzip curl fail2ban" " 1) 更新系统并安装 git vim nano unzip curl fail2ban"
    t " 2) ufw / swap / SSH port" " 2) ufw / swap / SSH Port"
    t " 3) Install Node.js (latest LTS) / Docker (latest stable)" " 3) 安装 Node.js（最新长期支持版）/ Docker（最新稳定版）"
    t " 4) Show IP, ufw, fail2ban, timezone, swap, SSH port, Node.js/Docker versions" " 4) 查看 IP、ufw、fail2ban、时区、swap、SSH 端口、Node.js/Docker 版本"
    t " 5) ufw quick commands" " 5) ufw 快速命令"
    t " 6) swap quick commands" " 6) swap 快速命令"
    t " 7) fail2ban quick commands" " 7) fail2ban 快速命令"
    echo " 8) Switch script language: Chinese/English 切換脚本語言 中文/英文"
    t " 9) Quit" " 9) 退出脚本"
    t "10) Delete this script" "10) 删除脚本"
    ask a "Choose [1-10]:" "请选择 [1-10]："
    case "$a" in
      1) opt_update || failed ;;
      2) opt_base || failed ;;
      3) opt_install ;;
      4) opt_check ;;
      5) opt_ufw || failed ;;
      6) opt_swap ;;
      7) opt_f2b || failed ;;
      8)
        if [ "$L" = zh ]; then L=en; else L=zh; fi
        { echo "$L" >"$LANG_FILE"; } 2>/dev/null   # remembered for the next run
        ;;
      9) exit 0 ;;
      10) opt_remove ;;
      '') ;;
      *) unknown "$a" ;;
    esac
  done
}

main "$@"

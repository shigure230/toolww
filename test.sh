#!/usr/bin/env bash
# Runs toolww.sh against fake system commands and checks what it would have done.
# Usage: bash test.sh   (changes nothing on the machine, needs no root)
set -uo pipefail
cd "$(dirname "$0")"
T=$(mktemp -d) || exit 1   # an empty T would turn the rm below into rm -rf /root
trap 'rm -rf "$T"' EXIT
fails=0

setup() {
  rm -rf "$T/root" "$T/swapstate"; mkdir -p "$T/root/etc/ssh/sshd_config.d" "$T/root/root"
  printf 'Include /etc/ssh/sshd_config.d/*.conf\nPort 22\n' >"$T/root/etc/ssh/sshd_config"
  : >"$T/root/etc/fstab"; : >"$T/log"
  export T TOOLWW_TEST=1 TOOLWW_ROOT="$T/root" LOG="$T/log" SSH_BROKEN="" UFW_ACTIVE="" F2B_BROKEN="" F2B_ACTIVE=""
}

ufw() {
  echo "ufw $*" >>"$LOG"
  case "$*" in
    "show added") grep -E '^ufw allow' "$LOG" ;;
    "status numbered") printf '%s\n' "Status: active" "" "     To       Action    From" \
      "[ 1] 443/tcp  ALLOW IN  198.51.100.0/24  # toolww-cloudflare" "[ 2] 22/tcp   ALLOW IN  Anywhere  # toolww-ssh" ;;
    status*) if [ -n "${UFW_ACTIVE:-}" ]; then echo "Status: active"; else echo "Status: inactive"; fi ;;
  esac
  return 0
}
sshd() {   # -T reports every active Port line, the way the real one does
  if [ "$1" = -T ]; then
    cat "$TOOLWW_ROOT/etc/ssh/sshd_config" "$TOOLWW_ROOT"/etc/ssh/sshd_config.d/*.conf 2>/dev/null |
      awk 'tolower($1)=="port"{print "port " $2; n++} END{if(!n) print "port 22"}'
  fi
}
ss() {
  local a="$*"
  case "$a" in
    *"sport = :"*)   # SSH_BROKEN: sshd ignores the new config and stays on 22
      if [ -n "$SSH_BROKEN" ]; then [ "${a##*:}" = 22 ] && echo LISTEN
      else [ "${a##*:}" = "$(sshd -T | awk 'NR==1{print $2}')" ] && echo LISTEN; fi ;;
    *) echo "tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:*" ;;
  esac
  return 0
}
curl() {
  case "$*" in
    *ips-v4*) printf '198.51.%s.0/24\n' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 ;;
    *ips-v6*) printf '2001:db8:%s::/48\n' 1 2 3 4 5 6 7 ;;
  esac
}
systemctl() {   # nothing is active, except fail2ban when F2B_ACTIVE is set
  echo "systemctl $*" >>"$LOG"
  [ "$1" != is-enabled ] || echo enabled
  if [ "$1" = is-active ]; then [ "$2" = fail2ban ] && [ -n "${F2B_ACTIVE:-}" ] && echo active; return 1; fi
}
timedatectl() { echo "timedatectl $*" >>"$LOG"; [ "$1" = show ] && echo UTC; return 0; }
swapon() {   # $T/swapstate holds the name of the swap that is on
  echo "swapon $*" >>"$LOG"
  case "$*" in
    "--show=NAME,TYPE --noheadings") [ -e "$T/swapstate" ] && echo "$(cat "$T/swapstate") ${SWAP_TYPE:-file}" ;;
    --show*) [ -e "$T/swapstate" ] && echo "$(cat "$T/swapstate") ${SWAP_TYPE:-file} 10M 0B -2" ;;
    *) echo "${@: -1}" >"$T/swapstate" ;;
  esac
  return 0
}
swapoff() { echo "swapoff $*" >>"$LOG"; rm -f "$T/swapstate"; }
ip() { case "$*" in *-4*) echo "2: eth0 inet 198.51.100.7/24 brd 198.51.100.255 scope global eth0"; echo "3: docker0 inet 172.17.0.1/16 scope global docker0"; echo "4: wg0 inet 100.100.1.2/32 scope global wg0" ;; *-6*) echo "2: eth0 inet6 2001:db8::7/64 scope global" ;; esac; }
mkswap() { :; }
fail2ban-client() {
  echo "fail2ban-client $*" >>"$LOG"
  [ -z "${F2B_BROKEN:-}" ] || return 1
  printf '%s\n' "Status for the jail: sshd" "|- Filter" "|  |- Currently failed:	0" '`- Actions' "   |- Currently banned:	1" '   `- Banned IP list:	192.0.2.9'
}
apt-get() { echo "apt-get $*" >>"$LOG"; }
sleep() { :; }
node() { echo v24.0.0; }
npm() { echo 11.0.0; }
docker() { case "$1" in --version) echo "Docker version 29.0.0" ;; compose) echo "Docker Compose version v5.0.0" ;; esac; }
python3 -c '' 2>/dev/null || python3() { python "$@"; }   # Windows Git Bash has no python3
export -f ufw sshd ss curl systemctl timedatectl swapon swapoff ip mkswap fail2ban-client apt-get sleep node npm docker
declare -F python3 >/dev/null && export -f python3

run()  { printf '%s\n' "$@" | bash ./toolww.sh >"$T/out" 2>&1; }
want() { if ! grep -qE -- "$1" "$2"; then echo "FAIL: expected /$1/ in ${2##*/}"; fails=$((fails + 1)); fi; }
deny() { if grep -qE -- "$1" "$2"; then echo "FAIL: unexpected /$1/ in ${2##*/}"; fails=$((fails + 1)); fi; }

# 1: Chinese (remembered from an earlier run), option 2 with every default, one whitelisted address, random SSH port, then status
setup; echo zh >"$TOOLWW_ROOT/root/.toolww-lang"
run 2 "" "" "" "" 0.01 "" 203.0.113.5 y "" "" "" "" "" "" "" 8 4 9
want '^ufw default deny incoming$' "$LOG"
want '^ufw default allow outgoing$' "$LOG"
[ "$(grep -c 'to any port 443 comment toolww-cloudflare' "$LOG")" = 22 ] || { echo "FAIL: expected 22 Cloudflare rules"; fails=$((fails + 1)); }
deny '123/udp' "$LOG"   # the NTP step is gone
want '^timedatectl set-timezone -- UTC$' "$LOG"   # Enter = UTC
want '^ 2) Asia/Tokyo  ' "$T/out"               # the numbered list is shown
want '^/swapfile none swap sw 0 0$' "$TOOLWW_ROOT/etc/fstab"
want '^ufw allow from 203\.0\.113\.5 comment toolww-whitelist$' "$LOG"
port=$(awk '{print $2}' "$TOOLWW_ROOT/etc/ssh/sshd_config.d/00-toolww.conf")
[ "$port" -ge 49152 ] && [ "$port" -le 65530 ] || { echo "FAIL: random port out of range: $port"; fails=$((fails + 1)); }
want "^ufw allow $port/tcp comment toolww-ssh$" "$LOG"
J="$TOOLWW_ROOT/etc/fail2ban/jail.d/toolww.local"
want "^port = $port\$" "$J"                 # fail2ban guards the port SSH moved to
want '^maxretry = 5$' "$J"; want '^findtime = 1h$' "$J"; want '^bantime = 24h$' "$J"
want '^ignoreip = 127\.0\.0\.1/8 ::1 203\.0\.113\.5$' "$J"   # the whitelisted address is never banned
want '^systemctl restart fail2ban$' "$LOG"
want '^#toolww# Port 22$' "$TOOLWW_ROOT/etc/ssh/sshd_config"
want '^ufw delete allow 22/tcp$' "$LOG"
want '^ufw --force enable$' "$LOG"
want '^systemctl enable ufw$' "$LOG"
want '随机端口' "$T/out"
want '^== Firewall ==$' "$T/out"   # option 8 switched to English before the status page
want '^en$' "$TOOLWW_ROOT/root/.toolww-lang"   # and the choice is remembered
want '^Public IPv4: 198\.51\.100\.7$' "$T/out"
want '^Public IPv6: 2001:db8::7$' "$T/out"
want '^Private IPv4: 100\.100\.1\.2 172\.17\.0\.1$' "$T/out"   # Docker bridge and carrier-NAT range
want '^Private IPv6: -$' "$T/out"
want '^== fail2ban ==$' "$T/out"
want '^Running: no$' "$T/out"                 # the fake systemctl has no word for is-active
want '^Starts at boot: enabled$' "$T/out"
want '^SSH brute-force protection: on$' "$T/out"
want '^  bantime = 24h$' "$T/out"
want '^  Banned IP list:.192\.0\.2\.9$' "$T/out"
deny 'Currently failed' "$T/out"
want '^node v24\.0\.0$' "$T/out"
want '^npm 11\.0\.0$' "$T/out"
want '^Docker Compose version v5\.0\.0$' "$T/out"
# the SSH rule must be in place before sshd restarts, and before the firewall goes up
[ "$(grep -n "allow $port/tcp" "$LOG" | cut -d: -f1)" -lt "$(grep -n 'systemctl restart' "$LOG" | head -1 | cut -d: -f1)" ] || { echo "FAIL: SSH rule added after restart"; fails=$((fails + 1)); }

# 2: English, refuse to close SSH when nothing is whitelisted, bad inputs are asked again, ufw left off
setup
run 2 "" "" 2 n "" "999.1.1.1" "203.0.113.5/0" "" "" n abc 70000 2222 n "" n 9
[ ! -e "$TOOLWW_ROOT/etc/fail2ban/jail.d/toolww.local" ] || { echo "FAIL: fail2ban was set up after n"; fails=$((fails + 1)); }
want '^timedatectl set-timezone -- Asia/Tokyo$' "$LOG"   # picked by number
want '^ufw allow 2222/tcp comment toolww-ssh$' "$LOG"
deny 'ufw delete allow 2222' "$LOG"
deny 'ufw allow from' "$LOG"
deny 'force enable' "$LOG"
deny 'swapfile' "$TOOLWW_ROOT/etc/fstab"
want 'Not a valid address: 999.1.1.1' "$T/out"
want 'Not a valid address: 203.0.113.5/0' "$T/out"   # /0 would whitelist the whole internet
want 'would lock you out' "$T/out"

# 3: sshd never comes up on the new port -> config restored, old port stays open
setup; export SSH_BROKEN=1
run 2 "" "" 99 n n "" "" 2222 "" "" n 9
want '^port = 22$' "$TOOLWW_ROOT/etc/fail2ban/jail.d/toolww.local"   # the move failed, so the old port is the one to guard
want 'Not in the list: 99' "$T/out"
deny 'set-timezone' "$LOG"
want '^Port 22$' "$TOOLWW_ROOT/etc/ssh/sshd_config"
[ ! -e "$TOOLWW_ROOT/etc/ssh/sshd_config.d/00-toolww.conf" ] || { echo "FAIL: drop-in left behind"; fails=$((fails + 1)); }
want '^ufw allow 22/tcp comment toolww-ssh$' "$LOG"
want '^ufw delete allow 2222/tcp$' "$LOG"
deny '^ufw delete allow 22/tcp$' "$LOG"
want 'Everything was put back' "$T/out"

# 4: a range is stored the way ufw reads it; fstab without a final newline is not corrupted; whitelist-only SSH
setup; printf 'UUID=x / ext4 defaults 0 1' >"$TOOLWW_ROOT/etc/fstab"
run 2 "" "" Europe/Rome "" 0.01 "" 203.0.113.77/24 "" "" "" "" 22 n y "" "" 9
want '^timedatectl set-timezone -- Europe/Rome$' "$LOG"   # a name still works
want '^ufw allow from 203\.0\.113\.0/24 comment toolww-whitelist$' "$LOG"
want '^UUID=x / ext4 defaults 0 1$' "$TOOLWW_ROOT/etc/fstab"
want '^/swapfile none swap sw 0 0$' "$TOOLWW_ROOT/etc/fstab"
want '^ufw delete allow 22/tcp$' "$LOG"
want '^ufw delete limit 22/tcp$' "$LOG"
want 'whitelisted addresses only' "$T/out"
want '^ufw --force enable$' "$LOG"

# 5: the config says 2222 but nothing listens there -> the firewall must stay off
setup; export SSH_BROKEN=1; echo "Port 2222" >"$TOOLWW_ROOT/etc/ssh/sshd_config"
run 2 "" "" "" n n "" n 2222 "" "" 9
want 'ufw was NOT enabled' "$T/out"
deny 'force enable' "$LOG"

# 6: second run with Enter all the way: the port this tool chose and whitelist-only SSH must both survive
setup; export UFW_ACTIVE=1
echo "Port 50000" >"$TOOLWW_ROOT/etc/ssh/sshd_config.d/00-toolww.conf"; echo "#toolww# Port 22" >"$TOOLWW_ROOT/etc/ssh/sshd_config"
echo "ufw allow from 203.0.113.5 comment toolww-whitelist" >"$LOG"
run 2 "" "" "" n "" "" "" "" "" "" "" "" 9
want '^Port 50000$' "$TOOLWW_ROOT/etc/ssh/sshd_config.d/00-toolww.conf"
deny 'systemctl restart ssh' "$LOG"   # sshd is left alone; fail2ban is restarted, and that is fine
deny '^ufw allow [0-9]+/tcp' "$LOG"
want 'whitelisted addresses only' "$T/out"
want '^ufw --force enable$' "$LOG"

# 7: Node.js and Docker already installed -> versions shown, Enter keeps them, y purges Node.js and installs it again
setup; mkdir -p "$TOOLWW_ROOT/usr/lib/node_modules/pm2"
run 3 "" "" "" "" 9            # both steps started, Enter at both "uninstall and reinstall?" questions
want 'Already installed' "$T/out"
deny 'purge|install -y nodejs|docker-ce' "$LOG"
[ -d "$TOOLWW_ROOT/usr/lib/node_modules/pm2" ] || { echo "FAIL: Enter must not delete the global npm packages"; fails=$((fails + 1)); }
run 3 "" y n 9                 # Node.js: y, Docker step skipped
[ "$(grep -n 'purge -y nodejs' "$LOG" | cut -d: -f1)" -lt "$(grep -n 'install -y nodejs' "$LOG" | cut -d: -f1)" ] || { echo "FAIL: nodejs must be purged before it is installed again"; fails=$((fails + 1)); }
[ "$(grep -c 'install -y nodejs' "$LOG")" = 1 ] || { echo "FAIL: nodejs should be installed exactly once (only after y)"; fails=$((fails + 1)); }
[ ! -e "$TOOLWW_ROOT/usr/lib/node_modules" ] || { echo "FAIL: the global npm packages should be gone after y"; fails=$((fails + 1)); }
deny 'docker-ce' "$LOG"
want '^npm 11\.0\.0$' "$T/out"

# 8: option 10 deletes the script file it was started from, and only after the question
cp toolww.sh "$T/copy.sh"
echo zh >"$TOOLWW_ROOT/root/.toolww-lang"
printf '%s\n' 8 10 n 10 "" | bash "$T/copy.sh" >"$T/out" 2>&1
[ ! -e "$T/copy.sh" ] || { echo "FAIL: option 10 did not delete the script"; fails=$((fails + 1)); }
[ -e toolww.sh ] || { echo "FAIL: the real script is gone"; fails=$((fails + 1)); }
[ ! -e "$TOOLWW_ROOT/root/.toolww-lang" ] || { echo "FAIL: the language file was left behind"; fails=$((fails + 1)); }
# prompts are not printed without a terminal, so count the menu: shown twice means the first answer (n) cancelled
[ "$(grep -c '^10) Delete this script$' "$T/out")" = 2 ] || { echo "FAIL: n should cancel the first delete"; fails=$((fails + 1)); }

# 9: ufw quick commands
setup; export UFW_ACTIVE=1
run 5 1 \
  2 1 y \
  2 2 "" \
  2 7 \
  3 203.0.113.9 1 8000-8100 \
  3 203.0.113.77/24 "" "" \
  4 8080 "" "" \
  4 9000-9001 y 203.0.113.9 \
  4 53 2 "" \
  3 203.0.113.9 3 \
  3 not-an-ip \
  5 "" \
  7 9
want '^ufw --force delete 1$' "$LOG"
deny '^ufw --force delete 2$' "$LOG"          # Enter keeps the rule
want 'lock you out' "$T/out"                  # rule 2 is the SSH rule
want 'There is no rule 7' "$T/out"
want '^ufw allow proto tcp from 203\.0\.113\.9 to any port 8000:8100 comment toolww-quick$' "$LOG"
want '^ufw allow from 203\.0\.113\.0/24 to any comment toolww-whitelist$' "$LOG"   # all ports, all protocols = whitelist
want '^ufw allow 8080 comment toolww-quick$' "$LOG"
want '^ufw allow proto tcp from 203\.0\.113\.9 to any port 9000:9001 comment toolww-quick$' "$LOG"   # a range needs a protocol:
want '^ufw allow proto udp from 203\.0\.113\.9 to any port 9000:9001 comment toolww-quick$' "$LOG"   # one rule each
want '^ufw allow 53/udp comment toolww-quick$' "$LOG"
want 'before.rules' "$T/out"                  # icmp: explained, no rule
deny 'icmp' "$LOG"
want 'Not a valid address: not-an-ip' "$T/out"
[ "$(grep -c '^ufw allow' "$LOG")" = 6 ] || { echo "FAIL: expected exactly 6 allow rules"; fails=$((fails + 1)); }
want '^ufw disable$' "$LOG"                   # it was on, Enter turns it off

# 9b: turning ufw on is refused until SSH is allowed
setup
run 5 5 "" 4 22 1 "" 5 "" 5 n 7 9
want 'ufw was NOT enabled' "$T/out"
want '^ufw allow 22/tcp comment toolww-quick$' "$LOG"
[ "$(grep -c '^ufw --force enable$' "$LOG")" = 1 ] || { echo "FAIL: ufw should be enabled exactly once (after the SSH rule)"; fails=$((fails + 1)); }
deny '^ufw disable$' "$LOG"

# 9c: allow everything: the rule first, then ufw on; with ufw on already only the rule is added
setup
run 5 6 n 6 "" 7 9
[ "$(grep -c '^ufw allow from any to any comment toolww-allow-all$' "$LOG")" = 1 ] || { echo "FAIL: the allow-all rule should be added once (n cancels)"; fails=$((fails + 1)); }
[ "$(grep -n 'toolww-allow-all' "$LOG" | head -n 1 | cut -d: -f1)" -lt "$(grep -n '^ufw --force enable' "$LOG" | cut -d: -f1)" ] || { echo "FAIL: the allow-all rule must come before enabling"; fails=$((fails + 1)); }
want 'Everything is allowed in now' "$T/out"
setup; export UFW_ACTIVE=1
run 5 6 "" 7 9
want '^ufw allow from any to any comment toolww-allow-all$' "$LOG"
deny 'force enable' "$LOG"

# 10: swap quick commands: create, set a priority, back to default, then resize
setup
run 6 1 4 2 0.01 3 100 3 40000 3 "" 5 9
want '^Active: no$' "$T/out"
want 'There is no swap right now' "$T/out"   # delete with nothing to delete
want '^swapon -p 100 ' "$LOG"
want 'Not a priority' "$T/out"
[ "$(grep -c '^swapoff ' "$LOG")" = 2 ] || { echo "FAIL: expected swapoff twice (one per priority change)"; fails=$((fails + 1)); }
want '^/swapfile none swap sw 0 0$' "$TOOLWW_ROOT/etc/fstab"
[ "$(grep -c swapfile "$TOOLWW_ROOT/etc/fstab")" = 1 ] || { echo "FAIL: fstab should hold one swap line"; fails=$((fails + 1)); }
[ "$(stat -c %s "$TOOLWW_ROOT/swapfile")" = $((10 * 1048576)) ] || { echo "FAIL: swap file should be 10 MB"; fails=$((fails + 1)); }
: >"$LOG"
run 6 3 7 2 0.02 5 9      # priority 7, then resize: the new file must come up with that priority
want '^/swapfile none swap sw,pri=7 0 0$' "$TOOLWW_ROOT/etc/fstab"
[ "$(stat -c %s "$TOOLWW_ROOT/swapfile")" = $((20 * 1048576)) ] || { echo "FAIL: swap file should be 20 MB after the resize"; fails=$((fails + 1)); }
[ "$(grep -c '^swapon -p 7 ' "$LOG")" = 2 ] || { echo "FAIL: priority 7 should be used for both activations"; fails=$((fails + 1)); }

# 10b: a swap file the provider made under another name is resized and re-prioritized in place
setup; echo "/swapfile8 swap swap defaults 0 0" >"$TOOLWW_ROOT/etc/fstab"
head -c 5242880 /dev/zero >"$TOOLWW_ROOT/swapfile8"; echo "$TOOLWW_ROOT/swapfile8" >"$T/swapstate"
run 6 2 0.01 3 5 5 9
[ "$(stat -c %s "$TOOLWW_ROOT/swapfile8")" = $((10 * 1048576)) ] || { echo "FAIL: /swapfile8 should be 10 MB"; fails=$((fails + 1)); }
[ ! -e "$TOOLWW_ROOT/swapfile" ] || { echo "FAIL: a second swap file was created"; fails=$((fails + 1)); }
want '^/swapfile8 swap swap defaults,pri=5 0 0$' "$TOOLWW_ROOT/etc/fstab"   # the line's other fields are kept
[ "$(grep -c swap "$TOOLWW_ROOT/etc/fstab")" = 1 ] || { echo "FAIL: fstab should still hold one swap line"; fails=$((fails + 1)); }
want "^swapon -p 5 $TOOLWW_ROOT/swapfile8\$" "$LOG"
echo "UUID=x / ext4 defaults 0 1" >>"$TOOLWW_ROOT/etc/fstab"; : >"$LOG"
run 6 4 n 5 9             # delete, cancelled
[ -e "$TOOLWW_ROOT/swapfile8" ] || { echo "FAIL: n must not delete the swap file"; fails=$((fails + 1)); }
deny '^swapoff' "$LOG"
run 6 4 "" 4 5 9          # delete, confirmed with Enter; asking again finds nothing
[ ! -e "$TOOLWW_ROOT/swapfile8" ] || { echo "FAIL: the swap file should be gone"; fails=$((fails + 1)); }
deny 'swap' "$TOOLWW_ROOT/etc/fstab"
want '^UUID=x / ext4 defaults 0 1$' "$TOOLWW_ROOT/etc/fstab"   # the other lines are untouched
want 'There is no swap right now' "$T/out"

# 10c: a swap partition is left alone
setup; echo /dev/vda2 >"$T/swapstate"; export SWAP_TYPE=partition
run 6 2 3 4 5 9
[ "$(grep -c 'left alone' "$T/out")" = 3 ] || { echo "FAIL: resize, priority and delete should all refuse a partition"; fails=$((fails + 1)); }
deny '^swapoff' "$LOG"
deny 'mkswap' "$LOG"
export SWAP_TYPE=

# 10d: a server that relies on its provider's firewall: every ufw step skipped, only the SSH port moves
setup
run 2 n n n n "" n 2222 n 9
want '^Port 2222$' "$TOOLWW_ROOT/etc/ssh/sshd_config.d/00-toolww.conf"
deny '^ufw (allow|default|delete|--force)' "$LOG"   # the firewall was never touched
deny 'set-timezone' "$LOG"
deny 'swapfile' "$TOOLWW_ROOT/etc/fstab"
want "allow port 2222 there" "$T/out"
deny 'whole internet' "$T/out"                       # no firewall question either

# 10e: SSH step skipped, ufw switched on: the SSH rule is added first, so the session survives
setup
run 2 "" n n n n "" "" 9
want '^ufw allow 22/tcp comment toolww-ssh$' "$LOG"
want '^ufw --force enable$' "$LOG"
[ "$(grep -n '^ufw allow 22/tcp' "$LOG" | cut -d: -f1)" -lt "$(grep -n '^ufw --force enable' "$LOG" | cut -d: -f1)" ] || { echo "FAIL: the SSH rule must come before enabling"; fails=$((fails + 1)); }
deny 'set-timezone' "$LOG"

# 10f: fail2ban: an earlier setup is removed on n; settings that do not start are taken out again; option 1 installs it
setup; mkdir -p "$TOOLWW_ROOT/etc/fail2ban/jail.d"; echo x >"$TOOLWW_ROOT/etc/fail2ban/jail.d/toolww.local"
run 2 n n n n "" n 22 n 9
want 'settings of this tool were removed' "$T/out"
[ ! -e "$TOOLWW_ROOT/etc/fail2ban/jail.d/toolww.local" ] || { echo "FAIL: the fail2ban settings should be gone after n"; fails=$((fails + 1)); }
setup; export F2B_BROKEN=1
run 2 n n n n "" "" 22 n 1 9
want 'did not start' "$T/out"
want 'did NOT finish' "$T/out"
[ ! -e "$TOOLWW_ROOT/etc/fail2ban/jail.d/toolww.local" ] || { echo "FAIL: broken fail2ban settings were left behind"; fails=$((fails + 1)); }
want 'install git vim nano unzip curl fail2ban$' "$LOG"
want '^systemctl enable --now fail2ban$' "$LOG"
run 4 9
want '^SSH brute-force protection: off$' "$T/out"   # the jail does not answer

# 10g: fail2ban quick commands: status, log, on, unban; then off
setup; mkdir -p "$TOOLWW_ROOT/var/log"; echo "2026-12-30 NOTICE [sshd] Ban 192.0.2.9" >"$TOOLWW_ROOT/var/log/fail2ban.log"
run 7 1 2 3 "" 4 192.0.2.9 4 nonsense 5 9
want '^  Banned IP list:.192\.0\.2\.9$' "$T/out"
want 'NOTICE \[sshd\] Ban 192\.0\.2\.9' "$T/out"
want '^systemctl enable --now fail2ban$' "$LOG"       # it was off, Enter turns it on
deny 'disable --now' "$LOG"
want '^fail2ban-client unban 192\.0\.2\.9$' "$LOG"
want 'Not a valid address: nonsense' "$T/out"
export F2B_ACTIVE=1; : >"$LOG"
run 7 3 n 3 "" 5 9
[ "$(grep -c '^systemctl disable --now fail2ban$' "$LOG")" = 1 ] || { echo "FAIL: fail2ban should be switched off once (n keeps it on)"; fails=$((fails + 1)); }
export F2B_ACTIVE=

# 11: ufw missing -> asked before installing; n leaves everything alone
setup
( unset -f ufw; PATH=/nonexistent:$PATH; hash -r; command -v ufw >/dev/null 2>&1 ) && skip_ufw=1 || skip_ufw=
if [ -z "$skip_ufw" ]; then
  ( unset -f ufw; run 5 n 2 "" n n n "" n n "" n 4 n 9 )   # 5, then option 2 (steps 1, 4 and 6 each ask), then 4: always n
  deny 'install -y ufw' "$LOG"
  want '^ufw is not installed$' "$T/out"   # the status page asked too, and n was respected
  want 'did NOT finish' "$T/out"
  ( unset -f ufw; run 5 "" 9 )
  want 'apt-get .*install -y ufw' "$LOG"
fi

if [ "$fails" = 0 ]; then echo "all checks passed"; else echo "$fails check(s) failed"; cat "$T/out"; exit 1; fi

# toolww

English | [简体中文](README.zh-CN.md)

Personal first-run setup script for a VPS, for Ubuntu 26 amd64.

## Run

As root (`sudo -i` first if you log in as another user):

```bash
curl -fsSL https://raw.githubusercontent.com/shigure230/toolww/main/toolww.sh -o /root/toolww.sh && bash /root/toolww.sh
```

Next time:

```bash
bash ~/toolww.sh
```

The script opens straight on the main menu, in English. Option 8 switches to 简体中文 and back, and the choice is remembered for the next run. Nothing changes until you pick an option. Every question shows its default in brackets, and pressing Enter takes that default.

## Menu

![The toolww main menu in English](docs/menu-en.png)

| Key | What it does |
|---|---|
| 1 | Update the system and install common tools |
| 2 | Firewall, timezone, swap, whitelist, SSH port |
| 3 | Install Node.js (latest LTS) and Docker Engine (latest stable) |
| 4 | Show IP, ufw, fail2ban, timezone, swap, SSH port, Node.js and Docker versions |
| 5 | ufw quick commands |
| 6 | swap quick commands |
| 7 | fail2ban quick commands |
| 8 | Switch between English and 简体中文 |
| 9 | Quit |
| 10 | Delete this script |

## 1. Update the system

1. `apt-get update`
2. `apt-get upgrade`. Config files you have changed are kept, so the upgrade never stops to ask.
3. Installs `git vim nano unzip curl fail2ban`, and makes sure fail2ban is running and starts at every boot.

On Ubuntu, installing `fail2ban` already switches on its stock SSH protection: port 22, 5 failures within 10 minutes, 10 minute ban. Step 5 of option 2 replaces those values and follows the SSH port.

If another apt process holds the package lock, which is common in the first minutes after a new server boots, the script waits up to 10 minutes for it instead of failing.

## 2. ufw / swap / SSH port

Six steps, in this order. Each step is announced first and starts only after Enter or `y`; `n` skips it and moves on to the next one. A step that fails does not stop the ones after it. ufw is only switched on in the last step.

A server that relies on its provider's firewall can skip steps 1, 4 and 6 and still use the timezone, swap and SSH port steps: nothing touches ufw then.

### 2.1 Base firewall rules

- If `ufw` is not installed, says so and asks whether to install it (Enter or `y` installs, `n` skips this step).
- Default policy: deny incoming, allow all outgoing.
- Downloads Cloudflare's current IPv4 and IPv6 ranges from `cloudflare.com/ips-v4` and `ips-v6` and allows `443/tcp` from each of them. If the download fails, or any line is not a range or is implausibly wide, the 443 rules are left untouched.

### 2.2 Timezone

Shows a numbered list of 20 common timezones with their current UTC offset, and the timezone the server uses now. Type a number to pick one. Enter picks 1, which is UTC. A timezone that is not in the list can be typed by name, such as `Europe/Rome`. A number outside the list or an unknown name changes nothing.

The list: UTC, Asia/Tokyo, Asia/Shanghai, Asia/Hong_Kong, Asia/Taipei, Asia/Singapore, Asia/Seoul, Asia/Kolkata, Asia/Dubai, Europe/London, Europe/Berlin, Europe/Paris, Europe/Moscow, America/New_York, America/Chicago, America/Denver, America/Los_Angeles, America/Sao_Paulo, Australia/Sydney, Pacific/Auckland.

### 2.3 Swap

- If swap is already active it is shown and nothing changes.
- Otherwise asks for the size in GB (Enter = 4, 1 GB = 1024 MB, decimals allowed).
- Creates `/swapfile` with permissions `600`, turns it on, and adds it to `/etc/fstab` so it comes back after a reboot.
- Priority and `vm.swappiness` are left at the system defaults. Option 6 changes the size or the priority later.
- Refuses when the size would leave less than 1 GB of disk free, or when `/swapfile` already exists.

### 2.4 Whitelist

Asks for an IPv4 or IPv6 address (a CIDR range works too). After you type one, Enter or `y` adds a rule that lets that address reach every port (`n` discards it), and the question comes back for the next address. Enter or `n` ends the list. The address is shown the way the firewall will store it (`203.0.113.77/24` becomes `203.0.113.0/24`) before you confirm. A `/0` range, which would mean the whole internet, is refused.

### 2.5 SSH port

The step opens with one question: protect SSH against brute force with fail2ban? Enter or `y` = yes, `n` = no. With yes, once the port questions below are done, the script:

- installs `fail2ban` if it is missing,
- writes `/etc/fail2ban/jail.d/toolww.local`: 5 failed logins within 1 hour ban the address for 24 hours, on the port SSH ended up on,
- lists the whitelisted addresses from step 4 as never to be banned, so a few mistyped passwords cannot lock you out for a day,
- restarts fail2ban and checks that the SSH jail is running. If it is not, the file is removed again.

When this is already set up from an earlier run, the question is whether to keep it: Enter keeps it and updates the port, `n` removes the file. To lift a ban by hand: `fail2ban-client set sshd unbanip ADDRESS`. To see who is banned: `fail2ban-client status sshd`.

Then the port:

1. Asks for the new port.
   - Enter: picks a random free port between 49152 and 65530 and tells you which.
   - A number: used if it is between 1 and 65535 and nothing is listening on it; otherwise the question is asked again.
   - The current port: keeps it.
   - When this script has already moved the port on an earlier run, Enter keeps it instead, and `r` picks a new random one.
2. Asks whether the port stays open to the whole internet. Enter or `y` = open to everyone. `n` = only whitelisted addresses can connect. `n` is refused when the whitelist is empty, and otherwise shows your current address and the whitelist and asks you to confirm with `y`. When SSH is already whitelist-only from an earlier run, the question is whether to keep it that way, and Enter keeps it.
3. Adds the firewall rule for the new port first, then writes `/etc/ssh/sshd_config.d/00-toolww.conf`, comments out other `Port` lines (marked `#toolww#`), and restarts SSH.
4. Checks that SSH is really listening on the new port. If not, the old configuration is restored and the old port stays open.
5. Removes the `allow` and `limit` rules for the old port. With "whitelist only", the same rules for the new port are removed too.

When ufw is not in use on the server (not installed, or switched off with no rules in it), question 2 is not asked and no firewall rule is touched: only the port moves. Allow the new port in your provider's firewall yourself.

Your current session keeps working. Leave it open and test a new connection with the new port before you close it.

### 2.6 Enable ufw

Before asking, the script checks that SSH is really listening on its configured port and that a rule (or a whitelist entry) allows reaching it, and refuses to enable ufw otherwise. One case is handled for you: when ufw is off and no rule allows the SSH port yet, for example because step 5 was skipped, a rule that keeps SSH open to everyone, as it is now, is added when you confirm.

It then lists the rules that this script did not create, because they stay in force, and the ports that are listening on public addresses right now, so you can see what is about to become unreachable. Finally it asks whether to enable ufw (Enter or `y` = yes). Enabling also makes it start at every boot.

## 3. Node.js and Docker

Two steps. Each one is announced first and starts only after Enter or `y`; `n` skips it.

### 3.1 Node.js

If Node.js is already installed, its versions are shown and the script asks whether to uninstall it completely and install again. Enter or `n` leaves it alone. With `y`, the `nodejs` package is purged and `/usr/lib/node_modules`, which holds the global npm packages, is deleted before the fresh installation.

Downloads NodeSource's `setup_lts.x` script completely, runs it to add the repository, and installs the `nodejs` package, which is the current LTS release and includes `npm`. At the end it prints `node -v` and `npm -v`.

### 3.2 Docker

If Docker is already installed, its versions are shown and the script asks whether to uninstall it completely and install again. Enter or `n` leaves it alone. With `y`, the Docker packages are purged first. Containers stop while this runs; the images, containers and volumes in `/var/lib/docker` are kept. Otherwise it follows the [official steps for Ubuntu](https://docs.docker.com/engine/install/ubuntu/), which install the latest stable release (Docker Engine has no LTS line):

1. If conflicting packages are installed (`docker.io`, `docker-compose`, `podman-docker`, `containerd`, `runc`, ...), lists them and asks first (Enter or `y` removes them, `n` cancels the installation).
2. Adds Docker's GPG key to `/etc/apt/keyrings/docker.asc` and the repository to `/etc/apt/sources.list.d/docker.sources`.
3. Installs `docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin`. If apt cannot read the new repository, the repository file is removed again so that apt keeps working.
4. Prints the Docker and Docker Compose versions.

Compose is installed as a plugin, so the command is `docker compose` with a space, not `docker-compose`.

## 4. Show the current state

Changes nothing, with one exception: if `ufw` is not installed, it says so and asks whether to install it (`n` skips). Prints, in this order:

- IP: the IPv4 and IPv6 addresses on the server's own network interfaces, public ones first, then private ones (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `100.64.0.0/10`, `169.254.0.0/16`, `fc00::/7`). Docker's bridge address, such as `172.17.0.1`, is listed as private. No outside service is contacted, so a server behind NAT shows no public address.
- Firewall: active or inactive, default policies, whether it starts at boot, and the rules with their numbers
- fail2ban: installed or not, running or not, whether it starts at boot, and whether the SSH brute-force protection is on. When it is on: the values set in step 5 of option 2 (port, retries, time window, ban time, addresses never banned), how many addresses are banned right now, and which
- Timezone
- Swap: active or not, size, used, priority, whether it is in `/etc/fstab`, and `vm.swappiness`
- SSH port
- Node.js and npm versions, Docker and Docker Compose versions, or "not installed"

## 5. ufw quick commands

A submenu. After each command you are back in this submenu. If `ufw` is not installed, the script says so and asks whether to install it.

1. **Show ufw status and list all rules.** Active or inactive, default policies, whether it starts at boot, then every rule with its number. While ufw is off its rules have no numbers, so the saved rules are listed instead.
2. **Delete a rule by number.** Shows the list, asks for a number, prints that rule, and deletes it only after `y` (Enter or `n` keeps it). If the rule looks like the one that lets you reach SSH, a warning is printed first.
3. **Allow an address.** Type an IPv4 or IPv6 address or range; the script says which it is. Then:
   - Protocol: Enter or `y` = all, `1` = tcp, `2` = udp, `3` = icmp.
   - Ports: Enter or `y` = all, or one port such as `8080`, or a range such as `8000-8100`.

   All protocols and all ports for an address is the same as a whitelist entry from option 2, and is stored as one.
4. **Allow a port.** Type a port or a range, then the protocol (Enter = all, `1` = tcp, `2` = udp, `3` = icmp), then a source address (Enter = everyone, IPv4 and IPv6).
5. **Turn ufw on or off.** Detects the current state and asks to switch it; Enter or `y` confirms. Turning it on runs the same SSH check as option 2 and is refused when it would cut SSH off. The status is shown afterwards.
6. **Allow all incoming traffic and turn ufw on.** Asks first (Enter or `y` = yes, `n` = cancel). Adds one rule that lets every address, IPv4 and IPv6, reach every port over every protocol (comment `toolww-allow-all`), then switches ufw on if it is off. If ufw is already on, only the rule is added. The other rules stay but no longer keep anyone out, so use this only where something else filters the traffic, such as your provider's firewall. To filter again, delete that rule with command 2.
7. Back to the main menu.

Two things ufw itself decides:

- A port range needs a protocol. With "all" and a range, the script adds one rule for tcp and one for udp.
- ufw rules cannot name ICMP. Ping is already accepted from everyone by ufw's built-in rules in `/etc/ufw/before.rules`, so choosing `3` explains this and adds nothing.

## 6. swap quick commands

A submenu. After each command you are back in this submenu. These commands work on the active swap file, whatever its path: `/swapfile` made by option 2, or one your provider created, such as `/swapfile8`. A swap partition, zram, or more than one active swap is left alone, because those cannot simply be deleted and recreated.

1. **Show the swap status.** Active or not, size, used, priority, the `/etc/fstab` entry and `vm.swappiness`.
2. **Change the swap size.** Asks for the new size in GB (Enter = 4), switches the current swap off, replaces the file at the same path and switches it on again with the same priority. Creates `/swapfile` if there is no swap. Switching off needs enough free memory to take back what is in swap; if that fails, nothing is changed.
3. **Set the swap priority.** A number from 0 to 32767, higher is used first; Enter goes back to the system default. The value is written to the swap file's line in `/etc/fstab`, keeping the other options on that line, and applied at once by switching the swap off and on.
4. **Delete the swap.** If a swap is found, it is shown and the script asks to confirm (Enter or `y` deletes, `n` cancels). The swap is switched off, the file is removed, and its line is taken out of `/etc/fstab`. If there is none, the script says so.
5. Back to the main menu.

## 7. fail2ban quick commands

A submenu. After each command you are back in this submenu. If `fail2ban` is not installed, the script says so and asks whether to install it.

1. **Show status and banned addresses.** Running or not, whether it starts at boot, whether the SSH brute-force protection is on and with which values, how many addresses are banned right now, and which.
2. **Show the log.** The last 30 lines of `/var/log/fail2ban.log`, where every ban and unban is recorded. If that file is not there, the last 30 lines of the service's journal.
3. **Turn fail2ban on or off.** Detects the current state and asks to switch it; Enter or `y` confirms. Off stops the service and keeps it from starting at boot, so bans are no longer enforced. On starts it and enables it at boot. The status is shown afterwards.
4. **Unban an address.** Type the address; the ban is lifted in every jail.
5. Back to the main menu.

The ban rule itself (5 failures within 1 hour, 24 hours) is set in step 5 of option 2.

## 8. Language

Switches between English and 简体中文. The choice is stored in `/root/.toolww-lang` and used the next time the script starts.

## 10. Delete this script

Asks first (Enter or `y` deletes, `n` cancels), removes the script file and the saved language choice, and quits. Everything the script has already set up stays as it is. To get the script back, run the download command again.

## Good to know

- Port 80 is closed and 443 only answers Cloudflare. Certificate renewal over HTTP-01 and Cloudflare's "Flexible" SSL mode stop working; use DNS-01 or a Cloudflare Origin certificate with "Full (strict)".
- If your provider has its own firewall or security group, allow the new SSH port there as well, or the new port will not be reachable.
- Firewall rules that existed before are not removed. An old `ufw allow 443` keeps the server open to everyone; option 2 lists such rules before enabling.
- Ports published by Docker containers bypass ufw. Bind them to `127.0.0.1` or filter them in the `DOCKER-USER` chain.
- Run option 2 again to pick up new Cloudflare ranges. Ranges Cloudflare has retired are not removed; delete them in option 5.
- Rules added by this script carry a comment starting with `toolww-`, so they are easy to tell apart: `toolww-cloudflare`, `toolww-whitelist`, `toolww-ssh`, and `toolww-quick` for rules from option 6.
- `bash test.sh` runs the script against fake commands and changes nothing.

## License

[GPL-3.0](LICENSE)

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

The script first asks for a language (Enter = English, `2` = 简体中文), then shows the menu. Nothing changes until you pick an option. Every question shows its default in brackets, and pressing Enter takes that default.

## Menu

| Key | What it does |
|---|---|
| 1 | Update the system and install common tools |
| 2 | Firewall, timezone, swap, whitelist, SSH port |
| 3 | Install Node.js, latest LTS |
| 4 | Install Docker Engine |
| 5 | Show the current state |
| 6 | Switch between English and 简体中文 |
| 9 | Quit |
| 10 | Delete this script |

## 1. Update the system

1. `apt-get update`
2. `apt-get upgrade`. Config files you have changed are kept, so the upgrade never stops to ask.
3. Installs `git vim nano unzip curl`.

If another apt process holds the package lock, which is common in the first minutes after a new server boots, the script waits up to 10 minutes for it instead of failing.

## 2. ufw / swap / SSH

The steps run in this order. ufw is only switched on at the very end, so stopping halfway leaves the firewall as it was.

### 2.1 Base firewall rules

- Installs `ufw` if it is missing.
- Default policy: deny incoming, allow all outgoing.
- Downloads Cloudflare's current IPv4 and IPv6 ranges from `cloudflare.com/ips-v4` and `ips-v6` and allows `443/tcp` from each of them. If the download fails, or any line is not a range or is implausibly wide, the 443 rules are left untouched.
- Asks whether to open `123/udp` (NTP) to everyone. Enter or `y` opens it, `n` leaves it closed and removes the rule if an earlier run added it.

### 2.2 Timezone

Asks for a timezone such as `Europe/Berlin`. Enter sets `Asia/Tokyo`. An unknown name changes nothing.

### 2.3 Swap

- If swap is already active it is shown and nothing changes.
- Otherwise asks whether to create one (Enter = yes, `n` = skip), then for the size in GB (Enter = 4, 1 GB = 1024 MB, decimals allowed).
- Creates `/swapfile` with permissions `600`, turns it on, and adds it to `/etc/fstab` so it comes back after a reboot.
- Priority and `vm.swappiness` are left at the system defaults.
- Refuses when the size would leave less than 1 GB of disk free, or when `/swapfile` already exists.

### 2.4 Whitelist

Asks for an IPv4 or IPv6 address (a CIDR range works too). After you type one, Enter or `y` adds a rule that lets that address reach every port (`n` discards it), and the question comes back for the next address. Enter or `n` ends the list. The address is shown the way the firewall will store it (`203.0.113.77/24` becomes `203.0.113.0/24`) before you confirm. A `/0` range, which would mean the whole internet, is refused.

### 2.5 SSH port

1. Asks for the new port.
   - Enter: picks a random free port between 49152 and 65530 and tells you which.
   - A number: used if it is between 1 and 65535 and nothing is listening on it; otherwise the question is asked again.
   - The current port: keeps it.
   - When this script has already moved the port on an earlier run, Enter keeps it instead, and `r` picks a new random one.
2. Asks whether the port stays open to the whole internet. Enter or `y` = open to everyone. `n` = only whitelisted addresses can connect. `n` is refused when the whitelist is empty, and otherwise shows your current address and the whitelist and asks you to confirm with `y`. When SSH is already whitelist-only from an earlier run, the question is whether to keep it that way, and Enter keeps it.
3. Adds the firewall rule for the new port first, then writes `/etc/ssh/sshd_config.d/00-toolww.conf`, comments out other `Port` lines (marked `#toolww#`), and restarts SSH.
4. Checks that SSH is really listening on the new port. If not, the old configuration is restored and the old port stays open.
5. Removes the `allow` and `limit` rules for the old port. With "whitelist only", the same rules for the new port are removed too.

Your current session keeps working. Leave it open and test a new connection with the new port before you close it.

### 2.6 Enable ufw

Before asking, the script checks two things and refuses to enable ufw if either fails: SSH must really be listening on its configured port, and a rule (or a whitelist entry) must allow reaching it.

It then lists the rules that this script did not create, because they stay in force, and the ports that are listening on public addresses right now, so you can see what is about to become unreachable. Finally it asks whether to enable ufw (Enter or `y` = yes). Enabling also makes it start at every boot.

## 3. Node.js

If Node.js is already installed, its versions are shown and the script asks whether to install again. Enter or `n` leaves it alone.

Downloads NodeSource's `setup_lts.x` script completely, runs it to add the repository, and installs the `nodejs` package, which is the current LTS release and includes `npm`. At the end it prints `node -v` and `npm -v`.

## 4. Docker

If Docker is already installed, its versions are shown and the script asks whether to install again. Enter or `n` leaves it alone. Otherwise it follows the [official steps for Ubuntu](https://docs.docker.com/engine/install/ubuntu/):

1. If conflicting packages are installed (`docker.io`, `docker-compose`, `podman-docker`, `containerd`, `runc`, ...), lists them and asks first (Enter or `y` removes them, `n` cancels the installation).
2. Adds Docker's GPG key to `/etc/apt/keyrings/docker.asc` and the repository to `/etc/apt/sources.list.d/docker.sources`.
3. Installs `docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin`. If apt cannot read the new repository, the repository file is removed again so that apt keeps working.
4. Prints the Docker and Docker Compose versions.

Compose is installed as a plugin, so the command is `docker compose` with a space, not `docker-compose`.

## 5. Show the current state

Changes nothing. Prints:

- Firewall: active or inactive, default policies, whether it starts at boot, and the rules with their numbers
- Timezone
- Swap: active or not, size, used, priority, whether it is in `/etc/fstab`, and `vm.swappiness`
- SSH port
- Node.js and npm versions, Docker and Docker Compose versions, or "not installed"

## 10. Delete this script

Asks first (Enter or `y` deletes, `n` cancels), removes the script file and quits. Everything the script has already set up stays as it is. To get the script back, run the download command again.

## Good to know

- Port 80 is closed and 443 only answers Cloudflare. Certificate renewal over HTTP-01 and Cloudflare's "Flexible" SSL mode stop working; use DNS-01 or a Cloudflare Origin certificate with "Full (strict)".
- If your provider has its own firewall or security group, allow the new SSH port there as well, or the new port will not be reachable.
- Firewall rules that existed before are not removed. An old `ufw allow 443` keeps the server open to everyone; option 2 lists such rules before enabling.
- Ports published by Docker containers bypass ufw. Bind them to `127.0.0.1` or filter them in the `DOCKER-USER` chain.
- Run option 2 again to pick up new Cloudflare ranges. Ranges Cloudflare has retired are not removed; delete them with `ufw delete <number>` using the numbers from option 5.
- Rules added by this script carry a comment starting with `toolww-`, so they are easy to tell apart.
- `bash test.sh` runs the script against fake commands and changes nothing.

## License

[GPL-3.0](LICENSE)

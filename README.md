# ⬢ m4c-ne | Infrastructure Archive

> "Your desire to remain what you are is what ultimately limits you"

Technical documentation of my home server + pentesting lab. This repo details the  architecture, deployment and protection of my infrastructure. 

## Project Origin

m4c-ne is a project born to fulfill my necessity of calm, for me to trust my system I need to break it and build it back again. The development of a home server that I can manually build, break and reinforce is what gave m4c-ne the opportunity to exist 

## Core Philosophy

- **Extreme isolation** : Each module, segment and component are separated either logically, physically or both. The server contains a lab that will be in constant attack so it has to be strict to keep out malicious traffic.
- **Reliability** : The system shall operate 24/7, regardless of hardware or software constraints. Every change is rigorously tested, and I do not leave the chair until I am 100% certain of the system's integrity.
- **Observability** : Each single bit that is being processed by the machine shall be easily monitored either by proxmox UI or directly into a server display.

## The components

- [Hardware](hardware/Hardware.md) - Physical specs & resource allocation.
- [Network](network/Network.md) - Topology, VLANs & Firewall rules.
- [Core](core/Core.md) - Hypervisor configuration & Hardening.
- [Provisioning](#provisioning) - Automation & Deployment scripts (installers for the Docker CT, lab network, pentest node, Wazuh, Greenbone and Coolify).
- [Apps](apps/Apps.md) - Deployed services & containers.
- [PentestingLab](pentestingLab/PentestingLab.md) - Isolated arenas & target inventory.
- [Maintenance](maintenance/Maintenance.md) - Backup logs & health checks.

## The archive

─────────────────────────────────────────────────────────── ⬡

### Disclaimer 

**The documentation of some modules in the environment will contain strong hacking principles, I do not take responsibility of malicious use of whatever knowledge is acquired exploring the project**

### AI disclaimer

**The shell scripts in [Provisioning](#provisioning) were written by an AI (Claude, by Anthropic). The design (architecture, service selection, network isolation approach) and the supervision of the result are human. The scripts run as root and change network, firewall and disk configuration, so read them before running them on your own hardware.**

|─────────────────────────────────────────────────────────── ⬡

## A sneak peek of Tech Stack 

### Hypervisor & OS

![Proxmox](https://img.shields.io/badge/Proxmox_VE-orange?style=flat-square&logo=proxmox&logoColor=white) 
![Arch Linux](https://img.shields.io/badge/Arch_Linux-1793D1?style=flat-square&logo=arch-linux&logoColor=white)
![Metasploitable](https://img.shields.io/badge/Lab-Metasploitable-red?style=flat-square)

### Networking & Security

![VLAN](https://img.shields.io/badge/VLAN_Tagging-802.1Q-green?style=flat-square) 
![WireGuard](https://img.shields.io/badge/WireGuard-881717?style=flat-square&logo=wireguard&logoColor=white)
![Firewall](https://img.shields.io/badge/Firewall-nftables-blue?style=flat-square)

### Development & Automation
![C](https://img.shields.io/badge/C-A8B9CC?style=flat-square&logo=c&logoColor=black)
![Python](https://img.shields.io/badge/Python-3776AB?style=flat-square&logo=python&logoColor=white)
![Bash](https://img.shields.io/badge/Bash-4EAA25?style=flat-square&logo=gnu-bash&logoColor=white)

## Provisioning

Installer scripts for the infrastructure. Each one is standalone, needs root, targets Debian/Ubuntu and prints the same banner on start. Keep them in `provisioning/`. Topology and firewall rules are in [Network](network/Network.md); the target inventory is in [PentestingLab](pentestingLab/PentestingLab.md). The pentest PC must run Debian or Ubuntu, because `pentest-lab-setup.sh` uses apt and the Docker apt repository. See the AI disclaimer above.

### Scripts

| Script | Runs on | Does |
|---|---|---|
| [`homelab-bootstrap.sh`](provisioning/homelab-bootstrap.sh) | Docker CT (`docker-host`) | Interactive installer for 15 Docker services |
| [`proxmox-create-vm.sh`](provisioning/proxmox-create-vm.sh) | Proxmox host | Creates Ubuntu 24.04 cloud-init VMs (coolify, wazuh, greenbone presets) |
| [`proxmox-lab-network.sh`](provisioning/proxmox-lab-network.sh) | Proxmox host | Isolated lab bridge + firewall for the pentest PC |
| [`pentest-lab-setup.sh`](provisioning/pentest-lab-setup.sh) | Pentest PC | Vulnerable apps, Wazuh agent, host lockdown, Metasploitable 2 import |
| [`wazuh-install.sh`](provisioning/wazuh-install.sh) | Wazuh VM | All-in-one Wazuh via the official installer |
| [`greenbone-install.sh`](provisioning/greenbone-install.sh) | Greenbone VM | Greenbone Community Edition (OpenVAS) via official containers |
| [`coolify-install.sh`](provisioning/coolify-install.sh) | Coolify VM | Preflight checks + official Coolify installer |

Not scripted: pfSense/Snort (ISO install), WireGuard/Tailscale, Kali VM.

### Layout

```
Internet ── router ── Proxmox host
                       ├─ vmbr0 (LAN): docker-host CT, coolify VM, greenbone VM, wazuh VM (nic 1)
                       └─ vmbr1 (lab, NIC 2, no IP on host)
                            ├─ wazuh VM (nic 2)
                            └─ cable ── pentest PC
```

The lab network is enforced on the Proxmox host with a dedicated NIC and bridge (no VLAN tagging). The firewall on the pentest PC is a second layer, not the main one.

### Suggested order

1. `homelab-bootstrap.sh` in the Docker CT.
2. On the pentest PC (still on the normal LAN, needs internet): `pentest-lab-setup.sh setup`.
3. On Proxmox: `proxmox-lab-network.sh apply`.
4. On Proxmox: `proxmox-create-vm.sh --preset wazuh --lab-bridge vmbr1 --lab-ip 10.66.0.10/24`, then `wazuh-install.sh` inside.
5. Move the pentest PC to the lab NIC, give it a static IP in 10.66.0.0/24 with no gateway and no DNS.
6. On the pentest PC: `pentest-lab-setup.sh lockdown`.
7. Optional: greenbone and coolify VMs.

### homelab-bootstrap.sh

Run it in a terminal (it needs a TTY). Keys: arrows move, space toggles, `a` all, `n` none, enter confirms, `q` goes back.

Modes: install by category (then uncheck what you don't want) or pick services one by one. The first screen shows CPU, RAM and disk; the summary before installing shows estimated RAM.

Environment variables:

| Variable | Default | Meaning |
|---|---|---|
| `DATA_ROOT` | `/mnt/pve/hdd-Data` | Data disk |
| `STACKS_DIR` | `/opt/homelab-stacks` | One `docker-compose.yml` per service |
| `LOCAL_ROOT` | `/opt/homelab-data` | Data location when the HDD is unavailable |
| `TZ_REGION` | `America/Mexico_City` | Timezone |
| `MC_MEMORY` | `3G` | Minecraft heap |

If `DATA_ROOT` is not mounted or not writable, the installer still opens and shows the error. Jellyfin, Navidrome, Kiwix, Kavita, Pinchflat and Minecraft are disabled. The rest store their data in `LOCAL_ROOT`.

If you install a service without the HDD and later reinstall it with the HDD mounted, the new compose points to the HDD path and the service starts empty. The old data stays in `LOCAL_ROOT`; copy it over first.

Existing compose files are copied to `docker-compose.yml.bak` before being overwritten. A service that fails does not stop the others. Kiwix is configured but not started until there is a `.zim` file in `$DATA_ROOT/kiwix`.

Services and ports:

| Category | Service | Port |
|---|---|---|
| Media | Jellyfin | 8096 |
| | Navidrome | 4533 |
| | Kiwix | 8082 |
| | Kavita | 5000 |
| | Pinchflat | 8945 |
| Network | AdGuard Home | 53, 3000 (wizard), 8081 (panel) |
| | Nginx Proxy Manager | 80, 81, 443 |
| Management | Homepage | 3001 |
| | Dockge | 5001 |
| | Uptime Kuma | 3002 |
| | ntfy | 8083 |
| Security | Vaultwarden | 8222 |
| Dev & IoT | Gitea | 3003, 2222 (ssh) |
| | Mosquitto | 1883 |
| Gaming | Minecraft | 25565 |

AdGuard: the script checks port 53 first and prints the `systemd-resolved` fix if it is taken. Vaultwarden needs HTTPS (reverse proxy) to be fully usable outside localhost. Minecraft installs with `EULA=TRUE`.

### proxmox-create-vm.sh

```
./proxmox-create-vm.sh --preset wazuh --lab-bridge vmbr1 --lab-ip 10.66.0.10/24
./proxmox-create-vm.sh --preset coolify --ip 192.168.100.50/24 --gw 192.168.100.1
```

| Preset | vCPU | RAM | Disk |
|---|---|---|---|
| coolify | 2 | 3 GB | 40 GB |
| wazuh | 4 | 8 GB | 60 GB |
| greenbone | 2 | 4 GB | 40 GB |
| custom | 2 | 2 GB | 20 GB |

Downloads the Ubuntu 24.04 cloud image and verifies its SHA-256. Needs Proxmox VE 8.1+ (uses `import-from`). Uses `--sshkey` or `--password` for cloud-init. Prefer a static `--ip`; the guest agent is not installed, so DHCP addresses must be found in the router.

### proxmox-lab-network.sh

```
./proxmox-lab-network.sh nics
./proxmox-lab-network.sh apply --nic enx00e04c680001 --wazuh-ip 10.66.0.10
./proxmox-lab-network.sh status
./proxmox-lab-network.sh remove
```

Creates `vmbr1` on a spare NIC (no IP on the host) and loads nftables rules through a systemd unit that starts before the network. For frames entering from the pentest PC's NIC:

- established/related traffic and ARP are accepted
- new connections to the Wazuh VM on tcp 1514 and 1515 are accepted
- everything else is dropped and rate-limit logged (internet, LAN, host, other VMs)

Traffic from other VMs towards the pentest PC is not restricted, so Greenbone can scan it. It refuses to use a NIC that has the default route, an IP, or is already in a bridge.

The Wazuh VM has a foot in both networks. Use `--lan-cidr` / `--lab-cidr` in `wazuh-install.sh` so it only exposes 1514/1515 to the lab.

### pentest-lab-setup.sh

| Command | Does |
|---|---|
| `setup` | Installs Docker, starts the apps, installs the Wazuh agent if `--wazuh-ip` is given. Needs internet |
| `lockdown` | nftables on the host: inbound only from the lab CIDR, outbound only to Wazuh 1514/1515, containers cannot reach out |
| `unlock` | Removes the lockdown (for updates) |
| `status` | Apps, agent, lockdown state, quick connectivity checks |
| `msf2` | Converts a Metasploitable 2 image and creates a KVM VM on macvtap |

```
./pentest-lab-setup.sh setup --wazuh-ip 10.66.0.10 --wazuh-version 4.14
./pentest-lab-setup.sh lockdown --lab-cidr 10.66.0.0/24 --wazuh-ip 10.66.0.10
./pentest-lab-setup.sh msf2 --nic enp3s0 --file Metasploitable2.zip
```

Apps (`--apps` to choose a subset): DVWA 4280, Juice Shop 3004, WebGoat 8084 (+9090), bWAPP 8085.

`lockdown` asks you to type `keep` within 60 seconds. If you don't (for example you lost SSH), it rolls back. SSH only works from the lab CIDR once it is active. The agent version must not be newer than the Wazuh manager.

Metasploitable 2 is not downloaded by the script; get the image yourself. On macvtap the VM's traffic bypasses the PC's own firewall, so for that VM only the Proxmox rules apply. Set its IP from the console (`virsh console metasploitable2`, login `msfadmin`/`msfadmin`).

### wazuh-install.sh

```
./wazuh-install.sh --lan-cidr 192.168.100.0/24 --lab-cidr 10.66.0.0/24
```

Checks for 4 vCPU, 8 GB RAM, 50 GB disk and Ubuntu (`--force` to skip). Runs the official assistant (`-a`), disables the Wazuh apt repo afterwards and logs to `/root/wazuh-install/wazuh-install.log`. Default version is 4.14; override with `--version` or `WAZUH_VERSION` and check the current stable first.

Dashboard on `https://<ip>`, user `admin`. Passwords are in `wazuh-install-files.tar` (the script prints the command). With `--lan-cidr` it configures UFW: ssh, 443 and 55000 from the LAN only; 1514/1515 from the LAN and the lab.

### greenbone-install.sh

```
./greenbone-install.sh install --bind 0.0.0.0
./greenbone-install.sh update | status | password | stop
```

Downloads the official 22.4 compose file to `/opt/greenbone-community-container`, rewrites the UI bind address, starts the stack and sets the admin password (random unless `--password`; saved in `/root/greenbone-admin-password.txt`). UI on port 9392. The first feed sync can take from 20 minutes to a few hours; scan after it finishes.

### coolify-install.sh

Checks 2 cores, about 2 GB RAM, 10 GB disk, ports 80/443/8000/6001/6002 free, no running containers and no snap Docker. Downloads the official installer, prints its SHA-256 and asks before running it. After install it copies `/data/coolify/source/.env` to `/root/coolify-env-backup-*`; move that file off the VM.

`--admin-email` / `--admin-password` create the first admin; otherwise open `http://<ip>:8000` and create it right away. Coolify takes over ports 80/443, so keep it in its own VM.

### RAM

Rough numbers for 16 GB. Wazuh alone takes half. Run Greenbone, Coolify and Minecraft only when needed.

| Item | RAM |
|---|---|
| Wazuh VM | 8 GB |
| Greenbone VM | 4 GB |
| Coolify VM | 3 GB |
| Minecraft | ~3.5 GB |
| Proxmox host | 1-2 GB |
| Docker CT (media + management) | 2-3 GB |

### Common problems

| Symptom | Fix |
|---|---|
| `bash\r: No such file or directory` | CRLF line endings: `sed -i 's/\r$//' script.sh` |
| `Permission denied` on the HDD from an unprivileged CT | On the Proxmox host: `chown -R 100000:100000 /mnt/pve/hdd-Data` |
| Docker fails inside the CT | The CT needs `features: nesting=1,keyctl=1` |
| Image pulls time out on DNS | `pct set <ID> --nameserver 1.1.1.1`, avoid saturating the link during installs |
| AdGuard won't start | Port 53 is taken; the script prints the `systemd-resolved` fix |
| Docker CT depends on its own AdGuard for DNS | Keep the CT's DNS on an external server |

### Testing status

All scripts pass `bash -n` and shellcheck. The TUI and the compose generation were tested in a pseudo-terminal. Nothing has been run on real Proxmox hardware yet, so try `proxmox-lab-network.sh` first and verify from the pentest PC that it can reach neither the internet nor the LAN before trusting the lab.

## *[ STATUS: In maintenance ]──╼*

# ovpn-tui

**A minimal, zero-dependency OpenVPN manager with a live terminal dashboard.**

![Shell](https://img.shields.io/badge/shell-bash-89e051?logo=gnubash&logoColor=white)
![Platform](https://img.shields.io/badge/platform-Ubuntu%20%2F%20Debian-E95420?logo=ubuntu)
![License](https://img.shields.io/badge/license-MIT-blue)

```
╭──────────────────────────────────────────────────────────────────────────────╮
│  VPN Traffic Monitor                                      tun0  10:23:45    │
├──────────────────────────────────────────────────────────────────────────────┤
│  ● Connected   10.8.0.x/24   Public IP: x.x.x.x   up 00:12:34              │
├── ▸ Protocol Statistics ─────────────────────────────────────────────────────┤
│  TCP  ████████████░░░░  73%  142   UDP  ████░░░░░░░░  21%  41   Total: 201  │
├── ▸ Active Connections  (top 8 by packets) ──────────────────────────────────┤
│  Source                   Proto  Destination             Service       Pkts  │
│  10.8.0.x:52341           TCP    142.250.80.46:443        HTTPS          45  │
│  10.8.0.x:41233           UDP    8.8.8.8:53               DNS            12  │
├── ▸ Recent Traffic  (last 15 events) ────────────────────────────────────────┤
│  Time      Proto  Source                 Destination           Service       │
│  10:23:46  TCP    10.8.0.x:52341         142.250.80.46:443     HTTPS         │
│  10:23:47  UDP    10.8.0.x:41233         8.8.8.8:53            DNS           │
╰──────────────────────────────────────────────────────────────────────────────╯
  Ctrl+C to quit  ·  refreshes every 1 s
```

---

## Features

- **One-command connect / disconnect** — wraps `openvpn` with clean lifecycle management
- **Live traffic dashboard** — real-time packet capture on `tun0` via `tcpdump`, rendered in-place with `tput`
- **Protocol stats** — animated progress bars for TCP / UDP / ICMP with percentages
- **Top connections** — top-8 active flows sorted by packet count, auto-identified by service
- **Recent events** — rolling 15-event traffic log
- **Rich 256-color TUI** — rounded box-drawing, colour-coded by protocol, dim borders
- **Zero config drift** — auto-detects your `.ovpn` file; override with `VPN_CONFIG=`
- **Safe process management** — PID file + `ps -p` check (works for root-owned openvpn)
- **Graceful cleanup** — `tput rmcup` restores terminal on Ctrl+C

---

## Requirements

| Dependency | Install |
|---|---|
| `openvpn` | `sudo apt install openvpn` |
| `tcpdump` | `sudo apt install tcpdump` (for `logs` command only) |
| `curl` | `sudo apt install curl` (for public IP display) |
| `bash` ≥ 4 | pre-installed on Ubuntu |

---

## Installation

```bash
git clone https://github.com/YOUR_USERNAME/ovpn-tui.git
cd ovpn-tui
chmod +x vpn.sh
```

---

## Configuration

### 1. Get your `.ovpn` file

Download your OpenVPN profile from your VPN provider's web portal and copy it into the `ovpn-tui` directory:

```bash
cp ~/Downloads/your-profile.ovpn .
```

> ovpn-tui automatically picks up the first `*.ovpn` file it finds.
> To use a specific file: `VPN_CONFIG=/path/to/file.ovpn ./vpn.sh connect`

### 2. Create `credentials.txt`

```bash
cp credentials.example credentials.txt
nano credentials.txt   # replace with your actual username and password
chmod 600 credentials.txt
```

The file must have exactly two lines:

```
your_vpn_username
your_vpn_password
```

> ⚠️ `credentials.txt` and `*.ovpn` are excluded from git via `.gitignore`.
> **Never commit these files.**

---

## Usage

```bash
./vpn.sh connect       # connect to VPN (uses first *.ovpn in directory)
./vpn.sh disconnect    # gracefully stop the VPN process
./vpn.sh status        # show connection state, VPN IP, and public IP
./vpn.sh logs          # open live traffic dashboard (requires tcpdump)
./vpn.sh logs raw      # tail the raw OpenVPN log
```

### Environment variables

```bash
VPN_CONFIG=/path/to/custom.ovpn ./vpn.sh connect   # use a specific config
VPN_CREDS=/path/to/creds.txt    ./vpn.sh connect   # use a specific credentials file
```

---

## Dashboard panels

| Panel | Description |
|---|---|
| **Protocol Statistics** | Live packet counts and progress bars for TCP, UDP, and ICMP |
| **Active Connections** | Top 8 flows by packet volume; service name auto-detected from port |
| **Recent Traffic** | Rolling log of the last 15 captured events |

Recognised services: HTTP, HTTPS, DNS, SSH, SMTP, NTP, MySQL, PostgreSQL, Redis, MongoDB, and more.

---

## Security notes

- Your `.ovpn` file may contain private keys and certificates — **treat it like a password**.
- `credentials.txt` stores your VPN username and password in plain text — keep it `chmod 600`.
- Both files are listed in `.gitignore` and should **never** be committed to version control.
- The `logs` command captures live packet headers on `tun0`; it does **not** inspect payload content.

---

## License

MIT © see [LICENSE](LICENSE)

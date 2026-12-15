# Claude KillSwitch

[فارسی](README.fa.md)

A kill switch for Claude on Linux. One script sends all Claude traffic
(Claude Desktop, its Code tab, the `claude` CLI and every process they start)
through an HTTP proxy of your choice. If anything tries to reach the internet
without the proxy, the firewall rejects it.

If the proxy goes down, Claude goes offline. Its traffic does not fall back to
your direct connection.

> Unofficial project, not affiliated with or endorsed by Anthropic.

## How it works

Rules are set per process. Destination domains play no part:

1. **The proxy.** Claude Desktop is started with `--proxy-server=<proxy>`.
   Claude Code gets `HTTP_PROXY` and `HTTPS_PROXY` in `~/.claude/settings.json`.
2. **The slice.** Claude runs inside a systemd user slice, `claude.slice`, and so
   does every process it starts. The kernel passes the slice on to child processes.
   Three things put Claude there:
   - a wrapper, `/usr/local/bin/claude-desktop`, for the app menu and terminal;
   - systemd drop-ins for the scopes that KDE, GNOME and Chromium create for
     Claude Desktop (`app-com.anthropic.Claude-*.scope`);
   - a shell alias for the `claude` CLI.
3. **The firewall.** An nftables rule (`socket cgroupv2`) matches every socket
   opened from `claude.slice`. Those sockets can reach only loopback and the
   proxy address. Everything else is rejected, direct DNS included.

The wrapper also checks the kill switch before it starts Claude Desktop. If a
direct connection from the slice still works, Claude does not start.

Process IDs and user IDs stay as they are, so desktop features keep working:
the system theme, file pickers and global shortcuts through xdg-desktop-portal.

## Requirements

- Linux with **systemd** and **cgroup v2**
- **Linux 5.13** or newer and **nftables 1.0** or newer (for `socket cgroupv2`)
- `curl`, plus root access through `sudo`, `doas` or `pkexec`
- A logged-in session of the user who runs Claude
- An HTTP proxy, e.g. the HTTP or mixed inbound of v2rayN, Xray, sing-box or Clash

| Status | Systems |
|---|---|
| ✅ Expected to work | Arch, Fedora 34+, Ubuntu 22.04+, Debian 12+, openSUSE Tumbleweed and similar; KDE, GNOME and window managers such as sway or i3 |
| ⛔ The script stops without changing anything | No systemd (Alpine, Void, Devuan, Gentoo with OpenRC), cgroup v1 (Ubuntu 20.04, CentOS 7), kernels older than 5.13 (Debian 11) |
| ⚠️ Not covered; the script warns | Claude Desktop installed as Flatpak, Snap or AppImage; Claude Code started by an IDE extension |

The table above is based on what the script needs. It is not a test result.

### Tested on

So far the script has been tested on **one setup only**:

| Component | Version |
|---|---|
| Distribution | Arch Linux |
| Kernel | 7.3.7-arch1-1 |
| systemd | 262 |
| nftables | 1.1.7 |
| Desktop | KDE Plasma 6.8 on Wayland |
| Claude Desktop | Arch package `claude-desktop` 18.57950.2 (`/usr/bin/claude-desktop`) |
| Claude Code | 2.1.195, native installer (`~/.local/bin/claude`) |
| Shell | zsh 5.9 (bash 5.3 present) |
| DNS | systemd-resolved |
| Other firewall rules | `iptables.service` (iptables-nft), Docker and Incus running; `nftables.service` disabled |
| Proxy | v2rayN, mixed (HTTP and SOCKS) inbound on `127.0.0.1:10808` |

**Not tested yet**, though it may well work:

- other distributions: Debian, Ubuntu, Fedora, openSUSE and others
- firewall managers: **ufw**, **firewalld**, or an enabled `nftables.service`
- GNOME, other desktops, X11 sessions
- other Claude Desktop packages, Claude Code installed with npm, nvm, Homebrew and so on
- bash or fish as the login shell
- proxies other than v2rayN, or a proxy on another machine

On a setup that is not in the table, run `--dry-run` first and `--check` after
installing. Please report the result, whether it works or not; see
[Contributing](#contributing).

## Install

```bash
curl -fsSLO https://raw.githubusercontent.com/mahdizojaji/Claude-KillSwitch/main/claude-killswitch.sh
bash claude-killswitch.sh --dry-run http://127.0.0.1:10808   # preview, changes nothing
sudo bash claude-killswitch.sh http://127.0.0.1:10808
```

Replace `http://127.0.0.1:10808` with your own proxy. Then quit Claude Desktop
completely (tray icon > Quit), start it again from the app menu and open a new
terminal.

The script works in two phases:

1. **Discover.** It finds Claude Desktop, the Claude Code CLI, your shell and the
   tools it needs, tests the proxy, and checks that this kernel can load the
   firewall rule. Nothing changes in this phase.
   - When a **required** item is missing, the script asks for its path. With no
     answer it stops, and nothing is changed.
   - When an **optional** item is missing, for example Claude Desktop is not
     installed, the script asks for its path. Press Enter and that part is skipped.
2. **Apply.** It shows the plan, asks for confirmation, writes the files and
   then tests the result.

## Usage

```
sudo bash claude-killswitch.sh [OPTIONS] [HTTP_PROXY]

  HTTP_PROXY       http://HOST:PORT or https://HOST:PORT; asked for when left out
  -n, --dry-run    show what would change; change nothing (no root needed)
  -y, --yes        do not ask for confirmation
  -c, --check      test that the kill switch works now (exit code 1 on failure)
      --uninstall  remove the kill switch, keep the proxy settings
      --no-color   plain output (also NO_COLOR=1)
  -h, --help       full help
```

**Change the proxy:** run the script again with the new proxy. Every run
rewrites the same files, so running it again is safe.

```bash
sudo bash claude-killswitch.sh http://127.0.0.1:2080
```

**Check it:**

```bash
bash claude-killswitch.sh --check
```

```
==> Checking the Claude kill switch for user alice (proxy http://127.0.0.1:10808)
Firewall
  PASS  claude-killswitch.service is active
Slice
  PASS  claude-anchor.service is active
  PASS  claude.slice exists
  PASS  scope drop-ins are installed
Traffic from claude.slice
  PASS  direct connections are blocked
  PASS  https://api.anthropic.com answers through the proxy (404)
Exit IP (what Claude's servers see)
    IP:        203.0.113.7
    Location:  Falkenstein, Saxony, Germany (DE)
    Network:   AS24940 Hetzner Online GmbH
    Type:      datacenter / hosting
Running Claude processes
  PASS  all 13 Claude processes run inside claude.slice
Configuration
  PASS  wrapper /usr/local/bin/claude-desktop is installed
  PASS  the app menu finds the wrapper first
  PASS  Claude Desktop flags use http://127.0.0.1:10808
  PASS  Claude Code settings.json sets HTTP_PROXY and HTTPS_PROXY
  PASS  claude alias is in /home/alice/.zshrc

==> Result: working (0 warnings)
```

`--check` connects to `1.1.1.1` (to confirm direct connections fail) and to
`api.anthropic.com`. To show the exit IP it also asks `ip-api.com`, or
`ipinfo.io` as a fallback. All of these requests except the `1.1.1.1` probe go
through the proxy.

**Uninstall:**

```bash
sudo bash claude-killswitch.sh --uninstall
```

## What it changes

| File | Purpose |
|---|---|
| `/etc/claude-killswitch.nft` | the nftables rule |
| `/etc/systemd/system/claude-killswitch.service` | loads the rule at every login and after `nftables.service` restarts |
| `/usr/local/bin/claude-desktop` | wrapper: starts Claude Desktop in `claude.slice`, refuses to start if the kill switch is off |
| `~/.config/systemd/user/claude-anchor.service` | keeps `claude.slice` alive for the whole session |
| `~/.config/systemd/user/app-*Claude*.d/10-claude-killswitch.conf` | keeps the scopes Claude Desktop creates in `claude.slice` |
| `~/.config/claude-desktop-flags.conf` | `--proxy-server` for Claude Desktop |
| `~/.claude/settings.json` | `HTTP_PROXY` and `HTTPS_PROXY` for Claude Code; other keys are kept |
| `~/.zshrc`, `~/.bashrc` or fish config | `claude` alias, between `# >>> claude-killswitch >>>` markers |
| `~/.ssh/config` | at the top: a `Match exec` block that sends `ssh` through the proxy, only for processes in `claude.slice` |

## Limitations

- **Only what runs in the slice is covered.** Claude opened in a browser, or
  Claude Code started by an IDE, is not. `--check` reports Claude processes that
  run outside the slice.
- **Everything started from Claude is covered too.** Tools that ignore
  `HTTP(S)_PROXY` cannot connect. `ssh` is the exception: the script adds a
  block to `~/.ssh/config` that sends `ssh`, `scp` and `git` over SSH through the
  proxy, but only when they run inside `claude.slice`; your own terminal keeps
  connecting directly. This needs `socat`, `ncat` or OpenBSD `nc`, and an
  `http://` proxy.
- **DNS through systemd-resolved** goes through resolved's local socket, which
  the rule cannot see. This leaks host names only, not traffic.
- **It is not a security sandbox.** It stops traffic from leaking by accident.
  A process inside the slice could still ask systemd to start something outside it.
- **Routing after the proxy is up to the proxy.** If your proxy sends some
  domains direct, Claude's traffic to them goes direct as well.

## Troubleshooting

- **"this system cannot load the firewall rule"**: if you just upgraded the
  kernel, reboot first. Otherwise check the kernel (5.13+) and nftables (1.0+) versions.
- **"The Claude kill switch is not active. Claude Desktop was not started."**:
  run `systemctl status claude-killswitch.service` and
  `systemctl --user status claude-anchor.service`, then run the installer again.
- **Claude cannot connect**: make sure the proxy is running, then run
  `bash claude-killswitch.sh --check`.
- **A tool works in your own terminal but fails inside Claude with `EOF` or a
  TLS error** (for example `kubectl` whose kubeconfig sets `tls-server-name`):
  the tool connects to an IP address but sends a different TLS server name
  (SNI). With sniffing on, v2rayN, Xray and sing-box replace the destination
  with that name, and if the name does not resolve the connection is dropped.
  Turn on **RouteOnly** next to the sniffing option (in Xray config:
  `"sniffing": {"enabled": true, "routeOnly": true}`). The proxy then uses the
  name only for routing and connects to the original IP.

## Contributing

The most useful help right now is **testing on other systems**. Each report
moves a setup from "not tested" to "tested", or shows what needs fixing.

1. Run `bash claude-killswitch.sh --dry-run --no-color <your-proxy>` and, if you
   install it, `bash claude-killswitch.sh --check --no-color`.
2. Open a [compatibility report](https://github.com/mahdizojaji/Claude-KillSwitch/issues/new?template=compatibility-report.yml)
   with your distribution, versions, firewall manager and the output.
   Reports that it **works** are welcome too.

Bug fixes and support for more setups are welcome as pull requests. See
[CONTRIBUTING.md](CONTRIBUTING.md) for how to test a change.

## License

[MIT](LICENSE)

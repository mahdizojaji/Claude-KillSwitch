# Contributing

Thanks for helping. The script has only been tested on one setup (see
[Tested on](README.md#tested-on)), so the biggest need is to make it work on
other systems and to confirm where it already does.

## Report a test result

Every report helps, including "it works on my system".

1. Collect your system details:

   ```bash
   . /etc/os-release; echo "$PRETTY_NAME"; uname -r
   systemctl --version | head -1; nft --version
   echo "$XDG_CURRENT_DESKTOP / $XDG_SESSION_TYPE"
   for s in ufw firewalld nftables iptables; do echo "$s: $(systemctl is-active $s 2>/dev/null)"; done
   ```

2. Run the dry run. It needs no root and changes nothing:

   ```bash
   bash claude-killswitch.sh --dry-run --no-color http://127.0.0.1:10808
   ```

3. If you install it, restart Claude Desktop and run the check:

   ```bash
   bash claude-killswitch.sh --check --no-color
   ```

4. Open a [compatibility report](https://github.com/mahdizojaji/Claude-KillSwitch/issues/new?template=compatibility-report.yml)
   and paste the output. The check prints your proxy's exit IP and location;
   remove them if you prefer.

Setups that especially need testing:

- Debian, Ubuntu, Fedora, openSUSE, Linux Mint, Pop!_OS
- **ufw**, **firewalld**, or an enabled `nftables.service`
- GNOME, Cinnamon, XFCE, sway, i3, and X11 sessions
- other Claude Desktop packages, or Claude Code installed with npm, nvm,
  Homebrew, volta or bun
- bash or fish as the login shell
- other proxies (Xray, sing-box, Clash, Squid), or a proxy on another machine

## Change the script

Open an issue first for larger changes, so we can agree on the approach.

### Rules the script follows

- **Plain bash, few dependencies.** Use only systemd, nftables, curl and
  coreutils/util-linux tools. If you need anything else, make it optional.
- **Nothing changes before confirmation.** Phase 1 only discovers and checks.
  Phase 2 is the only place that writes files, and it uses the `put`, `remove`
  and `run` helpers, so `--dry-run` covers every change.
- **Required vs optional.** If something required is missing, ask with
  `ask_path ... 1`; with no answer the script stops and changes nothing. If
  something optional is missing, ask with `ask_path ... 0`; with no answer that
  part is skipped.
- **Safe to run again.** Every run rewrites the same files. Running it again
  with a new proxy must switch everything over and leave nothing stale.
- **Fail closed.** If something cannot be checked, prefer blocking Claude to
  letting its traffic bypass the proxy.
- **Undo is complete.** Anything the installer writes, `--uninstall` removes.
- **Output.** Use the `info`, `note`, `good`, `skip`, `warn` and `die` helpers,
  so colors and `--no-color` keep working.

### Test a change

```bash
bash -n claude-killswitch.sh
shellcheck claude-killswitch.sh
bash claude-killswitch.sh --dry-run --no-color http://127.0.0.1:10808
```

The dry run saves every file it would write to a temporary folder; read them.
Then, ideally in a VM or on a machine where losing Claude's network for a while
is fine:

1. `sudo bash claude-killswitch.sh <proxy>`, restart Claude, then `--check`
2. run it again with a different proxy, then `--check`
3. `sudo bash claude-killswitch.sh --uninstall`, and confirm nothing is left behind

Say in the pull request which setup you tested on. If you verified a new setup,
add it to the "Tested on" section of both [README.md](README.md) and
[README.fa.md](README.fa.md).

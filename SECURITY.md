# Security Model

Kepler iOS is designed strictly for **private single-user access** to your own Mac over your personal Tailscale tailnet.

## Built-in Protections

1. **Loopback binding by default:** `bridge/server.py` binds only to `127.0.0.1:8788` and never listens on `0.0.0.0`.
2. **Tailnet-only TLS:** Use `tailscale serve` (never `tailscale funnel` and never port-forward `8788` on your router).
3. **Random 32-byte Bearer token:** Generated on first boot at `~/.config/kepler-bridge/token` (`chmod 600`) and verified with constant-time `hmac.compare_digest`. Stored on iOS exclusively in the hardware-backed **iOS Keychain**.
4. **Workspace boundary enforcement:** Every run validates `cwd` stays strictly inside your Mac home directory (`Path.relative_to(HOME_DIR)`).
5. **Safe defaults:** Headless `agy` turns default to `--sandbox` enabled and standard execution mode (`--dangerously-skip-permissions` is never used).

## Operational Rules

- Never expose port `8788` to the public internet.
- Never commit `~/.config/kepler-bridge/token` or paste it into public logs or issues.
- Rotate your token anytime by deleting `~/.config/kepler-bridge/token` and restarting the LaunchAgent.

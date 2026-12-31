# LibreChat installed by rc4 or older, after an upgrade

**A LibreChat installed by `v0.1.0-rc4` or older, after an upgrade**: `status` lists `librechat` as not running and unhealthy (exit 6) although it runs, and `uninstall --all` stops on that name (exit 2) and removes nothing; the way out is the previous package ([decision](../docs/decision-readable-names.md#installations-made-before-the-rename)). Seen on a VM on 2026-12-30.

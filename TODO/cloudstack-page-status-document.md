# Publish the status document of the proxy

CloudStack page in the UI, long term: specification only ([spec: CloudStack page](../docs/spec-cloudstack.md)). It comes **much later than** the [integration through the CloudStack API](cloudstack-api-integration.md), after that integration has run on a real CloudStack. The format of version 2 it needs is implemented.

**Publish the status document of the proxy.** The generator exists (`install_scripts/lib/status-document.sh generate`, `tests/unit/status_document.bats`, [spec](../docs/spec-cloudstack.md#status-document-what-is-written-and-what-is-not)); nothing yet makes a VM serve it. To do, in this order, each as its own change:
- **Out of rc4** ([docs/rc4.md](../docs/rc4.md)): the phases 1-2 (#17) and the debian work are merged, so this can start after the rc4 tag. It edits `nginx.sh` and `templates/nginx/`: do it on its own branch, from an up-to-date `main`.
- **Settle the monitoring key** with the developer first (options a, b, c of the [open questions](../docs/spec-cloudstack.md#open-questions)): the status path needs its own key check, and (b) is an exception to the no-secret-in-user-data rule. Specification before code ([AGENTS.md](../AGENTS.md)).
- **Log**: in the nginx templates, `log_format easy_cs_ai_status '$msec $status $request_time $easy_cs_ai_location'`, the `map $uri` giving the first path segment, an `access_log` of the API server only (never the web site server), and a rotation keeping a little over 24 hours. The format the generator reads is in the spec.
- **Timer**: a `systemd` timer and oneshot unit (no daemon) running `status-document.sh generate --output <file>` every minute, installed by `nginx.sh install` and tracked for `uninstall`.
- **Path**: `location = /easy-cs-ai/status.json` serving the file, with the monitoring key accepted there and nowhere else, the API key refused there, and the monitoring key refused on a model path.
- **Browser access**: the origin option of the proxy (never a wildcard), the CORS and private-network preflight answers, on the status path only.
- **Tests**: the proxy side of the [definition of done](../docs/spec-cloudstack.md#definition-of-done) (`EASY_CS_AI_ROOT` mode): keys, paths, no daemon, absent for a VM with no proxy.
- **Smaller**: `served` is the state of the engine, to become a live `list-models`; the CLI could expose the document (`status --json` is its local form).

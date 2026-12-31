# Integration tests

[← Back to tests](../README.md)

The unit tests ([tests/unit](../unit)) run in `EASY_CS_AI_ROOT` mode and never touch a service. These tests run the scripts **for real**, as root, on a throw-away Ubuntu VM: they are what the "definition of done" of the [script contract](../../docs/spec-script-contract.md#definition-of-done-for-a-script) asks for. They are not run by CI (they need hardware virtualisation and download several GB); run them by hand before a release and after a change to an install script.

## What you need

A Linux with libvirt and KVM, and a user who may use them (group `libvirt`, and access to `/dev/kvm` through libvirt):

```bash
sudo apt install qemu-system-x86 libvirt-daemon-system virtinst xorriso jq curl openssl python3
sudo usermod -aG libvirt "$USER"   # then log in again
```

Under **WSL2** it works with nested virtualisation (`/dev/kvm` must exist). WSL stops a distribution that has no open `wsl.exe` session after a short idle time, which kills the VM: keep a session open while the tests run (the scripts are long-running, so a foreground run is enough).

Network access is needed from the VM (Ubuntu mirrors, Docker, GitHub, `ghcr.io`) and about 10 GB of disk for the image, the VM and the downloads.

## The VM: `vm.sh`

```text
tests/integration/vm.sh create | start | stop | status | ssh [command] | run <config.json> [--vm <name>] [--reuse] [--update <version> [--upgrade] | --previous] | link <config.json> --vm <name> <link-file>... | destroy [--all | --net]
```

| Command | What it does |
| --- | --- |
| `create` | downloads the Ubuntu 24.04 cloud image (checked against the published SHA256SUMS, cached), makes a NAT network of its own and the VM `ecsai-test` (4 vCPU, 6 GB, 40 GB), waits for SSH |
| `start`, `stop`, `status` | power and address |
| `ssh [command]` | a shell on the VM as `tester` (passwordless sudo); commands as arguments or on stdin |
| `run <config> [--vm <name>] [--reuse] [--update <v> [--upgrade] \| --previous] [--generate-only]` | builds the package from **this working tree**, generates the VM script from the configuration with `easy-cs-ai script`, serves the package to the VM over HTTP, runs the script as root, prints its log lines and exits with its exit code. `--update <v>` installs a second package as an update does (this tree with its `CLI_VERSION` set to `<v>`, a new generation pinning it, `--upgrade` for `apply --upgrade`; the installed package is not removed; `ECSAI_UPDATE_OLLAMA_VERSION` gives Ollama another default in it), and `--previous` runs the install script of the generation it replaced, which must stop with exit 1. A configuration that names several VMs gives one script per VM: `--vm` says which one this VM runs |
| `serve`, `address` | `serve` offers the package of the last generation over HTTP until it is killed, `address` prints the address of the VM. With `run --generate-only` (build and generate, run nothing), they let `easy-cs-ai deliver` run the scripts. Used by `multi-vm.sh` |
| `link <config> --vm <name> [--host <vm>=<host>]... <link-file>...` | runs the link script (phase 2) of that VM from the last generation, with the link files of the engine VMs copied to it (and removed by the script). `run --reuse` runs a script of that generation without building or generating again, so that all the VMs of a scenario run the same generation (the link script refuses a link file of another one). Used by `multi-vm.sh` |
| `destroy [--all \| --net]` | removes the VM, its disk and its network (a network shared through `ECSAI_VM_NETWORK` stays, unless `--net`); `--all` also removes the image cache |

`run` removes the installed package in the VM first: the generated script skips the download when the pinned version is installed, and the code that runs must be the one you just edited. The components installed by an earlier run stay, so a second `run` is also a test of the re-run.

Settings, by environment variable: `ECSAI_VM_DIR` (work directory, default `~/.cache/easy-cs-ai-vm`), `ECSAI_VM_NAME`, `ECSAI_VM_NETWORK` (the libvirt network, the VM's own by default, one shared with other VMs when set), `ECSAI_VM_MEMORY` (MB), `ECSAI_VM_VCPUS`, `ECSAI_VM_DISK` (GB), `ECSAI_VM_IMAGE_BASE` and `ECSAI_VM_IMAGE_FILE` (another image), `ECSAI_VM_HTTP_PORT`, `ECSAI_VM_RUN_TIMEOUT` (seconds, default 2400), `ECSAI_VM_PACKAGE_FORMAT` (`tarball`, the default, or `deb`: the package the VM installs is built as the release workflow builds it, `package/build.sh` then `package/build-native.sh` with `nfpm` from `ECSAI_NFPM`, the `PATH` or the cache of `tests/packaging`; run it once `tests/packaging/packages.sh` has downloaded `nfpm`), `ECSAI_UPDATE_OLLAMA_VERSION` (see `--update` above), `ECSAI_VM_GPU` (PCI addresses handed to the VM) and `ECSAI_VM_REMOTE` (a machine you manage instead of a VM, with `ECSAI_VM_REMOTE_PORT` and `ECSAI_VM_REMOTE_KEY`), see [vLLM on a GPU](#vllm-on-a-gpu-vllm-gpush-written-not-run).

The network is separate from libvirt's `default` one and numbered (`192.168.151.0/24`, then 152…): a bridge that survives a restart of `libvirtd` makes libvirt refuse the same address, and `vm.sh` then moves to the next number by itself. A network that exists already (shared through `ECSAI_VM_NETWORK`, or made by an earlier run) is started as it is defined: `run` serves the package from the address libvirt gives it (the `<ip address>` of `virsh net-dumpxml`), never from the number of the last network made (`net-number` in the work directory), and stops with a message when the package is not served at the URL the VM uses, or when `run --reuse` finds scripts that name another address than the network has now (it was made again: run without `--reuse`). Run on 2026-12-11 (`multi-vm.sh`): the network `ecsai-net` was started as defined and the scripts named its address, `192.168.157.1`; the message of a network made again was provoked on a VM on 2026-12-18: the network of a VM was destroyed and defined again at another address (192.168.159.1, then 192.168.177.1), `run --reuse` stopped with exit 1 naming both addresses and `run` without `--reuse` installed.

## The scenario: `kvm.sh`

```text
bash tests/integration/kvm.sh [--keep]
```

`easy-cs-ai integration kvm` end to end on the hypervisor where it runs ([spec](../../docs/spec-kvm.md)), without `vm.sh`: it makes a NAT network of its own (`ecsai-kvm`, `192.168.170.0/24`), serves on it the package built from this working tree, and creates an engine VM and a web VM (`ecsai-kvmtest-*`, about 7 GB of memory). It touches nothing else and refuses to start when a domain of its names exists. It needs also `gpgv` and an active storage pool `default`. Settings: `ECSAI_KVM_TEST_DIR` (default `~/.cache/easy-cs-ai-kvm`), `ECSAI_KVM_TEST_NETWORK`, `ECSAI_KVM_TEST_SUBNET` (first three numbers), `ECSAI_KVM_TEST_PORT`, `ECSAI_TEST_MODEL`.

## The scenario: `lifecycle.sh`

```text
tests/integration/lifecycle.sh [--keep]
```

Creates the VM if needed, then, with assertions (`ok` / `FAIL`, exit 1 if anything fails):

1. installs llmfit, nginx (self-signed), Ollama, LibreChat and one model from a generated script, on an empty machine; checks the health of the four components, the API (401 without the key, 200 with it), the site (no key), the endpoint seen by LibreChat, the open registration, a login, a chat through the API and **a conversation through LibreChat** (see [below](#the-conversation-through-librechat); a message holding a marker is written before the update and read back from the conversations of the account after it; the same check follows the update, the reboot, steps 4 and 5 and `install --defaults`);
1b. **update** (step 1b of the script, run on 2026-12-11): a second package is installed by the scripts of a new generation, first without `--upgrade` (the components stay, the state, secrets, certificate and start times are the same) then with it (the models, the account and the secrets are kept, the answer of the model still comes through the API); the model answers a conversation through LibreChat after each of the two runs; the script of the old generation, run once more, stops with exit 1 and changes nothing; the new scripts a second time change nothing;
2. runs the same script again: nothing changes;
2b. **wrong options** (run on 2026-12-30, [spec](../../docs/spec-cli-options.md)): misplaced, unknown, repeated or useless options, on the CLI and on a component script run on its own, exit 2; `uninstall --all --dry-run` exits 0; the state, secrets, certificate, start times, containers and proxy configuration are unchanged;
3. reboots the VM: the stack is back by itself, the account is still there, the model answers a conversation through LibreChat;
3b. **the `service` commands** (run on 2026-12-30, [test plan](../../docs/spec-service-commands.md#test-plan)): the refusal to stop the proxy, then the engine, while LibreChat runs, and the stop of the engine with `--force`; `stop --all` (units inactive, `status` exit 6, nothing on 443) and `start --all`; `disable --all` then a reboot (no LibreChat container comes back); `enable --all --now` then a reboot (everything is back); `install` and the generated script start stopped components again;
4. **installs LibreChat again** (with the `--keep-options` part, run on 2026-12-11): it moves to other ports (3090, its database 27018) and the site follows, and the conversation goes through the new port; without `--keep-options`, `--dry-run` names both ports as going back to their default and changes nothing; then the registration is closed with `--keep-options`: no option is announced as going back, the state keeps both ports, only the `api` container is recreated, new accounts get 403, the existing one still logs in and the conversation still works;
5. uninstalls LibreChat and installs it again (its default ports again, its state went with it): the database, its password and the account survive, `add` links the model again and the model answers a conversation through LibreChat;
5b. **the port and the address of Ollama** (run on 2026-12-11): `install engine ollama --port 11500 --bind 0.0.0.0` restarts the service, which listens on every address on 11500 and no longer on 11434, keeps the model and stays healthy; the `--dry-run` and the install print the warning that the model is wired to the old address (decided: a warning, no repoint), and the chain still names the old one: the upstream of the proxy and the endpoint of LibreChat keep the URL `add` wrote, and the API gets no answer ([TODO](../../TODO/ollama-repoint-chain-after-new-port.md)). **No conversation through LibreChat is asserted here**: the model does not answer through the chain after a new port;
5c. **remove a model** (run on 2026-12-11): `remove` takes the model out of LibreChat (its endpoint, the list LibreChat gives the account, and the chat route gets no reply for it: the absence is asserted, not an answer), the proxy (its upstream, a 404 on its path) and the engine (its list, its state, its files); the four components stay healthy, and the engine, the API (401 without the key, 200 with it), the site and the account still answer;
5d. **plans, flags and keys** (run on 2026-12-19): `add --dry-run`, `--engine`, `--chat-interface`, `remove-endpoint`, `remove --all`, `rotate-key --api-key-file`; and (run on 2026-12-30) the `URL` column and `urls` of `status --json`, all `local` with the name `localhost` this stack uses;
6. makes an install fail its health check: exit 6, no state, a pending manifest that `status` reports and `uninstall` cleans, then a normal install resumes;
7. `uninstall --all --purge`: no state, file, unit, nginx configuration, container, volume, image, binary, user or listening port of the project is left (the ports of steps 4 and 5b included).
8. `install --defaults` on the emptied machine: the default stack and the default model (`default-models.conf`), linked and served through the API and through a conversation through LibreChat (the account is registered again, the database went with step 7); the first URL of the proxy and of the chat interface is `public` and answers (run on 2026-12-30); the same command again changes nothing; a last `uninstall --all --purge` leaves nothing.

It leaves the VM empty (`uninstall --all --purge`), unless `--keep` or a failure, so that you can look. The model is `llama3.2:1b` (`ECSAI_TEST_MODEL` to change it; llmfit must know it and it must fit the VM, 4.5 GB free).

It takes about 25 minutes the first time (the image, Docker, Ollama and the three images of LibreChat are downloaded) and 10 when the image is cached.

## The rename from rc4: `rename.sh`

```text
tests/integration/rename.sh [--keep]
```

On the VM of `vm.sh`, with the tag `v0.1.0-rc4` in the clone: rc4 installs its stack (component `librechat`), the generated script of this tree then upgrades it and must stop for LibreChat (exit 4) without a second LibreChat and without touching the old one; then the way out of the message is followed (the previous package uninstalls `librechat`, then the upgrade) ([decision](../../docs/decision-readable-names.md)). Run on 2026-12-30.

## The scenario of several VMs: `multi-vm.sh`

```text
tests/integration/multi-vm.sh [--keep]
```

The inference engine and the web interface on **two** VMs (`ecsai-engine` and `ecsai-web`, created if absent, on one network `ecsai-net` so that they reach each other), the topology of [rc4](../../docs/rc4.md#goal) and the case of [spec: several VMs](../../docs/spec-multi-vm.md): one engine VM, linked from one web VM. Its settings: `ECSAI_ENGINE_VM` and `ECSAI_WEB_VM` (the names), `ECSAI_ENGINE_MEMORY` (4096 MB), `ECSAI_WEB_MEMORY` (3072 MB), `ECSAI_ENGINE_DISK` (20 GB), `ECSAI_WEB_DISK` (24 GB, LibreChat needs 12 GB free for its images), and `ECSAI_TEST_MODEL` as for the first scenario. The two machines need about 7 GB of RAM together.

The web VM gets **two endpoints** to the same model of the engine VM: the one of the link script, as the next steps say, and a second one added by hand with `add-endpoint`, so that the commands typed by hand stay tested (`add-endpoint`, then `relink --endpoint`) without a third VM.

With assertions (`ok` / `FAIL`, exit 1 if anything fails; 226 passed, 0 failed on 2026-12-30):

0. one configuration names the two VMs (llmfit, nginx, Ollama and the model on the engine VM, nginx and LibreChat on the web VM) and links the web VM to the engine VM: it is valid, and its validation gives the four steps left to do (the install scripts, the network, the copy of the link file, the link script) and the warning that the address of the engine VM is not known yet;
1. the install scripts (phase 1) of the two VMs, run by **`easy-cs-ai deliver --phase 1`** from a hosts document that gives their addresses, out of **one generation** (`vm.sh run --generate-only`, the package offered by `vm.sh serve`); both are reported done, and the run folder and the transient unit are gone from each VM: each VM is healthy, nothing of the other VM is on it, the header of each script says its VM, and LibreChat comes up with no model in its list;
2. the link file written by the install script of the engine VM, copied to the machine that runs the test (mode 600 on the VM, the generation of the scripts, the model and the link it holds; the host of the URL is one the certificate covers, an address of the VM is among them; when the name of the engine VM is not known to the DNS of the network, which is the case on the libvirt network of the test, the address replaces the host and is given to the link script with `--host`), then the network step checked from the web VM (401 without the key, 200 with it, the self-signed certificate refused without its copy);
3. the link: **`deliver --phase 2`** carries the link file and runs the **link script** (no key printed or logged, no link file left, and a second run recreates nothing), which names the endpoint `web-ollama-<model>` and marks it `link-script` (read with `list-endpoints`); then a second endpoint, `engine-llm`, by hand with `add-endpoint`, the key and the certificate, which leaves the first one unchanged and is not marked. For each endpoint, LibreChat lists it, its key is a secret of its own (mode 600, nowhere else), the api container, with the key from its environment and the certificate from its bundle, gets a message answered by the engine VM (without the bundle the certificate is refused), and **a conversation through LibreChat**: the test account sends a message through the chat route of LibreChat and the model answers it (see [below](#the-conversation-through-librechat));
3b. **update** (step 4 of the script, run on 2026-12-11): the same as `lifecycle.sh` 1b on the two VMs, the engine VM first, then the new link file taken by the link script, which leaves the endpoint added by hand; the model answers a conversation through LibreChat on both endpoints;
4. the two scripts again change nothing (the same files, keys and certificates included, on both VMs), and both endpoints survive: the model still answers through the api container and through LibreChat on each;
5. **rotate** (step 6 of the script, run on 2026-12-11): `rotate-key` on the engine VM (the old key gets a 401, the new one a 200, the link file holds the new key), `export-link --refresh` (generation and links kept), `show-certificate` against the certificate of the link file; both endpoints stop answering (a 401 from the api container, no reply in a conversation through LibreChat), then, with the link file copied to the web VM, `relink` (the endpoint of the link script, a link of the file) and `relink --endpoint engine-llm=<model>` (the endpoint added by hand, which the file does not know); each keeps who made it, LibreChat answers again on both, a second `relink` changes nothing, and the folder of the generation is the same (no script generated again);
6. **replace** (step 7, run on 2026-12-11): the engine VM is destroyed and created again, the install script of the same generation runs on it (a new key, a new certificate, the same generation in its link file), both endpoints of the web VM are relinked with its link file and answer again through LibreChat, with no script generated again;
6b. **the options of the maintenance commands** (run on 2026-12-18): before each of the two relinks above, `relink --dry-run` (the plan says whether the key and the certificate changed, nothing moves: no file, no new api container); then step 7b: `add-endpoint --dry-run` (the same url, key and certificate: `changed: false`; another key: the key `changed`), `relink --endpoint <endpoint added by hand> --as engine-renamed` (one recreation of the api container, the old name and its key gone, the new one answers through LibreChat), then `add-endpoint --replaces engine-renamed` (the original name is back, the replaced endpoint and its key gone);
7. `uninstall --all --purge` on both VMs leaves nothing of the project, the link file included.

It leaves both machines empty, unless `--keep` or a failure. With three VMs, as it was until rc4, it took about an hour the first time (the VM images, Docker, Ollama, the model and, twice, the three images of LibreChat) and 20 minutes when everything was cached; with two, LibreChat is installed once, and the conversations add a few minutes: not measured yet.

### The conversation through LibreChat

Run on a VM on 2026-12-11, by `multi-vm.sh` and `lifecycle.sh`: the check asked by [rc4](../../docs/rc4.md#decisions-of-the-review) (an account of test, the chat route of LibreChat, a reply from the engine, no browser). It is one helper, `lib/libre-chat-chat.sh` (`libre_chat_conversation`, which takes the port of LibreChat, the endpoint, the model and the account), sourced by `multi-vm.sh` (web VM, port 3080) and by `lifecycle.sh` (the port LibreChat listens on at that step: 3090 in step 4). It follows the routes of **LibreChat 0.8.7**, the version `libre-chat.sh` pins, read in its source: another `--version` of LibreChat may need the check to follow its own routes. On the web VM, against LibreChat on its loopback port (`127.0.0.1:3080`):

1. the test account logs in (`POST /api/auth/login`, the token of the answer goes in `Authorization: Bearer`);
2. the message goes to the chat route, as the web page sends it: `POST /api/agents/chat/<endpoint>` with the user message (`text`, `messageId`, `parentMessageId` `00000000-0000-0000-0000-000000000000`, no `conversationId`), the `endpoint`, `endpointType: "custom"` and the `model`. A custom endpoint is served by an ephemeral agent. The answer comes at once, `{ "streamId", "conversationId", "status": "started" }`: the generation runs on the server, apart from the connection;
3. the SSE stream of the generation is followed until its final event (`GET /api/agents/chat/stream/<streamId>`, 300 seconds at most); a generation already over answers 404 there, which is not a failure;
4. the conversation is read back (`GET /api/messages/<conversationId>`, saved before the final event): it must hold a reply of the model with text and **no error part**. An error of the engine (a refused key, a refused certificate) does not fail the request: LibreChat stores it as an error part of the reply, which is what the scenario checks after `rotate` and after `replace`, before `relink`.

Every request sends a browser `User-Agent`: the routes of `/api/agents` refuse a client that is not a browser (middleware `uaParser`, answer `{"message":"Illegal request"}`), which the first run found. The password goes on the standard input of `curl`, never on a command line. The call of the api container to the engine (`chat_from_container`) is kept beside it: when the conversation fails and that call answers, the fault is in LibreChat, not in the link.

## The scenario of the certificates: `certificates.sh`

```text
tests/integration/certificates.sh [--keep] [provided|letsencrypt|all]
```

> **Status: run once on an Ubuntu 24.04 VM (libvirt under WSL2), 65 checks, 0 failed** (4 December 2026, after fixing the scenario itself in earlier runs: the Pebble download, the Pebble restart and the stale certbot account). Run again on 2026-12-12 on `origin/main` after #81 to #84 (an LF copy made with `git archive`): **65 passed, 0 failed**, exit 0, `apt-get install certbot` succeeds (the log of the host holds the output of the script only: it does not show whether dpkg asked about `/etc/letsencrypt/cli.ini`, the question that made the install fail before #83 is known from the log of the VM). Run again on 2026-12-30 (branch `0.2.0`): 65 passed, 0 failed. That is three runs on one machine, not a release gate yet. The Let's Encrypt part ran against Pebble only, see below.

Only the proxy is installed (no engine, no chat interface) on the VM of `vm.sh`: the health path of nginx answers 401 without the API key and 200 with it. With assertions (`ok` / `FAIL`, exit 1 if anything fails):

**`provided`**: a test CA and a certificate for `provided.test` signed by it are made on the VM (the VM does not trust that CA, as with a customer's internal CA).

1. a generated script installs it with `tls-cert` and `tls-key` (`{ "file": … }`): the certificate is copied as given, the key too (mode 600), the state says `provided` and holds no key; nginx serves that very certificate (SHA-256 fingerprint); 401 without the API key and 200 with it, the certificate verified against the test CA; a client without that CA refuses it;
2. the same script again changes nothing; `install --tls provided` without files keeps the installed certificate;
3. the refusals, exit 2 and nothing changed: an expired certificate, a key that is not the certificate's, an encrypted key, a key readable by everyone, a certificate without its key, a certificate option with another strategy;
4. a new pair replaces the first (the key on stdin), then a pair with the key in the environment;
5. `--tls self-signed` replaces the certificate; `uninstall --all --purge` leaves nothing.

**`letsencrypt`**: needs a public domain name that points to the VM, which a test does not have, so the **mechanics** are run against [Pebble](https://github.com/letsencrypt/pebble), the ACME test server of Let's Encrypt, started on the VM (the binary is downloaded from its GitHub releases, `ECSAI_PEBBLE_URL` to change it; no checksum is published). The name `le.test` resolves to the loopback through `/etc/hosts`, and `/etc/letsencrypt/cli.ini` points certbot to Pebble. The real `certbot` and the real HTTP-01 challenge on port 80 are used.

1. the usage errors (no explicit name, an address, the terms not accepted) are exit 2 with nothing written;
2. a generated script installs the proxy: certbot gets a certificate through the challenge server, nginx serves certbot's own files, 301 on port 80, 401/200 on HTTPS verified by the system trust store (Pebble's root is added to it), the renewal is configured (deploy hook) and `certbot renew --dry-run` succeeds;
3. the same script again does not ask for a second certificate;
4. with Pebble stopped the install fails with exit 5 and no certificate and no state are left: **no silent downgrade** to a self-signed certificate;
5. `uninstall` keeps the certificate and removes the challenge server, a new install reuses it, `uninstall --all --purge` removes everything.

### What the Let's Encrypt part does not prove

Pebble is not Let's Encrypt. What is **not** tested, and has not been run by anyone:

- that the staging or production ACME server issues a certificate for a real domain (DNS, port 80 reachable from the Internet, rate limits);
- a renewal on a real expiry date by certbot's timer (only `renew --dry-run` runs, against Pebble);
- a domain with an AAAA record only (the challenge server listens on IPv4, see the [open questions](../../docs/decision-nginx-certificates.md#open-questions)).

The script has no option to choose the ACME server. To try the **staging** server of Let's Encrypt (its certificates are not trusted, but its rate limits are generous) on a VM that has a real name and port 80 open, put `server = https://acme-staging-v02.api.letsencrypt.org/directory` in `/etc/letsencrypt/cli.ini` before the install, then `sudo easy-cs-ai install proxy nginx --tls letsencrypt --server-name <name> --tls-accept-terms`. Only the first check of the health probe is expected to fail (the staging root is not in the trust store): that is the point of the exercise, to see certbot, the challenge and the reload work. Delete the staging certificate (`certbot delete --cert-name <name>`) before a real request. This manual procedure has not been run either.

## The same scenario on Debian: `debian.sh` (written, not run)

```text
tests/integration/debian.sh [12|13] [--keep]
```

`lifecycle.sh` on a VM made from the Debian 12 (default) or 13 cloud image (`ECSAI_VM_DISTRO=debian-12|debian-13`, which `vm.sh` reads; the VM is named `ecsai-debian-<release>`). Debian publishes SHA512SUMS, `vm.sh` checks whichever sum the distribution publishes (`ECSAI_VM_IMAGE_BASE`, `_FILE` and `_SUMS` replace the image of the preset). The assertions are those of `lifecycle.sh`, which also checks that the VM is the distribution asked for and that Docker's apt source points to its repository. **It has never been run**: expect to correct it the first time (image URLs, a missing package in the cloud image, a timing).

## vLLM on a GPU: `vllm-gpu.sh` (written, not run)

```text
ECSAI_VM_GPU=0000:01:00.0,0000:01:00.1 tests/integration/vllm-gpu.sh [--keep]   # a VM of ours gets the GPU
ECSAI_VM_REMOTE=user@host              tests/integration/vllm-gpu.sh [--keep]   # a machine that has one
```

The vLLM script has only been unit-tested (`tests/unit/vllm.bats`, a fake GPU): this scenario is what runs it for real, and it answers the open questions of [decision: vLLM install](../../docs/decision-vllm-install.md#open-questions) with measures. **It has never been run** (no GPU was available when it was written): expect to correct it the first time (a timing, a message, a package), then fix this section, the header of the script, the decision and [TODO](../../TODO/verify-vllm-install.md).

**The machine** needs an NVIDIA GPU with at least 8 GB (the models are 0.5 B and 135 M parameters, but two instances share the GPU) and a fresh Ubuntu 24.04 with systemd, 16 GB of RAM, 80 GB of disk (the Python environment with PyTorch and CUDA is several GB, LibreChat's images 12 GB). Two ways to get one:

- **A cloud or physical machine you already have** (`ECSAI_VM_REMOTE=user@host`, with `ECSAI_VM_REMOTE_PORT` and `ECSAI_VM_REMOTE_KEY` if needed): the simplest, and the way to go on a cloud GPU instance, which is rented for the duration of the run (about an hour the first time). The user needs passwordless `sudo`. `vm.sh ssh`, `run` and `status` work on it, and nothing creates, stops or destroys it, so **use a throw-away machine**: the scenario ends with `uninstall --all --purge`, but it also reboots the machine and may install the NVIDIA driver.
- **A VM of ours with the GPU of this host** (`ECSAI_VM_GPU`, PCI passthrough by VFIO): the host needs the IOMMU on (`intel_iommu=on` or `amd_iommu=on`), the GPU and its audio function (`lspci -nn | grep -i nvidia`) bound to `vfio-pci` and not used by the host's display, and libvirt with enough locked memory. A GPU that the host uses for its screen cannot be handed over. `vm.sh create` adds one `--host-device` per address, and the VM is sized at 16 GB, 8 vCPU and 80 GB (`ECSAI_VM_MEMORY`, `ECSAI_VM_VCPUS`, `ECSAI_VM_DISK`).

The NVIDIA **driver** is a prerequisite of vLLM that the project does not install: when `nvidia-smi` does not answer, the scenario installs the server driver with `ubuntu-drivers install --gpgpu` and reboots, as a step of the test, not of the product. If it cannot, it stops (exit 2) and says so.

The models are small and not gated, so no token is needed: `ECSAI_VLLM_MODEL` (default `Qwen/Qwen2.5-0.5B-Instruct`) and `ECSAI_VLLM_MODEL2` (`HuggingFaceTB/SmolLM2-135M-Instruct`).

With assertions (`ok` / `FAIL`, exit 1 if anything fails):

0. the GPU is there and answers `nvidia-smi` (its name, memory, driver and the OS are recorded);
1. one generated script installs llmfit, nginx, vLLM, LibreChat and one model: the four components are healthy, the instance `vllm@<model>.service` runs as the `vllm` user, holds a process on the GPU, answers `/health`, lists the model under its own name and **answers a chat**, sent to it, through the proxy (401 without the key, 200 with it) and listed by LibreChat; the state holds the port, the wiring and no component-level endpoint;
2. a second model is refused (exit 4) while the first holds 90 % of the GPU, and nothing is left of the attempt;
3. the same script again changes nothing and does not restart the instance;
4. a reboot: the driver and the instance come back by themselves and answer;
5. a model that cannot be loaded makes `add-model` fail with exit 6 after `--health-timeout`, with no state, instance file or unit left, the first model untouched;
6. **two models on one GPU**: the first model removed, then both added with `--gpu-memory-percent 40`, both healthy on the ports 8001 and 8002, both answering, two processes on the GPU; the second removed, its port closed;
7. `uninstall --all --purge` leaves nothing of the project (state, files, units, environment, user, nginx, containers, GPU processes, ports); the driver stays.

It also **prints measures** to put in the decision: the version of vLLM and the Python of the environment, the size of `/opt/vllm` (the disk preflight asks 12 GB free), the size of the model files, the groups of the `vllm` user and the permissions of `/dev/nvidia*` (does it need `video` or `render`?), the GPU memory used by one and by two instances, and the seconds from the start to `/health` (the timeout is 600). They are also written to `$ECSAI_VM_DIR/vllm-gpu-report.txt`.

Gaps found while writing it, not covered by the scenario: the **options of a model in a configuration** (`options` of a `models` entry, such as `gpu-memory-percent`) are validated but not yet passed by `apply` to `add-model`, so a configuration always gets the default 90 %; the scenario therefore sets the share on the command line (step 6). Gated models (a Hugging Face token) are not supported by the script.

## What it does not cover

Debian (written, not run, see above), Let's Encrypt itself (staging or production; the [certificates scenario](#the-scenario-of-the-certificates-certificatessh) ran `provided` and, against Pebble only, `letsencrypt`), a GPU and vLLM (written, not run, see above), an install killed by a signal in the middle of a phase, and a chat in a browser (the browser of a developer machine refuses the self-signed certificate; the API-level chat is checked instead), and, in the several-VM scenario, an engine VM shown on more than one web VM (rc4 is one engine VM and one web VM; the scenario ran on three VMs until then), the conversation through LibreChat on a real VM, in either scenario (written, not run, see [above](#the-conversation-through-librechat)), a conversation after a new port of Ollama (step 5b of `lifecycle.sh`: the model does not answer through the chain, the install warns), a test of the helper itself (no bats test), a conversation kept across an update (a new one is sent each time), an address of the engine VM that changes after the install, and a name of the engine VM that a DNS resolves (the test uses the address of the VM, which its certificate covers).

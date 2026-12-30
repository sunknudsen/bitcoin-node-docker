# Security model

This document describes what bitcoin-node-docker protects against and how each safeguard works.

Safeguards reduce what compromised container can do but do not guarantee containment: known limits are documented below and others likely exist.

## Threat model

Bitcoin node runs services that process data from untrusted peers (Bitcoin Core, Electrs and Tor). Assume any of these services can be compromised by remote peer or by malicious release.

Goals are to:

- Prevent Bitcoin Core from connecting to peers directly, so IP address of node is only known to Tor network or Mullvad
- Prevent Electrum from revealing addresses or transactions to third-party servers
- Prevent compromised container from reaching macOS host, local network or other containers beyond what is required
- Prevent compromised container from running commands on macOS host
- Prevent dataset, onion service key and Tor state from being read from external volume once it is ejected (data is encrypted at rest)
- Prevent cloned volume from revealing balances, transactions, peers or onion service of whoever cloned it or user of Mac used to clone it

Protecting funds is not a goal: Bitcoin Core wallet is disabled and keys are expected to be stored on hardware wallet (also known as signing device) connected to Electrum on host.

## Boundaries

| Boundary | What it provides |
| --- | --- |
| Colima virtual machine (dedicated `bitcoin-node` profile) | Containers share Linux kernel with virtual machine, not with macOS. Virtual machine has no access to host directories (`mounts: null`) and lives on external volume (`COLIMA_HOME`). |
| Containers | Run as non-root users (user and group 1001) with all capabilities dropped (`cap_drop: ALL`), privilege escalation disabled (`no-new-privileges:true`) and read-only root filesystem (`read_only: true`). Docker socket is not mounted. |
| Docker volumes | `bitcoind`, `electrs` and `tor` volumes hold Bitcoin Core data directory (which includes blockchain dataset), Electrs index and Tor state and persist across runs. `bitcoind-cookie` volume holds RPC cookie and `tor-hostname` volume holds address of onion service, which is all services share. No host directories are mounted in containers. |
| External APFS (Encrypted) volume | Holds virtual machine disk (and therefore Docker volumes), encrypted at rest when ejected. |

### Two escapes to reach host

Reaching macOS takes two independent escapes: first from container to virtual machine (Linux kernel or container runtime vulnerability), then from virtual machine to host (vulnerability in Apple Virtualization framework or in Lima or Colima components running on host, for example networking).

First escape alone is already significant: with root in virtual machine, attacker can alter firewall rules (and have Bitcoin Core connect to peers directly), connect to host and local network (firewall rules only apply to traffic forwarded from containers) and access all Docker volumes (including Tor state, which holds onion service key).

Given virtual machine has no access to host directories, first escape does not reach any file on host.

Neither escape is needed for what containers can do by design (Tor reaches Internet and output of containers is shown in terminal), see [known residual risks](#known-residual-risks).

## Containment decisions

Colima:

- Dedicated `bitcoin-node` profile so virtual machine is not shared with other Docker workloads
- Virtual machine runs using Apple Virtualization framework (`vmType: vz`), which `utilities/run.sh` checks both in `colima.yaml` and on running virtual machine
- Virtual machine runs without access to host directories (`mounts: null`), which `utilities/run.sh` checks both in `colima.yaml` and on running virtual machine, along with version of Colima (0.10.0 or later is required)
- Virtual machine does not emulate foreign architectures (`binfmt: false` in `colima.yaml.sample`), which `utilities/run.sh` does not check
- Virtual machine is not set as active Docker context (`autoActivate: false` in `colima.yaml.sample`, which `utilities/run.sh` does not check), so `docker` commands run in other terminals only reach it when `DOCKER_HOST` is set
- Colima is stopped before each start so virtual machine always runs using current `colima.yaml`
- Firewall rules provisioned in virtual machine restrict what each container can connect to (see [firewall](#firewall-restricts-each-container))
- Security updates are installed in virtual machine in background and Docker is updated using `colima update` (see [virtual machine is kept updated](#virtual-machine-is-kept-updated))
- Colima is stopped whenever `utilities/run.sh` exits after starting it (node stopped, failure or interrupt). External volume is ejected too, unless Colima failed to start, check made on running virtual machine failed or Colima cannot be stopped (which `utilities/run.sh` reports)

Docker Compose:

- Containers run as non-root users with `cap_drop: ALL`, `no-new-privileges:true` and `read_only: true`
- Containers run as user and group 1001 (set by images) given group 1000 is group of virtual machine login account (process that escapes container without becoming root would otherwise share that group)
- Images are never pulled from registry (`pull_policy: never`), so images built from verified releases cannot be replaced by images published under same name
- Images are rebuilt after every upgrade (see [stale images are refused](#stale-images-are-refused))
- Containers use fixed addresses on `private` network (`172.18.0.0/24`) so firewall rules can match them
- Communication between containers is disabled on `private` network (`enable_icc` set to `false`), so only connections accepted by firewall rules go through
- Containers are not restarted by Docker (`restart: "no"`), so they only run once `utilities/run.sh` has checked firewall rules, addresses and images (they would otherwise start whenever virtual machine starts, before these checks) and service that exits stays stopped until node is restarted
- Only `tor` is attached to `default` network
- Only Electrs port is published, bound to `127.0.0.1` (`127.0.0.1:50001:50001`)
- Logging is disabled (`driver: none`), Bitcoin Core does not write debug log (`-nodebuglogfile`) and database of Electrs writes its log to memory (`--db-log-dir` set to `tmpfs` capped at 16 MB, given log cannot be disabled), so no logs are kept
- Docker socket is not mounted

Scripts:

- Scripts stop at first failed command (`errexit` and `pipefail`), so node does not run when check or step fails

Left at defaults (not hardened):

- Docker default seccomp and AppArmor profiles apply (no custom profiles)
- `private` network is not marked internal: isolation from Internet is enforced by firewall rules, not by Docker network settings
- Images are built from `debian:trixie-slim` and `rust:slim-trixie`, which are not pinned by digest
- Internet access of `tor` is not restricted (see [known residual risks](#known-residual-risks))

## Safeguards

### External volume is mounted at exact path

Without safeguard, node could run from internal disk: when path of external volume is taken (for example by folder Colima created while volume was ejected), macOS mounts volume at path that ends with number and path given to scripts points to that folder instead.

`utilities/run.sh`, `utilities/update-colima-config.sh` and `utilities/clone.sh` refuse to run unless volume is mounted at exact path they are given.

`utilities/run.sh` and `utilities/clone.sh` also require APFS (Encrypted) volume, so what volume holds (dataset, onion service key and Tor state) is encrypted at rest once volume is ejected.

Limits:

- **Commands run by user**: `colima` commands found in [README](../README.md) are not covered, so running them while volume is ejected creates such folder (which scripts then refuse)

### Firewall restricts each container

Without safeguard, compromised container could connect to services listening on host (including those bound to localhost, through virtual machine gateway) and on local network, to other containers and (for Bitcoin Core and Electrs) to Internet, which would reveal IP address of node to peers.

Firewall rules (nftables, provisioned by Colima using `provision` in `colima.yaml`, see `colima.yaml.sample`) are enforced by virtual machine on traffic forwarded from containers.

Containers attached to `private` network (`172.18.0.0/24`):

- Replies to established connections are accepted
- `tor` (`172.18.0.2`) can only connect to `bitcoin-core` (`172.18.0.3`, port 8334), which is how inbound connections received by onion service reach Bitcoin Core
- `bitcoin-core` (`172.18.0.3`) can only connect to SOCKS port of `tor` (`172.18.0.2`, port 9050) or, when using Mullvad profile, to Mullvad SOCKS5 proxy (`10.64.0.1`, port 1080)
- `electrs` (`172.18.0.4`) can only connect to `bitcoin-core` (`172.18.0.3`, ports 8332 and 8333)
- Everything else is dropped

`tor` reaches Internet through `default` network (`172.19.0.0/24`):

- Traffic to private (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`), link-local (`169.254.0.0/16`) and carrier-grade NAT (`100.64.0.0/10`) ranges is dropped, so it cannot connect to host or local network

Image builds (which run code of packages and dependencies) reach Internet through default Docker bridge (`docker0`):

- Replies to established connections are accepted
- DNS (port 53) to resolver provided by Colima (`192.168.5.1`) is accepted
- Other traffic to same ranges is dropped, so build steps cannot connect to host or local network

All IPv6 traffic forwarded by virtual machine is dropped.

Rules of `private` network are an allowlist: when Tor is not running or Mullvad is disconnected, Bitcoin Core has no connectivity instead of connecting to peers directly (unless device on local network uses address of Mullvad proxy).

Rules live in virtual machine, outside containers, which run without capabilities and cannot alter them. `utilities/run.sh` rewrites destination allowed for `bitcoin-core` in `colima.yaml` based on profile (Tor or Mullvad), checks that rules are found in `colima.yaml` before starting Colima and that rules are enforced by virtual machine afterwards and refuses to run otherwise.

Traffic between containers attached to same network is bridged (not routed) by virtual machine, so rules only apply to it when `br_netfilter` kernel module is loaded and `net.bridge.bridge-nf-call-iptables` and `net.bridge.bridge-nf-call-ip6tables` are enabled, which provision script does before adding rules. `utilities/run.sh` checks both in `colima.yaml` and in virtual machine. Without them, containers attached to `private` network can connect to each other regardless of rules.

As failsafe, communication between containers is disabled by Docker on `private` network (`com.docker.network.bridge.enable_icc` set to `false` in `docker-compose.yml`): Docker drops traffic between containers that firewall rules do not accept (rules are evaluated first), so only connections listed above go through should final drop rule be missing. `utilities/run.sh` creates network before starting services and refuses to run unless option is set.

Limits:

- **Internet access of Tor**: `tor` reaches Internet through `default` network, which is not restricted (see [known residual risks](#known-residual-risks))
- **Addresses**: rules match addresses of containers (not containers), so `utilities/run.sh` refuses to run unless containers are configured to use their fixed address (container attached to `private` network without it is assigned first available address, which may be address of another container)
- **Inbound connections**: `tor` can connect to port 8334 of `bitcoin-core` whatever profile is used, although only `bitcoin-core-over-tor` profile listens on that port (connections are refused otherwise)
- **Other address ranges**: host or local network using addresses outside ranges dropped for `tor` and image builds (for example public addresses) is not covered
- **Resolver address**: address is set by Colima, so name resolution fails when building images if it changes (compare with `nameserver` in `/etc/resolv.conf` of virtual machine)
- **Other Docker networks**: rules match `private` and `default` networks and default Docker bridge, so IPv4 traffic of containers attached to other networks is not covered
- **Services on virtual machine**: rules apply to traffic forwarded by virtual machine, so services listening on it are not covered
- **Check**: check matches jump rules, accept rules of each container and drop rules only (rules accepting replies and DNS are not checked, nor are order of rules or rules added to those expected)

### Bitcoin Core traffic is routed over Tor or Mullvad

Without safeguard, Bitcoin Core would connect to peers directly, which would reveal IP address of node to peers and to those observing network.

- Tor profiles: `-onlynet=onion` and `-onion=172.18.0.2:9050`, with inbound connections over onion service (`-bind=172.18.0.3:8334=onion` and `-externalip`) or outbound-only
- Mullvad profile: `-onlynet=ipv4` and `-proxy=10.64.0.1:1080`, which is address of Mullvad SOCKS5 proxy
- `-discover=0` and `-natpmp=0` so node does not discover or advertise its own address or open ports on router
- Tor only accepts SOCKS connections from `bitcoin-core` (`SocksPolicy accept 172.18.0.3, reject *`)
- Onion service is hosted by Tor (`HiddenServiceDir` and `HiddenServicePort` in `services/tor/torrc`) and control port of Tor is disabled, so Bitcoin Core cannot change configuration of Tor (which could have Tor connect to server of attacker or run programs) and onion service key is kept in Tor state, which Bitcoin Core cannot read
- Address of onion service is copied to `tor-hostname` volume, which holds nothing else and which only profile that accepts inbound connections mounts (read-only), so Bitcoin Core can advertise it

Limits:

- **Settings**: settings are applied by Bitcoin Core and Tor themselves, so compromised service can ignore them, which is why firewall rules enforce same restrictions (see [firewall](#firewall-restricts-each-container))
- **Mullvad disconnected**: `10.64.0.1` is private address, so when Mullvad is disconnected, device using that address on local network would receive Bitcoin Core traffic (connect Mullvad before running node)
- **Onion service of outbound-only profile**: Tor hosts onion service whatever Tor profile is used, although its address is only advertised (and its connections only accepted) when using `bitcoin-core-over-tor` profile
- **Address of onion service**: Bitcoin Core refuses to start unless address found in `tor-hostname` volume is formatted as onion service address, but compromised `tor` container can write another such address, which Bitcoin Core would then advertise

### Electrum only connects to local node

Without safeguard, Electrum would connect to third-party servers, which would reveal addresses and transactions of wallet to them.

- Electrs is only reachable on `127.0.0.1:50001` on host
- `electrum/run.sh` starts Electrum using `--oneserver` and `--server 127.0.0.1:50001:t` so addresses and transactions are never sent to third-party Electrum servers
- Electrum wallet is stored on RAM disk, which is ejected whenever `electrum/run.sh` exits (including when Electrum fails or script is interrupted), so wallet does not persist on host
- `electrum/run.sh` refuses to run when path RAM disk is mounted at (`/Volumes/tmp`) is taken and unless RAM disk is mounted at that exact path, so wallet cannot be stored elsewhere

Limits:

- **Other Electrum data**: only wallet is stored on RAM disk, so what Electrum stores elsewhere (for example its configuration) persists on host
- **Other Electrum features**: `--oneserver` only covers Electrum servers, so features that connect elsewhere (for example block explorer links, Lightning, swaps and plugins) are not covered
- **Compromised Electrs**: Electrs sees every address Electrum asks about, so compromised `electrs` container can hide transactions from Electrum (which has no other server to compare with) and can reveal addresses without Internet access by encoding them in transactions it broadcasts
- **Electrum started otherwise**: safeguard only applies when Electrum is started using `electrum/run.sh`

### Wallet is disabled and RPC is restricted

Without safeguard, node would hold keys and any container able to connect to RPC could control it.

- Bitcoin Core wallet is disabled (`-disablewallet=1`), so node holds no keys
- RPC is bound to `172.18.0.3:8332`, restricted to `private` network (`-rpcallowip=172.18.0.0/24`) and uses cookie authentication
- Bitcoin Core writes cookie to `bitcoind-cookie` volume (`-rpccookiefile`), which holds nothing else and which Electrs mounts read-only, so Electrs cannot read Bitcoin Core data directory (which holds peers)
- Cookie is restricted to methods Electrs uses plus `getpeerinfo` (`-rpcwhitelist`), so it cannot be used to stop Bitcoin Core, change or ban its peers, mark blocks as invalid or write files to its data directory

Limits:

- **Electrs**: compromised `electrs` container can use methods cookie is restricted to, so it can read chain data, address of onion service and connected peers, broadcast transactions and put load on Bitcoin Core
- **Other uses of cookie**: restriction applies to anything that uses cookie, including `bitcoin-cli` run in container
- **Electrs upgrades**: methods are those used by Electrs v0.11.1 and v0.12.1, so list has to be checked when upgrading Electrs (Electrs fails when method it uses is missing)

### Releases are verified

Without safeguard, tampered release could be installed in images.

- Bitcoin Core: signatures of `SHA256SUMS` are verified using builder keys from [guix.sigs](https://github.com/bitcoin-core/guix.sigs), at least two of three builders whose fingerprints are expected (`achow101`, `fanquake` and `Sjors`, named as in guix.sigs) have to be among signers (build fails otherwise, and when any signature is bad, while signatures of signers whose key is not found are ignored) and archive checksum is verified
- Electrs: built from source at version tag using `cargo build --locked`, after signature of tag is verified using SSH key of its author (build fails when tag is not signed using that key or is tag of another version)
- Tor: installed from Tor Project package repository using its signing key, whose fingerprint is compared to expected one (build fails when downloaded key file holds any other key)
- Downloads: releases, keys and repositories are only downloaded using HTTPS (Debian packages are downloaded using HTTP and verified by package manager)

Limits:

- **Builder keys**: expected fingerprints are set in `services/bitcoin-core/Dockerfile`, so they have to be updated when fewer than two of these builders sign release or when builder replaces key
- **Electrs signing key**: expected key is set in `services/electrs/Dockerfile`, so it has to be updated when author of Electrs replaces it, and versions older than v0.11.1 (signed using PGP key) cannot be built
- **Tor signing key**: expected fingerprint is set in `services/tor/Dockerfile`, so it has to be updated when Tor Project replaces its key

### Virtual machine is kept updated

Without safeguard, containers would run on kernel and Docker with known vulnerabilities: both are what containers must escape first and Colima virtual machine image ships with packages that may be months old.

- Security updates: provision script in `colima.yaml.sample` starts `unattended-upgrade` in background whenever virtual machine starts (installing `unattended-upgrades` package first when missing), which installs Ubuntu security updates without delaying `utilities/run.sh`. Upgraded kernel is used on next virtual machine start. Package also enables Ubuntu daily update schedule, so security updates are installed daily while node is running.
- Docker and containerd: `colima --profile bitcoin-node update` updates them on demand (they come from Docker repository and are not covered by security updates), see upgrade section of [README](../README.md).

Virtual machine contacts Ubuntu and Docker package repositories (`ports.ubuntu.com` and `download.docker.com`) to refresh package lists, which shows up in application-layer firewall on host.

Limits:

- **Unverified updates**: nothing checks that security updates succeeded (for example when offline) and `utilities/run.sh` does not wait for them
- **Kernel**: virtual machine runs previous kernel until restarted
- **Docker and containerd**: Docker and containerd are only updated when `colima update` is run
- **Other updates**: updates that are not security updates (and Docker plugins such as buildx) are not installed
- **Interrupted updates**: virtual machine can be stopped while updates are being installed, in which case recovery relies on `unattended-upgrades` repairing interrupted installs on next run
- **Memory**: installing updates uses memory (about 1 GB when many updates are pending), so kernel may kill `bitcoind` when virtual machine runs out of memory

### Stale images are refused

Without safeguard, images built before change was made to repo would keep being used, so safeguards that depend on images (user containers run as, Tor configuration) could be silently outdated.

`utilities/run.sh` refuses to run images whose version does not match repo version. Docker Compose creates containers again when their image was rebuilt, so rebuilt images are used on next run.

Limits:

- **Same version**: only version is compared, so images built from other changes to repo at same version are not detected (rebuild images after changing `services`)
- **Other profiles**: each profile has its own Bitcoin Core image and upgrade steps rebuild images of one profile, so images of other profiles are refused until rebuilt

### Cloned volume only holds dataset

Without safeguard, volume cloned using `utilities/clone.sh` would hold peers, mempool and onion service key of source node, along with user name of Mac used to clone dataset (found in files of virtual machine), so handing volume over would reveal them and two nodes would use same onion service.

- Only `blocks`, `chainstate` and `indexes` folders of `bitcoind` volume and `electrs` volume are copied, so node-specific files such as `anchors.dat`, `banlist.json`, `fee_estimates.dat`, `mempool.dat`, `peers.dat` and `settings.json` are left out
- `bitcoind-cookie`, `tor` and `tor-hostname` volumes are not copied, so RPC cookie, Tor state (which holds onion service key) and address of onion service are left out
- Temporary virtual machine used to clone dataset runs from source volume, so its files (which hold host user name) are not written to destination volume, which only receives data disk and file Colima uses to keep track of it
- Container that copies dataset runs offline (`rsync` is installed in its image beforehand), is not privileged and cannot gain privileges (`no-new-privileges:true`), and can only read directories that are copied (read-only, from snapshot of source data disk) and write to Docker volumes of destination
- Directories that are copied are looked up at exact path in snapshot and refused when they are symbolic links, so directory created by compromised container in its volume cannot be cloned in place of dataset
- Destination volume is refused when it holds Colima config or virtual machine, when its data disk holds Docker volumes other than `bitcoind` and `electrs`, or when `bitcoind` volume holds anything other than copied folders (signs that node was set up on it), so nothing left by that node is handed over and reversing `--source` and `--destination` is caught

Limits:

- **Metadata in dataset**: copied files keep their modification times and files of Electrs index record when they were written, along with unique database and container identifiers (which cannot be removed without indexing again), so cloned volume shows when source node downloaded and indexed blocks and volumes cloned from same node can be linked to each other
- **Trust in dataset**: node does not validate cloned dataset again, so dataset that was tampered with is not detected (only use volume cloned by someone trusted)
- **Setup before handover**: completing setup using cloned volume creates virtual machine on it, whose files hold host user name, so volume has to be handed over before setup is completed (which nothing checks)

## Known residual risks

What compromised container can do by design:

- **Tor container has Internet access**: compromised `tor` container can connect to any server on Internet (host and local network are blocked by firewall rules)
- **Terminal is shared with host**: output of containers is shown by `utilities/run.sh` in terminal emulator running on host, so compromised container can use escape sequences supported by emulator, for example to:
  - Write to clipboard, so that Bitcoin address copied by user is replaced or command is pasted in host shell (when emulator allows it)
  - Read clipboard (when emulator allows it)
  - Disguise links (text shows one URL while click opens another)
  - Have emulator reply to queries (reply is typed in terminal as if entered by user)

  Configure emulator to refuse reading and writing clipboard (in iTerm2, uncheck “Applications in terminal may access clipboard” and set “Allow sending of clipboard contents?” to “Never” in Settings → General → Selection). iTerm2 has no setting for links and replies to queries, so check what is clicked or pasted in terminal running node and check addresses pasted in Electrum
- **RPC cookie is shared with Electrs**: `electrs` can read RPC cookie, which gives access to methods of Bitcoin Core it is restricted to

What is trusted by design:

- **Mullvad profile trusts Mullvad**: Bitcoin Core traffic is not routed over Tor, so Mullvad sees which peers node connects to (use Tor profile when broadcasting transactions)
- **Image builds and version checks are not routed over Tor or Mullvad proxy**: downloads from `bitcoincore.org`, `github.com`, `deb.torproject.org`, `crates.io`, Docker Hub and package repositories are made from virtual machine directly and `utilities/update-dotenv.sh` queries `api.github.com` and `deb.torproject.org` from host, which reveals to these servers that Bitcoin node software is used from IP address of host (unless host itself uses VPN)
- **Electrs is not authenticated or encrypted**: any software running on host can connect to `127.0.0.1:50001` and query addresses or transactions
- **Electrum runs on host**: Electrum is outside containment and is as trustworthy as its release and host
- **External volume is only protected when ejected**: virtual machine disk (which holds dataset, onion service key and Tor state) can be read by any software running on host while volume is unlocked
- **Supply chain**: image builds trust Debian and Rust base images (not pinned by digest), Debian packages, Rust crates used by Electrs, and holders of pinned keys (Bitcoin Core builders, author of Electrs and Tor Project)

What requires vulnerability:

- **Cloning dataset uses temporary virtual machine that has no firewall rules**: temporary virtual machine used by `utilities/clone.sh` (which has no access to host directories) reaches Internet to install `rsync` in image, before snapshot of source data disk is attached to it. Container that copies dataset runs offline and is not privileged, so reaching snapshot, destination data disk or Internet from it takes container escape
- **Virtual machine and container escapes**: kernel, Docker, Lima, Colima and Apple Virtualization framework vulnerabilities are out of scope, keep macOS, dependencies and virtual machine upgraded (see upgrade section of [README](../README.md))

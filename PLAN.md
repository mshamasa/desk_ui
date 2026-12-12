# PLAN: netwifi on any Linux distro

Goal: the Wi-Fi picker works with NetworkManager, iwd, or wpa_supplicant alone. The API that
`Wifi.zig` uses does not change.

## Steps

**1. Pick the backend at run time**
- [ ] 1.1 `detect.zig`: find the running Wi-Fi service (socket checks only)
- [ ] 1.2 `root.zig`: send `scan` and `connect` through `detect`

**2. D-Bus client (`packages/dbus`)**
- [ ] 2.1 Connect to the system bus and authenticate
- [ ] 2.2 Encode and decode messages
- [ ] 2.3 Method calls and replies, with cancel
- [ ] 2.4 Properties and signals
- [ ] 2.5 Answer calls made to us
- [ ] 2.6 Zero buffers that held a password

**3. Detect over D-Bus**
- [ ] 3.1 Check for NetworkManager and iwd on the bus

**4. Test VM**
- [ ] 4.1 `netwifi-try`: a small CLI for scan and connect
- [ ] 4.2 NixOS VM with fake radios and a fake access point
- [ ] 4.3 VM test: NetworkManager (the backend we have now)

**5. iwd backend**
- [ ] 5.1 Scan
- [ ] 5.2 Saved networks and the active one
- [ ] 5.3 Connect, with our agent for the password
- [ ] 5.4 Map iwd errors to `Outcome`
- [ ] 5.5 Clear error when D-Bus refuses access
- [ ] 5.6 VM test: iwd

**6. wpa_supplicant backend**
- [ ] 6.1 Find the control socket and open it
- [ ] 6.2 Scan
- [ ] 6.3 Saved networks and the active one
- [ ] 6.4 Connect, and see a wrong password
- [ ] 6.5 Clear errors for socket access and `update_config`
- [ ] 6.6 VM test: wpa_supplicant

**7. Later (optional)**
- [ ] 7.1 NetworkManager over D-Bus
- [ ] 7.2 Remove `nmcli.zig`

---

## Rules for each step

- Tests pass: `zig build test`.
- Each new entry point has its call tree in `X.md` next to `X.zig`.
- One commit per step. Check the box in the same commit.

---

## 1. Pick the backend at run time

### 1.1 `detect.zig`: find the running Wi-Fi service

- New file `packages/netwifi/src/detect.zig`.
- `detect(io) → Backend`, where `Backend` is `.network_manager`, `.iwd`, `.wpa_supplicant`.
  With no service, it returns `error.BackendMissing`.
- For now, check sockets and files only:
  - NetworkManager: `nmcli` is on PATH (same check as now).
  - wpa_supplicant: a socket in `/run/wpa_supplicant/`.
- Order: NetworkManager first. NM can run iwd or wpa_supplicant under it, so we must not go
  around it.
- Done when: unit tests for the order pass with fake directories.

### 1.2 `root.zig`: send `scan` and `connect` through `detect`

- `scan` and `connect` call `detect`, then the backend. Call `detect` on each call: it is cheap,
  and it finds a service that was restarted.
- Backends that do not exist yet return `error.BackendMissing`.
- Change the `//!` comment in `root.zig`: it names only nmcli now.
- Done when: the picker works on this machine as before.

## 2. D-Bus client (`packages/dbus`)

Only the transport. It does not know about Wi-Fi.

### 2.1 Connect to the system bus and authenticate

- Open the Unix socket `/run/dbus/system_bus_socket` (or `DBUS_SYSTEM_BUS_ADDRESS`).
- Auth: `EXTERNAL` with our uid in hex, then `BEGIN`.
- Call `Hello` to get our unique name.
- Done when: a test connects to the real system bus and gets a name.

### 2.2 Encode and decode messages

- Little-endian only. Header, header fields, body, alignment.
- Types: `y b n q i u x t d s o g`, arrays `a`, structs `( )`, dict entries `{ }`, variants `v`.
- No Unix file descriptors.
- Done when: round-trip tests pass, and tests decode bytes taken from real messages.

### 2.3 Method calls and replies, with cancel

- `call(destination, path, interface, method, args) → reply` or a D-Bus error with its name.
- Match each reply to its call by serial.
- All reads go through `std.Io`, so a canceled task stops a call (as nmcli is killed now).
- Done when: a test calls `org.freedesktop.DBus.ListNames` on the real bus.

### 2.4 Properties and signals

- `Properties.Get` and `GetAll`. `ObjectManager.GetManagedObjects`.
- Signals: `AddMatch`, then wait for a signal, for example `PropertiesChanged`, with a timeout.
- Done when: tests decode saved replies; a real-bus test gets a property.

### 2.5 Answer calls made to us

- Receive a method call to one of our object paths and send a reply or an error.
- iwd needs this to ask our agent for a password.
- Done when: a test where one connection calls another connection passes.

### 2.6 Zero buffers that held a password

- After the client sends a message that holds a secret, it zeroes the message buffer
  (`std.crypto.secureZero`).
- The caller marks the call as secret. The client never logs the body of such a call.
- Done when: a test checks that the buffer is all zeros after the send.

## 3. Detect over D-Bus

### 3.1 Check for NetworkManager and iwd on the bus

- `NameHasOwner("org.freedesktop.NetworkManager")`, then `NameHasOwner("net.connman.iwd")`.
- If NM is on the bus, keep the nmcli backend.
- wpa_supplicant keeps the socket check.
- Done when: on this machine `detect` gives `.network_manager`.

## 4. Test VM

Never join a real network. The VM has its own radios.

### 4.1 `netwifi-try`: a small CLI for scan and connect

- `netwifi-try scan`, `netwifi-try connect SSID [PASSWORD]`. It prints the backend, the
  networks, and the outcome.
- It is for the VM tests, and for users to check their setup. Not installed by default.

### 4.2 NixOS VM with fake radios and a fake access point

- `mac80211_hwsim` with 2 radios. On one radio: `hostapd` with two networks, an open one and a
  WPA2 one, plus a DHCP server.
- A flake check: `nix build .#checks.x86_64-linux.<name>`.
- Needs KVM on this machine (`/dev/kvm`).
- nixpkgs has tests that do this for iwd and wpa_supplicant: start from those.

### 4.3 VM test: NetworkManager

- Scan shows both networks. Join the open one. Join the WPA2 one with the right password,
  and with a wrong one (`bad_password`, and no profile is left behind).
- This shows that the VM works before we write new backends.

## 5. iwd backend (`packages/netwifi/src/iwd.zig`)

### 5.1 Scan

- Find the station: `GetManagedObjects` on `/`, the object with `net.connman.iwd.Station`.
- `rescan` true: `Station.Scan()`, then wait until `Scanning` is false.
- `Station.GetOrderedNetworks()` → network paths and signal (in 100 × dBm). Change signal to
  0…100 the same way for all backends.

### 5.2 Saved networks and the active one

- `Network` properties: `Name`, `Type` (`open`, `psk`, `8021x`), `Connected`, `KnownNetwork`.
- `known` = `KnownNetwork` is set. `active` = `Connected`.

### 5.3 Connect, with our agent for the password

- `AgentManager.RegisterAgent(our path)`, then `Network.Connect()`.
- iwd calls our `Agent.RequestPassphrase`: reply with the password from the request.
- A saved network with a new password: `KnownNetwork.Forget()` first, then connect.
- `UnregisterAgent` at the end, also on errors.
- Mark the reply as secret (2.6).

### 5.4 Map iwd errors to `Outcome`

- Find which error iwd returns for a wrong password, a network out of range, and a timeout.
  Test each in the VM.
- After a failed join of a new network, make sure no known network is left behind.

### 5.5 Clear error when D-Bus refuses access

- The iwd D-Bus policy differs between distros (often `root`, `wheel` or `netdev` only).
- On `AccessDenied`: a message that says which group the user needs.

### 5.6 VM test: iwd

- The same cases as 4.3, with iwd as the only service.

## 6. wpa_supplicant backend (`packages/netwifi/src/wpa_supplicant.zig`)

### 6.1 Find the control socket and open it

- The sockets are in `/run/wpa_supplicant/` (or `/var/run/wpa_supplicant/`), one per
  interface. Skip `p2p-dev-*`.
- Datagram socket: bind our own address, then send commands. `ATTACH` to get events.

### 6.2 Scan

- `rescan` true: `SCAN`, then wait for `CTRL-EVENT-SCAN-RESULTS`.
- `SCAN_RESULTS`: bssid, frequency, signal (dBm), flags, SSID. Decode the escapes in the SSID.
- `secured` and `security` come from the flags, for example `[WPA2-PSK-CCMP]`.

### 6.3 Saved networks and the active one

- `LIST_NETWORKS` → saved SSIDs. `STATUS` → `ssid=` when `wpa_state=COMPLETED`.

### 6.4 Connect, and see a wrong password

- Saved: `SELECT_NETWORK id`. New: `ADD_NETWORK`, `SET_NETWORK id ssid "…"`,
  `SET_NETWORK id psk "…"` (or `key_mgmt NONE` for open), `SELECT_NETWORK id`.
- Wait for `CTRL-EVENT-CONNECTED`, or `CTRL-EVENT-SSID-TEMP-DISABLED … reason=WRONG_KEY`, or a
  timeout of 30 s.
- On success: `SAVE_CONFIG`. On failure of a new network: `REMOVE_NETWORK id`.
- Check how to escape quotes in the SSID and password.
- Zero the command buffers that held the password.
- "Connected" means joined. The IP address comes from `dhcpcd` or networkd, maybe later.

### 6.5 Clear errors for socket access and `update_config`

- No access to the socket: a message about `ctrl_interface_group`.
- `SAVE_CONFIG` refused: the join works, but say that it will not be saved
  (`update_config=1`).

### 6.6 VM test: wpa_supplicant

- The same cases as 4.3, with wpa_supplicant as the only service (and a DHCP client).

## 7. Later (optional)

### 7.1 NetworkManager over D-Bus

- Use `org.freedesktop.NetworkManager` directly, with a secret agent for passwords.
- No password in `/proc/<pid>/cmdline`, and no parsing of translated nmcli text.

### 7.2 Remove `nmcli.zig`

- When 7.1 passes its VM test.

# PLAN: NetworkManager over D-Bus

Goal: the Wi-Fi picker talks to NetworkManager over D-Bus, not through `nmcli`. The API that
`Wifi.zig` uses does not change.

Why:
- The password does not go into `/proc/<pid>/cmdline`.
- No parsing of translated `nmcli` text. Errors and states are stable numbers and names.
- "Saved" uses the profile's real SSID, not a profile name that matches the SSID.

Out of scope: iwd, wpa_supplicant and other backends. We do not write them. Contributions are
welcome: a new backend implements `scan` and `connect` from `root.zig`.

## Steps

**1. D-Bus client (`packages/dbus`)**
- [x] 1.1 Connect to the system bus and authenticate
- [ ] 1.2 Encode and decode messages
- [ ] 1.3 Method calls and replies (first: `Hello`), with cancel
- [ ] 1.4 Properties and signals
- [ ] 1.5 Zero buffers that held a password

**2. Test VM**
- [ ] 2.1 `netwifi-try`: a small CLI for scan and connect
- [ ] 2.2 NixOS VM with fake radios and a fake access point
- [ ] 2.3 VM test: the `nmcli` backend (the backend we have now)

**3. NetworkManager backend (`packages/netwifi/src/networkmanager.zig`)**
- [ ] 3.1 Find NetworkManager and the Wi-Fi device
- [ ] 3.2 Scan
- [ ] 3.3 Saved networks and the active one
- [ ] 3.4 Connect
- [ ] 3.5 Map failures to `Outcome`
- [ ] 3.6 Clear error when NetworkManager refuses access
- [ ] 3.7 VM test: the D-Bus backend

**4. Switch over**
- [ ] 4.1 `root.zig`: use the D-Bus backend
- [ ] 4.2 Remove `nmcli.zig`

---

## Rules for each step

- Tests pass: `zig build test`.
- Each new entry point has its call tree in `X.md` next to `X.zig`.
- One commit per step. Check the box in the same commit.

---

## 1. D-Bus client (`packages/dbus`)

Only the transport. It does not know about Wi-Fi.

### 1.1 Connect to the system bus and authenticate

- Open the Unix socket `/run/dbus/system_bus_socket` (or `DBUS_SYSTEM_BUS_ADDRESS`).
- Auth: `EXTERNAL` with our uid in hex, then `BEGIN`.
- `Hello` is a method call, so it is in 1.3.
- Done when: a test connects to the real system bus and gets the server's GUID.

### 1.2 Encode and decode messages

- Little-endian only. Header, header fields, body, alignment.
- Types: `y b n q i u x t d s o g`, arrays `a`, structs `( )`, dict entries `{ }`, variants `v`.
- No Unix file descriptors.
- Done when: round-trip tests pass, and tests decode bytes taken from real messages.

### 1.3 Method calls and replies, with cancel

- `call(destination, path, interface, method, args) → reply` or a D-Bus error with its name.
- Match each reply to its call by serial.
- All reads go through `std.Io`, so a canceled task stops a call (as nmcli is killed now).
- After the auth, call `Hello` to get our unique name. The bus needs it before any other call.
- Done when: a test gets our unique name, then calls `org.freedesktop.DBus.ListNames` on the
  real bus.

### 1.4 Properties and signals

- `Properties.Get` and `GetAll`.
- Signals: `AddMatch`, then wait for a signal, for example `StateChanged`, with a timeout.
- Done when: tests decode saved replies; a real-bus test gets a property.

### 1.5 Zero buffers that held a password

- After the client sends a message that holds a secret, it zeroes the message buffer
  (`std.crypto.secureZero`).
- The caller marks the call as secret. The client never logs the body of such a call.
- Done when: a test checks that the buffer is all zeros after the send.

## 2. Test VM

Never join a real network. The VM has its own radios.

### 2.1 `netwifi-try`: a small CLI for scan and connect

- `netwifi-try scan`, `netwifi-try connect SSID [PASSWORD]`. It prints the networks and the
  outcome.
- It is for the VM tests, and for users to check their setup. Not installed by default.

### 2.2 NixOS VM with fake radios and a fake access point

- `mac80211_hwsim` with 2 radios. On one radio: `hostapd` with two networks, an open one and a
  WPA2 one, plus a DHCP server. On the other radio: NetworkManager.
- A flake check: `nix build .#checks.x86_64-linux.<name>`.
- Needs KVM on this machine (`/dev/kvm`).
- nixpkgs has tests with `mac80211_hwsim` and `hostapd`: start from those.

### 2.3 VM test: the `nmcli` backend

- Scan shows both networks. Join the open one. Join the WPA2 one with the right password,
  and with a wrong one (`bad_password`, and no profile is left behind).
- This shows that the VM works before we write the new backend.

## 3. NetworkManager backend (`packages/netwifi/src/networkmanager.zig`)

We do not need a secret agent. A new network's password goes in the settings of
`AddAndActivateConnection`, as `nmcli` does it now.

### 3.1 Find NetworkManager and the Wi-Fi device

- `NameHasOwner("org.freedesktop.NetworkManager")`. If false: `error.BackendMissing`.
- `GetDevices`, then the first device with `DeviceType` = 2 (Wi-Fi).
- No Wi-Fi device: `error.BackendFailed`, with a clear log message.

### 3.2 Scan

- `rescan` true: `Device.Wireless.RequestScan({})`, then wait until `LastScan` changes, with a
  timeout.
- `GetAllAccessPoints`, then for each one: `Ssid` (bytes), `Strength` (0…100), `Flags`,
  `WpaFlags`, `RsnFlags`.
- `secured` and `security` come from the three flag fields.
- One entry per SSID, the strongest. Same order as now.

### 3.3 Saved networks and the active one

- `Settings.ListConnections`, then `GetSettings` on each. `known` = a profile with
  `802-11-wireless.ssid` equal to the SSID.
- `active` = the SSID of `Device.Wireless.ActiveAccessPoint`.

### 3.4 Connect

- Known: `ActivateConnection(profile, device, "/")`.
- Known, with a new password: `Settings.Connection.Update` with the new `psk`, then activate.
- New: `AddAndActivateConnection(settings, device, access point)`. The settings hold the SSID,
  and the `psk` when the network is secured.
- Wait for the active connection's `StateChanged`: `activated`, or `deactivated` with a reason.
  Timeout: 30 s, the same as now.
- Mark the calls that hold a password as secret (1.5).

### 3.5 Map failures to `Outcome`

- Find which state reason NetworkManager gives for a wrong password, a network out of range,
  and a timeout. Test each in the VM.
- After a failed join of a new network: `Settings.Connection.Delete` on the new profile.
- Find out: with a wrong password, NetworkManager asks secret agents for a new one. Make sure
  another agent (for example `nm-applet`) does not show a dialog.

### 3.6 Clear error when NetworkManager refuses access

- polkit decides who can add or change profiles.
- On `AccessDenied` or a polkit error: a message that says what is missing.

### 3.7 VM test: the D-Bus backend

- The same cases as 2.3, with the D-Bus backend.

## 4. Switch over

### 4.1 `root.zig`: use the D-Bus backend

- `scan` and `connect` call `networkmanager.zig`.
- Change the `//!` comment in `root.zig`: it names `nmcli` now.
- Update *Known limits* in `apps/wifi-picker/WIFI.md`.
- Done when: the picker works on this machine as before.

### 4.2 Remove `nmcli.zig`

- Remove the file and its tests.
- `README.md`: the picker needs NetworkManager, not `nmcli`.

# services/ — rules for the Rust system services

Cargo workspace. Each service is a crate named `ruya-<name>` that serves `org.ruyaos.<Name>1` on the system bus. `ruya-profiles` is the reference implementation; copy its structure.

## Structure of a service crate

| File | Role |
|---|---|
| `src/lib.rs` | Module list and re-exports |
| `src/<logic>.rs` | **Pure core:** all rules, no I/O except through injected traits. Time is passed in (`now: Instant`), so lockouts and timeouts are testable. |
| `src/store.rs` (if state) | Persistence under `/var/lib/ruyaos/` with atomic writes (tmp + rename), root-only modes, and errors on corrupt data (never overwrite silently) |
| `src/<side_effect>.rs` | A trait for OS side effects (e.g. `Accounts`), a no-op implementation for tests and dev, and a Linux implementation behind `#[cfg(target_os = "linux")]` |
| `src/dbus.rs` | **Thin** zbus 5 adapter: converts types, calls the core, emits signals and property changes. No rules here. |
| `src/main.rs` | Parses `--session` (dev mode: session bus, no privileged side effects) and env overrides, then serves. |

## Rules

- **The contract comes first.** Write or extend `api/dbus/org.ruyaos.<Name>1.xml` before the code. Status strings in the XML header are stable API. Method and argument names must match exactly.
- **The served interface is tested against the XML (RUY-403).** Each service has `tests/contract.rs` that builds its `#[interface]` objects with the crate's fakes and calls `ruya_contract_test::assert_serves("org.ruyaos.<Name>1.xml", &iface, &[])`: every method (arguments in order, with direction and signature), property (type, access) and signal (signature) must equal the file's, argument names and annotations aside. A new interface or a new `api/dbus` file fails `ruya-contract-test/tests/registry.rs` until it has such a test (or is listed there as not served). A draft contract built member by member (`Input1`) lists the members not built yet in its test (`NOT_BUILT`); the test fails when a listed member is served, so building one means taking it off the list.
- **The keys of an `a{sv}` record are tested against the XML too (RUY-885).** `ruya_contract_test::parse_records` reads every `<Name> record (a{sv}), keys:` comment block (key, signature, description; "absent" in a key's description makes that key optional, in a block's heading every key of the block), and `assert_record_served(file, name, samples)` fails on a served key the XML lacks, a missing always-present key, a different signature, or a documented key no sample serves. `quoted_values(xml, record, key)` gives the words a key's description lists, to compare with the code's own list (RUY-1918). `ruya-library` uses it (Library1 `Item`), and `ruya-devices` (Devices1 `Volume`); the other services' records (Input1, Play1, Session1, Store1 parse already) adopt it by building their records through the service's own function.
- **A `tests/units.rs` reads the image's units through `ruya_contract_test::unit_files` (RUY-1389):** `repo_file(rel)` (a path from the repository root), `values(text, key)` and `one(text, key)` (the key set exactly once). Never copy these readers into a service's tests.
- **Tests:** every rule in the pure core has a unit test. Tests must run on Windows (`cargo test`), so keep Linux-only code out of the core.
- **Both targets must be clean:** `dev.ps1 rust` runs clippy for Windows *and* `x86_64-unknown-linux-gnu` with `-D warnings`. Run `cargo fmt` before committing. One crate is left out of the host's Linux pass: `ruya-romfetch`, whose rustls ring provider compiles C for the target and this host has no Linux C compiler (RUY-1423); CI's clippy (on Linux) and the image build check it, so its Linux-only code is checked there.
- **No `unwrap()`/`expect()`** on paths reachable from D-Bus input. Return a status string instead (`invalid`, `failed`, …). `expect()` is fine only where the invariant has just been checked, with a message saying so.
- **Navigation keys are chosen by the Qt key they become through xkb, not by the evdev name** (RUY-583): `NavKey::evdev_code` in `mapping.rs`. Start is `KEY_COMPOSE` (xkb `Menu`, `Qt::Key_Menu`); `KEY_MENU` would be `XF86MenuKB`, `Qt::Key_MenuKB`, which no shell handler takes. Check a new key in the VM (`vm-input-check.sh start` is the pattern), because the off-Linux tests send Qt keys directly.
- **No fd leaves a service but one the fd rule passed** (RUY-1826, ADR-048): fds onto the bus come only from `ruya-fd-door`'s opener (`open.rs`, `fdrule::may_leave`), and a reply with nothing to hand out carries an empty array (`ah`, `a(sh)`), never a placeholder. The type says it: the opener returns `open::ViewFd` (private field, built only by `open_member` after `may_leave`, no `From<OwnedFd>`), a service's `dbus.rs` converts that and nothing else, and every service that hands out fds has a test calling `ruya_fd_door::bus_source::assert_only_view_fds` on it (`ruya-gamedata`: `open::bus_source::no_other_fd_reaches_the_bus`). A pipe, memfd or socket pair is a FIFO or socket that dbus-broker may not pass under SELinux, and the broker then cuts the service off the bus. `scripts/lint-shared-homes.ps1` (rule `fd-maker`) fails one made outside its allow-list (a child process's own pipe).
- **Secrets** (PIN hashes, tokens) never appear in D-Bus replies, logs or errors.
- `Cargo.lock` is committed and builds use `--locked`. A new dependency needs a one-line justification in the commit message. Prefer pure-Rust crates: they must build on Windows **and** in the Fedora image.

## Shared homes (look here before writing a helper)

A rule two crates need lives in one library crate, never copied into both; inside a service, one module owns each rule. A new rule a second crate will need goes into the library crate in the same branch, with its row in the catalogue: **`services/PATTERNS.md`, "Shared homes"** (which crate holds what: `.play` format, Flatpak and scopes, ids, dates, jobs, keyfiles, users, Profiles1 client, safe file access, Steam VDF). Read it before writing any helper.

## Integrating a new service into the OS (all three are needed)

1. A systemd unit in `image/rootfs/usr/lib/systemd/system/ruya-<name>.service`. Copy the hardening block from `ruya-profiles.service` (`Type=dbus`, `ProtectSystem=strict`, `NoNewPrivileges`, a minimal `CapabilityBoundingSet`, `SystemCallFilter=@system-service`, `UMask=0077`, …) and open only the paths it needs. A unit that runs as root also gets `InaccessiblePaths=/var/lib/ruyaos/profiles /sysroot` (the PIN store, RUY-1130; `scripts/lint-private-state.ps1` fails without it, and fails a root unit with `CAP_SYS_ADMIN` or `CAP_SYS_PTRACE` that is not a named exception in `image/security-baseline.json` `private_state`). Check it in the VM with `systemd-analyze security ruya-<name>`; aim for "OK" (`ruya-profiles` was 1.6 as root; since ADR-049 it runs as its own user with no capability and its root work is the bus-less helper `ruya-accounts@`, the pattern for a service that needs one privileged step).
2. A D-Bus policy in `image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.<Name>1.conf`: only root owns the name, and only `ruya-shell` and root may call it. Its default context denies `own`, `send_destination` and the service's signals in writing (`scripts/lint-bus-policies.ps1` refuses a policy without them; copy `org.ruyaos.Profiles1.conf`).
3. `image/Containerfile`: install the binary in the `services-build` stage and add it to `systemctl enable`. A service that lives only while it is needed is started by the bus instead: no `[Install]`, and a `share/dbus-1/system-services/<name>.service` that names the unit (`ruya-saves`, RUY-2243).

These are image changes: build the image and check them in the VM (`docs/dev-setup.md`; a `scripts/vm-<name>-check.sh` like `vm-profiles-check.sh`). A task is not `done` until the service runs there.

**Exception, `ruya-devices` (ADR-010):** it runs as a systemd *user* unit of `ruya-shell` (`image/rootfs/usr/lib/systemd/user/`, `ConditionUser=ruya-shell`) so it can reach the shell's PipeWire, and its D-Bus policy lets `ruya-shell` own the name instead of root. Use every hardening option a user manager accepts.

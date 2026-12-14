# Notes for Linux Distributors

This document describes the requirements and guidelines for packaging **nvme-stas** for Linux distributions. It covers build-time and runtime dependencies, kernel feature requirements, post-installation tasks, and interactions with `nvme-cli`.

## Build-time dependencies

`nvme-stas` is a Python 3 project and does not require build-time libraries. However, it uses **Meson** for build configuration, installation, and testing.

Meson is a fundamental requirement — not merely a convenience wrapper. `nvme-stas` depends on **libnvme3**, which is a C library that is part of the **nvme-cli** project and is itself built with Meson. By also using Meson, `nvme-stas` can declare `nvme-cli` as a [Meson subproject](https://mesonbuild.com/Subprojects.html), allowing the entire stack (libnvme3 → nvme-cli → nvme-stas) to be configured and built with a single `meson setup` + `meson compile` invocation. This is especially important for development and CI environments, where a specific version of libnvme — often one newer than any distribution ships — must be paired with a matching nvme-stas.

| Library / Program | Min Version | Purpose                                                              | Mandatory? |
| ----------------- | ----------- | -------------------------------------------------------------------- | ---------- |
| meson             | 1.0.0       | Project configuration, installation, tests, and subproject assembly. | Yes        |

## Unit test dependencies

Static code analysis tools can be executed via `meson test`. These tools are **not required for runtime packaging**, but may be useful for distro QA.

| Library / Program | Purpose                                                      | Mandatory? |
| ----------------- | ------------------------------------------------------------ | ---------- |
| ruff              | Static code analysis                                         | Optional   |
| python3-pyfakefs  | Filesystem-related test mocking                              | Optional   |
| vermin            | Verify minimum Python version requirements (currently Python 3.9) | Optional   |

## Runtime dependencies

### **Python and nvme-stas Requirements**

- **Minimum Python version:** **3.9**
- nvme-stas relies on **libnvme3** for kernel interaction. nvme-stas **3.x** requires **libnvme 3.0 or later**.
- Full nvme-stas functionality requires **Linux kernel 5.18**.
  - Older kernels work but will have reduced functionality unless distribution kernels have appropriate backports.

### **Kernel Feature Requirements**

The following NVMe driver features affect nvme-stas behavior. Kernel 5.17+ is strongly recommended because it allows querying driver capabilities at runtime.

| Feature                     | Introduced in Kernel | Notes                                                        |
| --------------------------- | -------------------- | ------------------------------------------------------------ |
| `host-iface` option         | **5.14**             | Required for correct TCP interface selection (zeroconf provisioning) |
| TP8013 (DC Unique NQN)      | **5.16**             | Allows Discovery Controllers to use a non-default NQN        |
| Query supported options     | **5.17**             | Enables user-space feature detection instead of relying on kernel version |
| TP8010 (Host Registration)  | **5.18**             | Adds DC reconnect events and exposes `dctype` via sysfs      |
| Additional TCP improvements | **6.1**              | Source IP exposure, `host_iface` improvements, rediscover events |

### **nvme-stas 3.x: Required Runtime Packages and Modules**

The following were validated during development; equivalent or newer versions should work.

| Package / Module                            | Min Version | stafd     | stacd        | Version Check                                                | Notes                                                    |
| ------------------------------------------- | ----------- | --------- | ------------ | ------------------------------------------------------------ | -------------------------------------------------------- |
| **python3**                                 | 3.9         | Mandatory | Mandatory    | `python3 --version`                                          | Minimum supported Python                                 |
| **python3-libnvme3**                        | **3.0**     | Mandatory | Mandatory    | `python3 -c 'import libnvme3; print(libnvme3.__version__)'`  | Userspace NVMe library                                   |
| **python3-gi / python3-gobject**            | 3.36.0      | Mandatory | Mandatory    | `python3 -c 'import gi; print(gi.__version__)'`              | GObject introspection                                    |
| **python3-dasbus**                          | 1.6         | Mandatory | Mandatory    | `pip list | grep dasbus`                                     | D-Bus bindings                                           |
| **python3-pyudev**                          | 0.22.0      | Mandatory | Mandatory    | `python3 -c 'import pyudev; print(pyudev.__version__)'`      | udev integration                                         |
| **systemd**                                 | 247         | Mandatory | Mandatory    | `systemd --version`                                          | Unit files, Type=dbus, sd_notify                         |
| **python3-systemd**                         | 234         | Mandatory | Mandatory    | `python3 -c 'import importlib.metadata as m; print(m.version("systemd-python"))'` | Journaling and notifications                             |
| **nvme-tcp (kernel module)**                | 5.18*       | Mandatory | Mandatory    | N/A                                                          | Required for TCP transports                              |
| **dbus-daemon**                             | 1.12.2      | Mandatory | Mandatory    | `dbus-daemon --version`                                      | System D-Bus services                                    |
| **avahi-daemon**                            | 0.7         | Mandatory | Not required | `avahi-daemon --version`                                     | mDNS discovery (stafd only)                              |

\* Kernel 5.18 provides full feature coverage. Earlier kernels may work with appropriate NVMe driver backports.

## Post-installation Tasks

### **D-Bus Configuration Reload**

nvme-stas installs configuration files under:

```
/usr/share/dbus-1/system.d
```

After installation, reload D-Bus:

- **Fedora:** `systemctl reload dbus-broker.service`
- **SUSE, Debian:** `systemctl reload dbus.service`

### **Host Identity Configuration (Shared with libnvme3 / nvme-cli)**

Both `libnvme3` and `nvme-cli` rely on:

- `/etc/nvme/hostnqn`
- `/etc/nvme/hostid`

Distributions should create these files on install. nvme-stas depends on nvme-cli, whose own packaging generally does this already; where it does not, a maintainer script can do it. Example (Debian maintainer script):

```
if [ "$1" = "configure" ]; then
    if [ ! -d "/etc/nvme" ]; then
        mkdir /etc/nvme
    fi
    if [ ! -s "/etc/nvme/hostnqn" ]; then
        nvme gen-hostnqn > /etc/nvme/hostnqn
    fi
    if [ ! -s "/etc/nvme/hostid" ]; then
        uuidgen > /etc/nvme/hostid
    fi
fi
```

Note there is no `nvme gen-hostid`; the Host ID is a plain UUID.

nvme-stas also ships `stas-config@hostnqn.service` and `stas-config@hostid.service`, which generate the same two files at boot if they are missing. They are guarded by `ConditionFileNotEmpty`, so they do nothing on a host whose packaging already created them.

### nvme-stas Configuration Files

nvme-stas uses three configuration files:

- `/etc/nvme/nvme-stas.conf`
- `/etc/nvme/stafd.conf`
- `/etc/nvme/stacd.conf`

**Guidelines for packagers:**

- Do **not** overwrite these files on upgrade.
- Preserve user configurations.
- A future migration mechanism will define how parameters are updated during upgrades.

### Enabling and starting services

stafd and stacd must be enabled and started:

```
systemctl enable --now stafd.service stacd.service
```

## Compatibility with nvme-cli

`nvme-cli` installs udev rules such as:

```
/usr/lib/udev/rules.d/70-nvmf-autoconnect.rules
```

These rules attempt to auto-connect I/O controllers on kernel events.

### The Race Condition

- `nvme-cli` (via udev rules) and `nvme-stas` both react to the same NVMe events.
- Because udev rules run in C and nvme-stas runs in Python, the udev rules typically win the race.
- Historically, that meant `nvme connect-all` could connect controllers behind nvme-stas' back.

### Resolution

libnvme's **ownership registry** settles the race at the source. Every controller nvme-stas connects is recorded as `owner=stas` in `/run/nvme/registry`, and `nvme connect-all` reads the Discovery Controller's owner before it does anything: when the controller belongs to somebody else, it skips the whole operation.

This means:

- Each orchestrator owns the connections it makes, and no orchestrator disconnects or takes over another's
- nvme-stas and nvme-cli's udev rules coexist without racing
- Hybrid configurations work as expected: controllers configured through nvme-cli keep being handled by nvme-cli's udev rules, and those configured through nvme-stas by nvme-stas

Up to nvme-stas 2.x, the same problem was addressed by **disabling nvme-cli's udev rules** — nvme-stas installed `/run/udev/rules.d/70-nvmf-autoconnect.rules`, which took precedence over the file shipped by the nvme-cli package. That override is gone as of 3.0; nvme-cli's rules are left in place.

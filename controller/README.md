# GeoShim Motion Controller (experimental)

A small local map + WASD interface for a jailbroken iPhone running the **live-motion beta** of GeoShim. Works on Windows, macOS and Linux with Node.js 20+ and SSH. The map uses Leaflet / OpenStreetMap tiles; the backend binds to **127.0.0.1** only.

**Important:** the tested `trace2probe4` .deb remains unchanged. This branch introduces experimental live updates and has not yet been validated on a real iPhone. Back up the working .deb and device before installing this beta. Apps and game servers can detect or reject simulated movement; account penalties are possible.

## 1. Try the UI without an iPhone

Install Node.js 20+ and run from the `controller` directory:

macOS/Linux:

```sh
GEOSHIM_DRY_RUN=1 npm start
```

Windows PowerShell:

```powershell
$env:GEOSHIM_DRY_RUN = "1"
npm start
```

Open http://127.0.0.1:8765 in a browser. Select a coordinate by clicking the map, press **Start**, then hold **W/A/S/D**. Presets: walk 5 km/h, run 10 km/h, cycle 20 km/h; slider supports up to 30 km/h. **Pause** freezes coordinates. **Stop** disables simulation. In dry-run mode, nothing is sent to any device.

## 2. Connect a jailbroken iPhone (beta)

1. Install the live-motion beta package from this branch's macOS Actions build on a test phone. Preserve the previous working `.deb` so you can roll back.
2. Install and enable OpenSSH on the iPhone through your package manager, using your existing jailbroken SSH setup. Configure **SSH public-key authentication** from the computer; never put the phone password in a browser or repository.
3. Verify from the computer that `ssh mobile@PHONE_IP 'geoshim status --json'` works. For a RootHide install, `geoshim` may require its absolute `jbroot`-prefixed path. Set `GEOSHIM_BIN` to that path.
4. Stop the dry-run server and start the real backend:

macOS/Linux:

```sh
GEOSHIM_SSH_TARGET=mobile@PHONE_IP npm start
```

Windows PowerShell:

```powershell
Remove-Item Env:GEOSHIM_DRY_RUN -ErrorAction SilentlyContinue
$env:GEOSHIM_SSH_TARGET = "mobile@PHONE_IP"
npm start
```

Set `GEOSHIM_SSH_PORT` if SSH does not listen on port 22, and `GEOSHIM_BIN` for non-standard binary path. Reopen http://127.0.0.1:8765. Start the session **once**, then move by holding keys; frequent changes use `geoshim move` rather than restarting `locationd`.

If the connection drops, stop manually on the phone using `geoshim stop`. The browser does not manage iPhone SSH keys or passwords.

## 3. What changed

- New `geoshim move -x LAT -y LON --speed MPS --course DEGREES` command requires a running spoof session. Updates `ContinuousMode`, coordinates, speed and heading, then posts existing Darwin preferences-change notification.
- In **continuous mode**, `locationd` config reloads without the previous intentional `SIGKILL` for each coordinate; **start/stop** retain existing behavior. The in-process location factory reads speed and course.
- Local Node backend sends commands via SSH. Browser animation computes east/north movement and sends at most one fix every ~950 ms. Releasing keys sends a zero-speed update.
- There are no server-side game changes, no anti-cheat guarantees, and no credentials stored in these files.

## 4. Limitations

- Each update still writes a preferences plist and posts a Darwin notification. A sustained one-fix-per-second run is **experimental** and may need later optimization.
- The browser animation is not a physical GPS sensor, and the map point is an approximation. GPS updates observed by apps depend on their own callback/update behavior.
- The map needs an internet connection for Leaflet and OpenStreetMap tiles.
- Cross-platform computers use **SSH over Wi-Fi/network**, not USB. USB support would be a separate future feature.
- This repository retains upstream AGPL-3.0 licensing; redistribute derivatives in compliance with that license.

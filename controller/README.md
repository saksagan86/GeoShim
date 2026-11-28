# GeoShim Motion Controller

A local browser interface for coordinates, WASD movement, speed settings, and waypoint routes. Requires Node.js 20+, SSH, and a compatible device running GeoShim.

## Preview mode

In the `controller` directory:

macOS/Linux:

```sh
GEOSHIM_DRY_RUN=1 npm start
```

Windows PowerShell:

```powershell
$env:GEOSHIM_DRY_RUN = "1"
npm.cmd start
```

Open http://127.0.0.1:8765 in the same computer's browser.

## Connect a device

Configure SSH key-based access and confirm that `geoshim status --json` works through SSH.

macOS/Linux:

```sh
GEOSHIM_SSH_TARGET=mobile@PHONE_IP npm start
```

Windows PowerShell:

```powershell
Remove-Item Env:GEOSHIM_DRY_RUN -ErrorAction SilentlyContinue
$env:GEOSHIM_SSH_TARGET = "mobile@PHONE_IP"
$env:GEOSHIM_BIN = "/usr/local/bin/geoshim"
npm.cmd start
```

Use `GEOSHIM_SSH_PORT` for a non-default SSH port and `GEOSHIM_BIN` for a custom executable path. The server listens on `127.0.0.1:8765`; it is not automatically exposed to other devices.

## Controls

Choose a starting coordinate on the map and press **Start**. Use WASD for movement and the speed control to set velocity. **Pause** holds the current coordinate. Add map pins to create a route; **Follow pins** advances through them. Routes can be paused, resumed, cancelled, and saved in the browser.

The Stop workflow closes the configured target process and verifies that it has exited before restoring GPS. If process closure cannot be confirmed, location substitution stays enabled. The target process is currently configured in `server.mjs`.

## Notes

The controller sends coordinate commands through SSH. Map tiles require internet access. Browser-to-controller access is local by default. The server and browser maintain separate route state; use the status API to inspect active routes.

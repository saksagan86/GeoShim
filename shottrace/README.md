# ShotTrace (experimental, read-only)

Independent diagnostic tweak for the jailbroken iPhone 11 running Cheapshot.
GeoShim is unchanged.

- Hooks SRWebSocket sendData:error: and Cheapshot SocketManager's binary receive callback.
- Calls original functions first and never modifies transmitted or received data.
- Records only direction, byte length, and top-level protobuf field numbers, wire types, and lengths.
- Does NOT log payload bytes, values, tokens, item identifiers, coordinates or user IDs.
- Limited to the Cheapshot executable and the first 10 minutes after each launch.
- No inventory, damage or gameplay modifications.

## Install and test

Build using the "Build ShotTrace (read-only)" workflow on the
diagnostics/shottrace-readonly-20261026 branch. Download the deb
from its GitHub Actions artifact and install it using Sileo.
Fully close and reopen Cheapshot. GeoShim need not be reinstalled.

Read [ShotTrace] lines from your existing iOS log viewer while
performing one normal shot, one mod equip, then another shot.
The expected installation logs are:
- [ShotTrace] outbound installed=1
- [ShotTrace] inbound installed=1

If a hook shows 0, send the init lines. Do not assume that the
observer worked. The binary format may be wrapped or compressed.

To remove, uninstall ShotTrace using Sileo and relaunch Cheapshot.

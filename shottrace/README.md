# ShotTrace

An independent, read-only diagnostic component for observing selected protocol metadata.

## Behavior

- Records message direction, byte length, and selected protocol field metadata.
- Does not record raw payload bytes, authentication tokens, user identifiers, or coordinates.
- Observes messages for a bounded interval after the configured target process starts.
- Operates separately from GeoShim.

## Build and install

Use the `Build ShotTrace (read-only)` GitHub Actions workflow. Download its `.deb` artifact and install it through the package manager on a compatible device.

Restart the target application after installation. Check for the following startup logs:

```
[ShotTrace] outbound installed=1
[ShotTrace] inbound installed=1
```

An installation result of `0` means that the corresponding observer did not attach. Remove the ShotTrace package through the package manager when no longer needed.

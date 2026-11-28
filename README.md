# GeoShim

GeoShim provides configurable CoreLocation output on supported jailbroken iOS devices. The project includes an on-device command-line tool, a Preferences bundle, and an optional local motion controller.

## Components

- `Tweak.x`: location delivery integration.
- `GSConfig.m` / `GSConfig.h`: preference handling and live reload.
- `GSLocationFactory.m` / `GSLocationFactory.h`: generated location fixes, including configurable jitter.
- `cli/`: the `geoshim` command-line interface.
- `prefs/`: settings and map-based location selection.
- `controller/`: browser-based movement and route controls.
- `shottrace/`: separate optional diagnostic package.

## Build

The repository contains a GitHub Actions workflow at `.github/workflows/macos-arm64e.yml`. Select the intended development branch and run the workflow. When the build succeeds, download the `GeoShim-native-arm64e` artifact and install its `.deb` package using the package manager on a compatible device.

The project currently targets the RootHide package scheme and the iOS 16.5 Theos SDK. Check the `Makefile`, `control`, and workflow for architecture, dependency, and package settings.

## Command-line usage

```sh
geoshim status --json
geoshim start -x LAT -y LON --jitter 0.6
geoshim move -x LAT -y LON --speed MPS --course DEGREES
geoshim stop
```

The current jitter default is 0.6 m per coordinate axis. Location updates use time-correlated noise. The movement interface provides continuous coordinate updates.

## Local controller

See [controller/README.md](controller/README.md) for setup, SSH configuration, and browser usage. The controller listens on `127.0.0.1:8765` by default.

## License

[AGPLv3](LICENSE). AltList and libSandy are distributed under their respective licenses.

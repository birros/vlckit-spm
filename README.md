# vlckit-spm

VLCKit 3 (libVLC 3) as a Swift package for iOS, tvOS and macOS.

> [!NOTE]
>
> - Based on [tylerjonesio/vlckit-spm](https://github.com/tylerjonesio/vlckit-spm).
> - The repository updates itself: a GitHub Actions workflow checks for new
>   VLCKit 3 releases every Monday, then publishes them.

> [!WARNING]
>
> - This package is for **VLCKit 3 only**: the VLC team does not publish a Swift
>   package for this version.
> - For VLCKit 4 and later, use the
>   [official VLCKit repository](https://code.videolan.org/videolan/VLCKit),
>   which supports Swift Package Manager.

## Usage

In your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/birros/vlckit-spm", exact: "3.7.3"),
],
targets: [
    .target(
        name: "MyTarget",
        dependencies: [
            .product(name: "VLCKitSPM", package: "vlckit-spm"),
        ]
    ),
]
```

Then in your code:

```swift
import VLCKitSPM
```

## Local update and build

Requires [Nix](https://nixos.org/download/) with flakes enabled.

```sh
nix flake update   # update the build tools
nix run .#update   # look for a newer VLCKit 3 (rewrites versions.json)
nix build          # build a self-contained Swift package in ./result
```

To use this local build, point to the `result` directory:

```swift
.package(path: "/path/to/vlckit-spm/result")
```

The package name is then the directory name:

```swift
.product(name: "VLCKitSPM", package: "result")
```

## Automatic updates

The [release](.github/workflows/release.yml) workflow checks for new VLCKit 3
releases every Monday and publishes updates automatically.

- **Run manually:** Go to the release workflow in **Actions** and click
  **Run workflow** ([documentation](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow#running-a-workflow)).
- **Scheduled runs:** GitHub disables scheduled workflows in public repositories
  after 60 days without activity. Re-enable the workflow from the **Actions**
  tab ([documentation](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/disable-and-enable-workflows)).

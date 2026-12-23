{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  outputs =
    { nixpkgs, ... }:
    let
      # Written by `nix run .#update`
      versions = nixpkgs.lib.importJSON ./versions.json;

      forAllSystems = nixpkgs.lib.genAttrs nixpkgs.lib.systems.flakeExposed;

      perSystem =
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};

          fetch = platform: pkgs.fetchurl { inherit (versions.${platform}) url sha256; };

          # Replaces `xcodebuild -create-xcframework`: an XCFramework is a directory
          # of slices plus an Info.plist listing them.
          mergeXcframeworks = pkgs.writeText "merge-xcframeworks.py" ''
            import pathlib, plistlib, shutil, sys

            output = pathlib.Path(sys.argv[1])
            output.mkdir()
            libraries = []

            # Every slice shipped by each source is kept, whatever its name
            for source in map(pathlib.Path, sys.argv[2:]):
                with open(source / "Info.plist", "rb") as f:
                    available = plistlib.load(f)["AvailableLibraries"]

                for library in available:
                    identifier = library["LibraryIdentifier"]
                    dsym = source / identifier / "dSYMs" / (library["LibraryPath"] + ".dSYM")
                    if not dsym.is_dir():
                        sys.exit(f"missing debug symbols: {dsym}")
                    library["DebugSymbolsPath"] = "dSYMs"
                    libraries.append(library)
                    shutil.copytree(
                        source / identifier,
                        output / identifier,
                        symlinks=True,
                        ignore=shutil.ignore_patterns("._*"),
                    )

            with open(output / "Info.plist", "wb") as f:
                plistlib.dump({
                    "AvailableLibraries": libraries,
                    "CFBundlePackageType": "XFWK",
                    "XCFrameworkFormatVersion": "1.0",
                }, f)
          '';

          # XCFramework shared by all packages
          xcframework = pkgs.stdenvNoCC.mkDerivation {
            pname = "vlckit-all-xcframework";
            inherit (versions) version;

            nativeBuildInputs = [ pkgs.python3 ];

            dontUnpack = true;
            dontConfigure = true;
            # Never strip or patch Apple binaries
            dontFixup = true;

            buildPhase = ''
              runHook preBuild

              mkdir ios macos tvos
              tar -xf ${fetch "ios"} -C ios
              tar -xf ${fetch "macos"} -C macos
              tar -xf ${fetch "tvos"} -C tvos

              # Directory names inside the archives vary between releases
              python3 ${mergeXcframeworks} VLCKit-all.xcframework \
                "$(find macos -type d -name VLCKit.xcframework)" \
                "$(find tvos -type d -name TVVLCKit.xcframework)" \
                "$(find ios -type d -name MobileVLCKit.xcframework)"

              runHook postBuild
            '';

            installPhase = ''
              runHook preInstall

              mkdir -p "$out"
              cp -a VLCKit-all.xcframework "$out/"
              cp "$(find ios -name COPYING.txt | head -n 1)" "$out/LICENSE"

              runHook postInstall
            '';
          };

          # Self-contained Swift package, usable without any server
          local = pkgs.runCommand "vlckit-spm-local-${versions.version}" { } ''
            mkdir -p "$out"
            cp -a ${xcframework}/VLCKit-all.xcframework ${xcframework}/LICENSE "$out/"
            cp -R ${./Sources} "$out/Sources"
            sed 's|^let vlcBinary.*|let vlcBinary = Target.binaryTarget(name: "VLCKit-all", path: "VLCKit-all.xcframework")|' \
              ${./Package.swift} > "$out/Package.swift"
          '';

          zip = pkgs.runCommand "vlckit-all-zip-${versions.version}" { nativeBuildInputs = [ pkgs.zip ]; } ''
            mkdir -p "$out"
            cp -R ${xcframework}/VLCKit-all.xcframework .
            chmod -R u+w VLCKit-all.xcframework

            # Fixed timestamps and file order give a reproducible archive.
            # -y keeps the symlinks of the macOS framework.
            find VLCKit-all.xcframework -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
            find VLCKit-all.xcframework | LC_ALL=C sort \
              | TZ=UTC zip -X -y -q "$out/VLCKit-all.xcframework.zip" -@

            cp ${xcframework}/LICENSE "$out/LICENSE"
          '';

          # nix run .#prepare-release -- <tag> <repository-url> [output-directory]
          prepare-release = pkgs.writeShellApplication {
            name = "vlckit-prepare-release";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.gnused
            ];
            text = ''
              if [ "$#" -lt 2 ]; then
                echo "usage: nix run .#prepare-release -- <tag> <repository-url> [output-directory]" >&2
                exit 1
              fi
              tag=$1
              repository=''${2%/}
              out=''${3:-result-release}

              # GitHub release asset URL
              url="$repository/releases/download/$tag/VLCKit-all.xcframework.zip"
              checksum=$(sha256sum ${zip}/VLCKit-all.xcframework.zip | cut -d ' ' -f 1)

              mkdir -p "$out"

              # Copy the release archive and license
              install -m 644 ${zip}/VLCKit-all.xcframework.zip ${zip}/LICENSE "$out/"

              # Update the binary target URL and checksum in Package.swift
              sed "s|^let vlcBinary.*|let vlcBinary = Target.binaryTarget(name: \"VLCKit-all\", url: \"$url\", checksum: \"$checksum\")|" \
                ${./Package.swift} > "$out/Package.swift"

              # Update the repository URL and version in the README
              sed -E \
                -e 's|(\.package\(url: ")[^"]+|\1'"$repository"'|' \
                -e 's|(exact: ")[^"]+|\1'"$tag"'|' \
                ${./README.md} > "$out/README.md"
            '';
          };

          # nix run .#update, from the repository root
          update = pkgs.writeShellApplication {
            name = "vlckit-update";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.curl
              pkgs.gnugrep
              pkgs.jq
            ];
            text = ''
              # Only archives named <name>-<version>-<commit>-<commit>.tar.xz are
              # considered. The latest version available for all platforms wins.
              base=''${INDEX_URL:-https://download.videolan.org/cocoapods/prod}
              fetch() {
                curl -fsSL --retry 3 --proto '=https,file' --proto-redir '=https' "$@"
              }

              index=$(fetch "$base/")

              files() {
                grep -oE "href=\"$1-3\.[0-9]+\.[0-9]+-[0-9a-f]+-[0-9a-f]+\.tar\.xz\"" <<<"$index" \
                  | cut -d '"' -f 2
              }
              versions_of() {
                files "$1" | cut -d - -f 2 | sort -u
              }

              common=$(comm -12 <(versions_of MobileVLCKit) <(versions_of VLCKit))
              common=$(comm -12 <(echo "$common") <(versions_of TVVLCKit))
              version=$(sort -V <<<"$common" | tail -n 1)
              if [ -z "$version" ]; then
                echo "no version available for all platforms in $base" >&2
                exit 1
              fi

              tmp=$(mktemp -d)
              trap 'rm -rf "$tmp"' EXIT

              json=$(jq -n --arg v "$version" '{ version: $v }')
              for entry in ios:MobileVLCKit macos:VLCKit tvos:TVVLCKit; do
                platform=''${entry%:*}
                name=''${entry#*:}
                file=$(files "$name" | grep -F -- "-$version-" | sort | tail -n 1)
                url="$base/$file"

                # The index has no checksums: hash the archive when it is new
                sha256=$(jq -r --arg u "$url" '.[] | objects | select(.url == $u) | .sha256' versions.json)
                if [ -z "$sha256" ]; then
                  fetch -o "$tmp/$file" "$url"
                  sha256=$(sha256sum "$tmp/$file" | cut -d ' ' -f 1)
                fi

                json=$(jq --arg p "$platform" --arg u "$url" --arg s "$sha256" \
                  '.[$p] = { url: $u, sha256: $s }' <<<"$json")
              done

              echo "$json" > versions.json
              echo "VLCKit $version"
            '';
          };

          app = program: {
            type = "app";
            program = nixpkgs.lib.getExe program;
          };
        in
        {
          packages = {
            default = local;
            inherit zip;
          };
          apps = {
            prepare-release = app prepare-release;
            update = app update;
          };
        };
    in
    {
      packages = forAllSystems (system: (perSystem system).packages);
      apps = forAllSystems (system: (perSystem system).apps);
    };
}

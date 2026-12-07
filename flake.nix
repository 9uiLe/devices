{
  description = "Pinned development tools for the Devices macOS app";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      system = "aarch64-darwin";
      pkgs = import nixpkgs { inherit system; };
      androidPkgs = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
      };
      axe = pkgs.stdenvNoCC.mkDerivation {
        pname = "axe";
        version = "2.2.0";
        src = pkgs.fetchurl {
          url = "https://github.com/cameroncooke/AXe/releases/download/v2.2.0/AXe-macOS-v2.2.0-universal.tar.gz";
          sha256 = "456772eeec29cc3a4bcdf7f8fa46dfea39aa5e21350feea027e7e7c2f1c76922";
        };
        sourceRoot = ".";
        dontBuild = true;
        dontFixup = true;
        installPhase = ''
          runHook preInstall
          mkdir -p "$out/libexec/axe" "$out/bin"
          cp -R axe AXe_AXe.bundle Frameworks "$out/libexec/axe/"
          ln -s "$out/libexec/axe/axe" "$out/bin/axe"
          runHook postInstall
        '';
      };

      cargoVendor = pkgs.rustPlatform.importCargoLock {
        lockFile = ./Rust/DevicesCore/Cargo.lock;
      };

      e2ePnpm = pkgs.pnpm_11.override {
        nodejs-slim = pkgs.nodejs-slim_24;
        version = "11.29.0";
        hash = "sha512-2RP5s3zV/meABS6Al3Ttq7e9z2mm5tm4/Ts4vAUvqKfYkbbCAaOPtQSgf/zi5ejCYu9U+49X22LyLTU6MLyKlg==";
      };
      e2eSource = pkgs.lib.fileset.toSource {
        root = ./e2e;
        fileset = pkgs.lib.fileset.unions [
          ./e2e/package.json
          ./e2e/pnpm-lock.yaml
          ./e2e/pnpm-workspace.yaml
        ];
      };
      e2eDependencies = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
        pname = "devices-e2e-dependencies";
        version = "0.26.1";
        src = e2eSource;
        nativeBuildInputs = [ e2ePnpm pkgs.pnpmConfigHook ];
        pnpmDeps = pkgs.fetchPnpmDeps {
          inherit (finalAttrs) pname version src;
          pnpm = e2ePnpm;
          fetcherVersion = 5;
          hash = "sha256-xFVqtYfggGSgcisCAP4LgRwdIRdkbOIhQkAgDL22dLU=";
        };
        dontBuild = true;
        dontFixup = true;
        installPhase = ''
          runHook preInstall
          mkdir -p "$out"
          cp -R node_modules "$out/"
          runHook postInstall
        '';
      });

      androidSdk =
        (androidPkgs.androidenv.override { licenseAccepted = true; }).composeAndroidPackages {
          toolsVersion = null;
          buildToolsVersions = [ "37.0.0" ];
          includeEmulator = true;
          includeSystemImages = true;
          includeCmake = false;
          includeNDK = false;
          platformVersions = [ "32" ];
          systemImageTypes = [ "google_apis" ];
          abiVersions = [ "arm64-v8a" ];
        };

      baseShell = {
        packages = with pkgs; [
          axe
          bash
          cargo
          coreutils
          gawk
          gnugrep
          gnused
          python3
          rustc
          rustfmt
        ];
        DEVICES_AXE = "${axe}/libexec/axe/axe";
        DEVICES_ADB = "";
        DEVICES_CARGO = "${pkgs.cargo}/bin/cargo";
        DEVICES_CARGO_VENDOR = toString cargoVendor;
        DEVICES_RUSTC = "${pkgs.rustc}/bin/rustc";
        DEVICES_XCODE_BUILD = "27A266a";
        DEVICES_IOS_RUNTIME_BUILD = "24A434";
        shellHook = ''
          if [ -z "''${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode-27.0.0.app/Contents/Developer ]; then
            export DEVELOPER_DIR=/Applications/Xcode-27.0.0.app/Contents/Developer
          fi
        '';
      };
      androidShell = baseShell // {
        packages = baseShell.packages ++ [ pkgs.jdk17 ];
        ANDROID_HOME = "${androidSdk.androidsdk}/libexec/android-sdk";
        ANDROID_SDK_ROOT = "${androidSdk.androidsdk}/libexec/android-sdk";
        DEVICES_ADB = "${androidSdk.androidsdk}/libexec/android-sdk/platform-tools/adb";
        JAVA_HOME = pkgs.jdk17.home;
        shellHook = baseShell.shellHook + ''
          export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
        '';
      };
    in
    {
      packages.${system} = {
        inherit axe;
        e2e-pnpm = e2ePnpm;
        e2e-dependencies = e2eDependencies;
        # Selecting this output requires acceptance of the Android SDK license.
        android-sdk = androidSdk.androidsdk;
      };

      devShells.${system} = {
        default = pkgs.mkShellNoCC baseShell;
        android = pkgs.mkShellNoCC androidShell;
        e2e = pkgs.mkShellNoCC (androidShell // {
          packages = androidShell.packages ++ [ pkgs.nodejs_24 e2ePnpm ];
          DEVICES_E2E_DEPENDENCIES = "${e2eDependencies}/node_modules";
        });
      };

      formatter.${system} = pkgs.nixfmt;
    };
}

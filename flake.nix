{
  description = "Coiman IDE: a code editor and IDE written in Rust, without Electron";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs, ... }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
          };
          lib = pkgs.lib;

          version = "0.10.0";

          # The portable archive from
          # https://github.com/ManuelCoimbra/coiman-ide/releases — already laid
          # out as bin/, share/coiman-ide/extensions/, icons and a .desktop file.
          releaseAssets = {
            x86_64-linux = {
              url = "https://github.com/ManuelCoimbra/coiman-ide/releases/download/v${version}/coiman-ide-${version}-linux-x86_64.tar.gz";
              hash = "sha256-vz/4KXS9NE/ZlxH1VmzFtVmKIdOPGPitQRj6Hnn/b7o=";
            };
            aarch64-linux = {
              url = "https://github.com/ManuelCoimbra/coiman-ide/releases/download/v${version}/coiman-ide-${version}-linux-aarch64.tar.gz";
              hash = "sha256-MKPto+QObKz/KXeumA2GDOMTRggryuvy2x2bLZWcEJI=";
            };
          };

          # CodeLLDB (https://github.com/vadimcn/codelldb), the DAP adapter Coiman
          # IDE debugs Rust and C/C++ through. Pinned per release, hash-checked.
          codelldbReleases = {
            x86_64-linux = {
              url = "https://github.com/vadimcn/codelldb/releases/download/v1.12.3/codelldb-linux-x64.vsix";
              hash = "sha256-HNfzhlmAIrUaW5O5/6I+gSsj9RnP4YMzhOxL70v9G+E=";
            };
            aarch64-linux = {
              url = "https://github.com/vadimcn/codelldb/releases/download/v1.12.3/codelldb-linux-arm64.vsix";
              hash = "sha256-CIf2fUQFVGF4lCZvgHBrcAkHw2uV5uSdI7laDgUxgQE=";
            };
          };

          # The .vsix is a zip holding an `extension/` folder with adapter/codelldb
          # and lldb/. Prebuilt ELF binaries: autoPatchelf fixes their interpreter
          # and library paths for NixOS. libpython312.so sits next to liblldb.so
          # and is found through its $ORIGIN RUNPATH, so it stays "missing" to
          # autoPatchelf on purpose.
          codelldb = pkgs.stdenv.mkDerivation {
            pname = "codelldb";
            version = "1.12.3";
            src = pkgs.fetchurl codelldbReleases.${system};
            nativeBuildInputs = [
              pkgs.autoPatchelfHook
              pkgs.unzip
            ];
            dontUnpack = true;
            installPhase = ''
              runHook preInstall
              unzip -q "$src" -d contents
              mkdir -p "$out"
              cp -a contents/extension/. "$out/"
              addAutoPatchelfSearchPath --no-recurse \
                ${pkgs.zlib}/lib \
                ${pkgs.stdenv.cc.cc.lib}/lib \
                ${pkgs.glibc}/lib
              runHook postInstall
            '';
            autoPatchelfIgnoreMissingDeps = [ "libpython312.so" ];
            # autoPatchelf leaves libc to the loader's default path, which on
            # NixOS is /lib — keep the Nix glibc in the RUNPATH instead.
            appendRunpaths = [ "${pkgs.glibc}/lib" ];
          };

          # The release binary is a foreign ELF (/lib64 interpreter). Point it at
          # the Nix loader and libraries; everything else it needs (OpenGL, X11,
          # Wayland, xkbcommon) is dlopened at runtime and exported by the wrapper.
          ide = pkgs.stdenv.mkDerivation {
            pname = "coiman-ide";
            inherit version;
            src = pkgs.fetchurl releaseAssets.${system};
            nativeBuildInputs = [ pkgs.patchelf ];
            dontUnpack = true;
            installPhase = ''
              runHook preInstall
              tar xzf "$src"
              dir=$(echo coiman-ide-*-linux-*)
              # libexec/ keeps current_exe() inside this output, so the IDE still
              # finds share/coiman-ide/extensions next to it.
              mkdir -p "$out/libexec"
              mv "$dir/bin/coiman-ide" "$out/libexec/coiman-ide"
              cp -a "$dir/share" "$out/share"
              patchelf \
                --set-interpreter ${pkgs.stdenv.cc.bintools.dynamicLinker} \
                --set-rpath "${lib.makeLibraryPath [ pkgs.stdenv.cc.cc.lib pkgs.glibc ]}" \
                "$out/libexec/coiman-ide"
              runHook postInstall
            '';
          };

          # Runtime-only libraries dlopened by winit/glutin at startup; they are
          # not in the binary's RUNPATH, so the wrapper exports them.
          runtimeLibs = [
            pkgs.libGL
            pkgs.libglvnd
            pkgs.libxkbcommon
            pkgs.wayland
            pkgs.libX11
            pkgs.libxcb
            pkgs.libXrandr
            pkgs.libXi
            pkgs.libXcursor
            pkgs.libXinerama
            pkgs.libXext
            pkgs.libXfixes
            pkgs.libXrender
            pkgs.libXau
            pkgs.libXdmcp
            pkgs.libxshmfence
            pkgs.fontconfig
            pkgs.freetype
          ];

          # bin/coiman-ide: seeds CodeLLDB into the IDE's config dir on first run
          # (exactly where its own downloader would put it) unless the user
          # already has one, then execs the real binary.
          wrapper = pkgs.writeShellScriptBin "coiman-ide" ''
            codelldb_dir="''${XDG_CONFIG_HOME:-$HOME/.config}/coiman-ide/codelldb"
            if [ ! -e "$codelldb_dir/extension/adapter/codelldb" ]; then
              mkdir -p "$codelldb_dir"
              ln -sfn ${codelldb} "$codelldb_dir/extension"
            fi
            export LD_LIBRARY_PATH="${lib.makeLibraryPath runtimeLibs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
            exec ${ide}/libexec/coiman-ide "$@"
          '';

          app = pkgs.runCommand "coiman-ide" { } ''
            mkdir -p "$out/bin"
            cp ${wrapper}/bin/coiman-ide "$out/bin/coiman-ide"
            cp -r ${ide}/libexec "$out/libexec"
            cp -r ${ide}/share "$out/share"
          '';
        in
        {
          default = app;
          coiman-ide = app;
          ide = ide;
          codelldb = codelldb;
        }
      );

      devShells = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        {
          default = pkgs.mkShell {
            packages = with pkgs; [
              cargo
              rustc
              rustfmt
              clippy
              pkg-config
              libGL
              libglvnd
              libxkbcommon
              wayland
              libX11
              libxcb
              libXrandr
              libXi
              libXcursor
              libXinerama
              libXext
              libXfixes
            ];
            shellHook = ''
              echo "CodeLLDB adapter: ${self.packages.${system}.codelldb}/adapter/codelldb"
              echo "(set debug.codelldb_path in Coiman IDE settings to use it)"
            '';
          };
        }
      );
    };
}

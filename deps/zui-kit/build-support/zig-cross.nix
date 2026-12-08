# Copyright (c) 2026 Bintis@Xiryn
# SPDX-License-Identifier: MIT
{ pkgs, zig, name, host, cc, system, processor, zlibFlags ? null, toolsDir ? null }:
let
  darwinClang = ''
    zig="''${ZUI_ZIG_EXE:-zig}"
    driver=cc
    args=()
    skip_next=0
    for arg in "$@"; do
        if (( skip_next )); then
            skip_next=0
            continue
        fi
        case "$arg" in
            -liconv) ;;
            -Wl,-dynamic,-search_paths_first|-Wl,-single_module|-Wl,-read_only_relocs,suppress) ;;
            -dynamiclib|-bundle) args+=("-shared") ;;
            -Wl,-install_name,*) args+=("''${arg%%,-current_version*}") ;;
            --target=*) ;;
            -target) skip_next=1 ;;
            *.cc|*.cpp|*.cxx|*.C) driver=c++; args+=("$arg") ;;
            *) args+=("$arg") ;;
        esac
    done
    if [[ -n "''${SDKROOT:-}" ]]; then
        args+=("-isysroot" "$SDKROOT" "-L$SDKROOT/usr/lib" "-F$SDKROOT/System/Library/Frameworks")
    fi
    exec "$zig" "$driver" -target aarch64-macos "''${args[@]}"
  '';
  mingwGcc = ''
    zig="''${ZUI_ZIG_EXE:-zig}"
    driver=cc
    args=()
    has_link=0
    for arg in "$@"; do
        case "$arg" in
            --target=x86_64-pc-windows-gnu)
                args+=("-target" "x86_64-windows-gnu")
                ;;
            -Wl,*.def)
                args+=("''${arg#-Wl,}")
                ;;
            -Wl,-Bdynamic|-Wl,-Bstatic)
                ;;
            -Wl,--enable-auto-image-base|-Wl,--disable-auto-image-base)
                ;;
            -Wl,--pic-executable,-e,mainCRTStartup)
                args+=("-Wl,--dynamicbase,-e,mainCRTStartup")
                ;;
            -lmsvcrt|-lmingwex|-lmingw32|-lgcc|-lgcc_eh|-l:libpthread.a)
                ;;
            -nodefaultlibs)
                ;;
            *.cc|*.cpp|*.cxx|*.C)
                driver=c++
                args+=("$arg")
                ;;
            *.o|*.obj|-shared)
                has_link=1
                args+=("$arg")
                ;;
            *)
                args+=("$arg")
                ;;
        esac
    done
    if (( has_link )); then
        args+=("-lc++")
    fi
    exec "$zig" "$driver" -target x86_64-windows-gnu "''${args[@]}"
  '';
  ccScript = if system == "Darwin" then darwinClang else mingwGcc;
  tools =
    if toolsDir != null then
      pkgs.runCommand "zui-zig-cross-tools" { } ''
        mkdir -p "$out"
        cp -r ${toolsDir} "$out/bin"
        chmod -R u+w "$out/bin"
        patchShebangs "$out/bin"
      ''
    else
      pkgs.symlinkJoin {
        name = "zui-zig-cross-tools";
        paths = [
          (pkgs.writeShellScriptBin "${host}-${cc}" ccScript)
          (pkgs.writeShellScriptBin "${host}-ar" ''exec "''${ZUI_ZIG_EXE:-zig}" ar "$@"'')
          (pkgs.writeShellScriptBin "${host}-ranlib" ''exec "''${ZUI_ZIG_EXE:-zig}" ranlib "$@"'')
        ];
      };
  cross = drv: drv.overrideAttrs (old: {
    nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ tools ];
    configureFlags = (old.configureFlags or [ ]) ++ [ "--host=${host}" "--disable-shared" ];
    cmakeFlags = (old.cmakeFlags or [ ])
      ++ [ "-DCMAKE_SYSTEM_NAME=${system}" "-DCMAKE_SYSTEM_PROCESSOR=${processor}" ];
    dontDisableStatic = true;
    dontStrip = true;
    doCheck = false;
    doInstallCheck = false;
    env = (old.env or { }) // { ZUI_ZIG_EXE = "${zig}/bin/zig"; CHOST = host; };
    preUnpack = ''
      export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig" ZIG_LOCAL_CACHE_DIR="$TMPDIR/zig"
      export CC=${host}-${cc} CXX=${host}-${cc} AR=${host}-ar RANLIB=${host}-ranlib
    '' + (old.preUnpack or "");
  });
  static = cross (pkgs.zlib.override { shared = false; });
  zlib = if zlibFlags == null then static else static.overrideAttrs (old: {
    makeFlags = (old.makeFlags or [ ]) ++ zlibFlags;
  });
  libpng = cross ((pkgs.libpng.override { inherit zlib; }).overrideAttrs {
    configureFlags = [ "CPPFLAGS=-I${zlib.dev}/include" "LDFLAGS=-L${zlib}/lib" ];
  });
  jpeg = cross (pkgs.libjpeg_turbo.override { enableStatic = true; enableShared = false; });
in
{
  inherit cross zlib;
  freetype = "${import ./freetype.nix { inherit pkgs cross; }}";
  harfbuzz = "${import ./harfbuzz.nix { inherit pkgs cross; }}";
  pictures = "${pkgs.symlinkJoin {
    name = "zui-${name}-pictures";
    paths = map pkgs.lib.getLib [ libpng zlib jpeg ];
  }}";
}

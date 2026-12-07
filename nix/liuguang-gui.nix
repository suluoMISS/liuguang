{
  lib,
  stdenv,
  zig,
  pkg-config,
  makeWrapper,
  wayland,
  wayland-scanner,
  wayland-protocols,
  wlr-protocols,
  freetype,
  harfbuzz,
  fontconfig,
  libxkbcommon,
  libpng,
  vulkan-headers,
  vulkan-loader,
  zuiSrc ? null,
  version,
}:

stdenv.mkDerivation {
  pname = "liuguang-gui";
  inherit version;

  src = lib.cleanSource ./..;

  nativeBuildInputs = [
    zig
    pkg-config
    makeWrapper
    wayland-scanner
  ];

  buildInputs = [
    wayland
    wayland-protocols
    wlr-protocols
    freetype
    harfbuzz
    fontconfig
    libxkbcommon
    libpng
    vulkan-headers
    vulkan-loader
  ];

  dontConfigure = true;

  buildPhase = ''
    runHook preBuild
    export HOME="$TMPDIR"
    export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
    export LIUGUANG_WAYLAND_PROTOCOLS="${wayland-protocols}/share/wayland-protocols"
    export LIUGUANG_WLR_PROTOCOLS="${wlr-protocols}/share/wlr-protocols"
    export RYN_VULKAN_INCLUDE="${vulkan-headers}/include"
    export LIUGUANG_VULKAN_LOADER_LIB="${vulkan-loader}/lib"
    zig build -Ddaemon=false -Dctl=false -Doptimize=ReleaseSmall ${lib.optionalString (zuiSrc != null) ''-Dzui-dir="${zuiSrc}"''} --prefix "$out"
    runHook postBuild
  '';

  doCheck = true;

  checkPhase = ''
    runHook preCheck
    export HOME="$TMPDIR"
    export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
    export LIUGUANG_WAYLAND_PROTOCOLS="${wayland-protocols}/share/wayland-protocols"
    export LIUGUANG_WLR_PROTOCOLS="${wlr-protocols}/share/wlr-protocols"
    export RYN_VULKAN_INCLUDE="${vulkan-headers}/include"
    export LIUGUANG_VULKAN_LOADER_LIB="${vulkan-loader}/lib"
    zig build test -Ddaemon=false -Dctl=false ${lib.optionalString (zuiSrc != null) ''-Dzui-dir="${zuiSrc}"''}
    runHook postCheck
  '';

  dontInstall = true;

  postFixup = ''
    install -Dm0644 packaging/liuguang-gui.desktop $out/share/applications/liuguang-gui.desktop
    install -Dm0644 packaging/icons/liuguang.svg $out/share/icons/hicolor/scalable/apps/liuguang.svg
    for size in 16 24 32 48 64 128 256 512; do
      install -Dm0644 packaging/icons/liuguang-$size.png \
        $out/share/icons/hicolor/''${size}x''${size}/apps/liuguang.png
    done
    wrapProgram $out/bin/liuguang-gui \
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ vulkan-loader ]}"
  '';

  meta = {
    description = "ZUI/Vulkan 1.3 control panel for the Liuguang live wallpaper daemon";
    homepage = "https://github.com/suluoMISS/liuguang";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "liuguang-gui";
  };
}

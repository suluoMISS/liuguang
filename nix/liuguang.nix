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
  libdrm,
  libva,
  vulkan-headers,
  vulkan-loader,
  ffmpeg,
  version,
}:

stdenv.mkDerivation {
  pname = "liuguang";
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
    libdrm
    libva
    vulkan-headers
    vulkan-loader
    ffmpeg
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
    export LIUGUANG_LIBVA_LIB="${libva}/lib"
    zig build -Dgui=false -Doptimize=ReleaseFast --prefix "$out"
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
    export LIUGUANG_LIBVA_LIB="${libva}/lib"
    zig build check -Dgui=false
    runHook postCheck
  '';

  dontInstall = true;

  postFixup = ''
    install -Dm0644 packaging/liuguang.service $out/lib/systemd/system/liuguang.service
    install -Dm0644 packaging/liuguang-user.service $out/lib/systemd/user/liuguang.service
    install -Dm0644 packaging/liuguang-user.service $out/share/systemd/user/liuguang.service
    install -Dm0644 packaging/liuguang.sysusers $out/lib/sysusers.d/liuguang.conf
    install -Dm0644 packaging/liuguang.tmpfiles $out/lib/tmpfiles.d/liuguang.conf
    substituteInPlace $out/lib/systemd/system/liuguang.service $out/lib/systemd/user/liuguang.service $out/share/systemd/user/liuguang.service \
      --replace-quiet /usr/bin/ $out/bin/ \
      --replace-quiet /usr/share/doc/liuguang/ $out/share/doc/liuguang/
    install -Dm0644 config/example.toml $out/share/liuguang/config.example.toml
    install -Dm0644 README.md $out/share/doc/liuguang/README.md
    install -Dm0644 -t $out/share/doc/liuguang docs/*.md
    wrapProgram $out/bin/liuguang \
      --set-default MALLOC_ARENA_MAX 2 \
      --set-default MALLOC_MMAP_THRESHOLD_ 131072 \
      --set-default MALLOC_TRIM_THRESHOLD_ 65536 \
      --set-default MESA_SHADER_CACHE_DISABLE 1 \
      --prefix PATH : "${lib.makeBinPath [ ffmpeg ]}" \
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ vulkan-loader libva ffmpeg.lib ]}"
  '';

  meta = {
    description = "Zero-copy Wayland/DRM live wallpaper daemon (Zig + Vulkan Video / VA-API DMA-BUF)";
    homepage = "https://github.com/suluoMISS/liuguang";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "liuguang";
  };
}

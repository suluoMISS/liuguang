# Copyright (c) 2026 Bintis@Xiryn
# SPDX-License-Identifier: MIT
{ pkgs, cross ? null }:
let
  windows = cross != null;
  build = if windows then cross else pkgs.lib.id;
  brotli = build (pkgs.brotli.override { staticOnly = true; });
  image = if windows then "no" else "yes";
in
build (pkgs.stdenv.mkDerivation {
  pname = "zui-freetype";
  version = pkgs.freetype.version;
  src = pkgs.freetype.src;
  nativeBuildInputs = [ pkgs.pkg-config ];
  buildInputs = pkgs.lib.optionals (!windows) [ pkgs.zlib pkgs.libpng ] ++ [ brotli ];
  hardeningDisable = [ "fortify" "fortify3" ];
  configureFlags = [
    "--enable-static" "--disable-shared"
    "--with-zlib=${image}" "--with-png=${image}" "--with-brotli=yes"
    "--with-bzip2=no" "--with-harfbuzz=no" "--with-librsvg=no"
  ];
  env.CFLAGS = "-O2 -fPIC -ffunction-sections -fdata-sections";
  dontDisableStatic = true;
  postInstall = ''
    mkdir -p "$out/share/zui-third-party/freetype" "$out/share/zui-third-party/brotli"
    cp LICENSE.TXT docs/FTL.TXT "$out/share/zui-third-party/freetype/"
    cp ${pkgs.brotli.src}/LICENSE "$out/share/zui-third-party/brotli/"
    mkdir -p "$out/lib"
    cp ${brotli.lib or brotli}/lib/libbrotlidec.a ${brotli.lib or brotli}/lib/libbrotlicommon.a "$out/lib/"
  '';
})

# Copyright (c) 2026 Bintis@Xiryn
# SPDX-License-Identifier: MIT
{ pkgs, cross ? null }:
let
  posix = pkgs.lib.optionalString (cross == null)
    "-DHAVE_PTHREAD=1 -DHAVE_MMAP=1 -DHAVE_SYS_MMAN_H=1 -DHAVE_UNISTD_H=1 -DHAVE_MPROTECT=1 \\
      -DHAVE_SYSCONF=1 -DHAVE_GETPAGESIZE=1 ";
in
(if cross == null then pkgs.lib.id else cross) (pkgs.stdenv.mkDerivation {
  pname = "zui-harfbuzz";
  version = pkgs.harfbuzz.version;
  src = pkgs.harfbuzz.src;
  dontConfigure = true;
  hardeningDisable = [ "fortify" "fortify3" ];
  buildPhase = ''
    $CXX -std=c++17 -O2 -fPIC -fno-exceptions -fno-rtti -fno-threadsafe-statics \
      -fvisibility-inlines-hidden -ffunction-sections -fdata-sections \
      ${posix}-DHAVE_ATEXIT=1 -DHB_NO_PRAGMA_GCC_DIAGNOSTIC_ERROR \
      -c src/harfbuzz.cc -o harfbuzz.o
    $AR rcs libharfbuzz.a harfbuzz.o
  '';
  installPhase = ''
    mkdir -p "$out/lib" "$out/include/harfbuzz" "$out/share/zui-third-party/harfbuzz"
    cp libharfbuzz.a "$out/lib/"
    cp src/hb.h src/hb-*.h "$out/include/harfbuzz/"
    cp COPYING "$out/share/zui-third-party/harfbuzz/"
  '';
})

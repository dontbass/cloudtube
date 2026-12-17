#!/usr/bin/env bash
# Движок обхода замедления ByeDPI (third_party/byedpi, MIT) для Android: отдельная программа
# под каждый процессор, кладётся в jniLibs под именем libciadpi.so — так Android распаковывает
# её вместе с библиотеками приложения и разрешает запускать (lib/cloudtube/nodpi.dart).
set -euo pipefail
cd "$(dirname "$0")/.."
NDK="${ANDROID_NDK_LATEST_HOME:-${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}}"
[ -d "$NDK" ] || { echo "нет Android NDK" >&2; exit 1; }
TC="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
SRC=third_party/byedpi
OUT=android/app/src/main/jniLibs
API=24
for pair in "arm64-v8a:aarch64-linux-android" "armeabi-v7a:armv7a-linux-androideabi" "x86_64:x86_64-linux-android"; do
  abi=${pair%%:*}; tgt=${pair#*:}
  mkdir -p "$OUT/$abi"
  "$TC/${tgt}${API}-clang" -D_DEFAULT_SOURCE -I"$SRC" -std=c99 -O2 -fPIE -pie -s \
    -o "$OUT/$abi/libciadpi.so" \
    $SRC/packets.c $SRC/main.c $SRC/conev.c $SRC/proxy.c $SRC/desync.c $SRC/mpool.c $SRC/extend.c
  echo "$abi: $(stat -c %s "$OUT/$abi/libciadpi.so") байт"
done

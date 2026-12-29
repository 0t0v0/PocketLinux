#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE="$ROOT/PocketLinux/Core"
BUILD="/tmp/pocketlinux-core-test"
mkdir -p "$BUILD"

CC="${CC:-clang}"
CFLAGS=(
  -O2 -Wall -Wno-unused-function -Wno-unused-variable -Wno-sign-compare
  -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -D_GNU_SOURCE
  -DCONFIG_VERSION='"2019-12-21"'
  -DCONFIG_RISCV_MAX_XLEN=64
  -DCONFIG_SLIRP
  -DTINYEMU_EMBEDDED
  -I"$CORE/include"
  -I"$CORE/tinyemu"
)

SRCS=(
  "$CORE/tinyemu_bridge.c"
  "$CORE/tinyemu/virtio.c"
  "$CORE/tinyemu/pci.c"
  "$CORE/tinyemu/fs.c"
  "$CORE/tinyemu/fs_disk.c"
  "$CORE/tinyemu/fs_utils.c"
  "$CORE/tinyemu/cutils.c"
  "$CORE/tinyemu/iomem.c"
  "$CORE/tinyemu/simplefb.c"
  "$CORE/tinyemu/json.c"
  "$CORE/tinyemu/machine.c"
  "$CORE/tinyemu/riscv_machine.c"
  "$CORE/tinyemu/riscv_cpu32.c"
  "$CORE/tinyemu/riscv_cpu64.c"
  "$CORE/tinyemu/softfp.c"
  "$CORE/tinyemu/slirp/bootp.c"
  "$CORE/tinyemu/slirp/ip_icmp.c"
  "$CORE/tinyemu/slirp/mbuf.c"
  "$CORE/tinyemu/slirp/slirp.c"
  "$CORE/tinyemu/slirp/tcp_output.c"
  "$CORE/tinyemu/slirp/cksum.c"
  "$CORE/tinyemu/slirp/ip_input.c"
  "$CORE/tinyemu/slirp/misc.c"
  "$CORE/tinyemu/slirp/socket.c"
  "$CORE/tinyemu/slirp/tcp_subr.c"
  "$CORE/tinyemu/slirp/udp.c"
  "$CORE/tinyemu/slirp/if.c"
  "$CORE/tinyemu/slirp/ip_output.c"
  "$CORE/tinyemu/slirp/sbuf.c"
  "$CORE/tinyemu/slirp/tcp_input.c"
  "$CORE/tinyemu/slirp/tcp_timer.c"
)

echo "Compiling PocketLinux Core with $CC..."
"$CC" "${CFLAGS[@]}" "${SRCS[@]}" "$ROOT/scripts/test_bridge.c" -o "$BUILD/test_bridge" -lpthread -lz -lm
echo "Build succeeded: $BUILD/test_bridge"

if [[ "${1:-}" == "--boot" ]]; then
  IMG_DIR="/tmp/pocketlinux-riscv-img"
  if [[ ! -f "$IMG_DIR/diskimage-linux-riscv-2018-09-23/bbl64.bin" ]]; then
    mkdir -p "$IMG_DIR"
    echo "Downloading sample RISC-V Linux image..."
    curl -fsSL -o "$IMG_DIR/image.tar.gz" https://bellard.org/tinyemu/diskimage-linux-riscv-2018-09-23.tar.gz
    tar -xzf "$IMG_DIR/image.tar.gz" -C "$IMG_DIR"
  fi
  D="$IMG_DIR/diskimage-linux-riscv-2018-09-23"
  ls -lh "$D"
  "$BUILD/test_bridge" "$D/bbl64.bin" "$D/kernel-riscv64.bin" "$D/root-riscv64.bin"
fi

#!/bin/sh
# Run the kernel built by Cargo in QEMU via a BIOS-bootable GRUB ISO.
#
# Cargo invokes the runner as: .cargo/runner.sh <path-to-kernel> [args...]
# Any extra args after `cargo run --` are forwarded to QEMU, e.g.
#   cargo run -- -display curses
set -eu
cd "$(dirname "$0")/.."

kernel="$1"
shift

[ -f "$kernel" ] || {
    echo "kernel not found: $kernel" >&2
    exit 1
}

mkdir -p build
iso=build/oslearning-bios.iso
rm -rf build/bios-iso
mkdir -p build/bios-iso/boot/grub
cp "$kernel" build/bios-iso/oslearning
cp grub.cfg build/bios-iso/boot/grub/grub.cfg
grub-mkrescue -o "$iso" build/bios-iso >/dev/null

# QEMU's default firmware is SeaBIOS (BIOS). GRUB's multiboot2 loader then
# switches the VGA to 80x25 text mode, so writes to 0xB8000 are visible.
exec qemu-system-x86_64 -m 512 -serial mon:stdio -vga std -cdrom "$iso" "$@"

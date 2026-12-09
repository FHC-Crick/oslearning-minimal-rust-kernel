#!/bin/sh
# Regenerate the BIOS-bootable hybrid ISO template.
#
# The ISO is built once with grub-mkrescue and contains a 17 MiB FAT
# partition (16 MiB usable, appended as partition 4) holding only the kernel.
# The runner updates a copy of that partition under target/ with mtools, so
# grub-mkrescue and xorriso are not needed at run time (which also makes
# `cargo run` work on macOS).
#
# Usage: .cargo/make-bios-template.sh [kernel]
set -eu
cd "$(dirname "$0")/.."

kernel=${1:-target/x86_64-unknown-none/debug/oslearning}
[ -f "$kernel" ] || {
    echo "kernel not found: $kernel (run cargo build first)" >&2
    exit 1
}

image=grub-x86_64-bios-fat.iso
work=build/bios-template
rm -rf "$work"
mkdir -p "$work/iso/boot/grub"
cp grub.cfg "$work/iso/boot/grub/grub.cfg"

# 17 MiB FAT partition: 16 MiB must remain available to the kernel after FAT
# metadata. MBR type 0x06 marks it so the runner can locate its offset without
# any platform-specific partition tools.
mformat -i "$work/kernel-fat.img" -C -T 34816 -N 0x4f534c31 ::
mcopy -i "$work/kernel-fat.img" "$kernel" ::oslearning

# Partition 4 is free in grub-mkrescue's hybrid layout (0-3 are used by the
# ISO/EFI/HFS gaps). Appending it also makes the image bootable as a hard disk.
grub-mkrescue -o "$image" "$work/iso" -- \
    -append_partition 4 0x06 "$work/kernel-fat.img" >/dev/null

rm -rf "$work"
echo "created $image"
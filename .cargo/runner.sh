#!/bin/sh
# Assemble the two boot stages, stitch them with the kernel into a raw BIOS
# disk image, and boot it in QEMU.
#
# Cargo invokes the runner as: .cargo/runner.sh <path-to-kernel> [args...]
# Any extra args after `cargo run --` are forwarded to QEMU, e.g.
#   cargo run -- -display none
set -eu
cd "$(dirname "$0")/.."

kernel="$1"
shift

[ -f "$kernel" ] || {
    echo "kernel not found: $kernel" >&2
    exit 1
}

# Sizes/addresses below must agree with LOADER_SECTOR_SIZE in mbr.asm and
# KERNEL_LBA in bl.asm.
loader_sectors=4
kernel_lba=5

# Binutils prefix: x86_64-elf-* cross tools by default, or the native
# as/ld/objcopy on an x86_64 host. Override with PREFIX=<prefix>.
PREFIX=${PREFIX-x86_64-elf-}
command -v "${PREFIX}as" >/dev/null 2>&1 || PREFIX=

mkdir -p build/boot

# Only the .text section goes into each boot stage. Native binutils on an
# x86_64 host also emits a .note.gnu.property (CET) section at 0x8000;
# `objcopy -O binary` would pad the image out to that address and blow the
# MBR/loader sector budget.
"${PREFIX}as" --32 src/asm/mbr.asm -o build/boot/mbr.o
"${PREFIX}ld" -m elf_i386 -Ttext 0x7c00 -e _start \
    -o build/boot/mbr.elf build/boot/mbr.o
"${PREFIX}objcopy" -O binary -j .text build/boot/mbr.elf build/boot/mbr.bin

# The loader gets the kernel's sector count from the actual image size, so
# the two cannot drift and there is no fixed kernel budget to raise.
"${PREFIX}objcopy" -O binary "$kernel" build/boot/kernel.bin
kernel_bytes=$(wc -c < build/boot/kernel.bin | tr -d ' ')
kernel_sectors=$(( (kernel_bytes + 511) / 512 ))
[ "$kernel_sectors" -ge 1 ] || {
    echo "kernel image is empty" >&2
    exit 1
}

"${PREFIX}as" --32 --defsym KERNEL_SECTORS="$kernel_sectors" \
    src/asm/bl.asm -o build/boot/bl.o
"${PREFIX}ld" -m elf_i386 -Ttext 0x7e00 -e bl_entry \
    -o build/boot/bl.elf build/boot/bl.o
"${PREFIX}objcopy" -O binary -j .text build/boot/bl.elf build/boot/bl.bin

# Fail loudly instead of hanging when a stage outgrew its reserved sectors.
fits() {
    size=$(wc -c < "$1" | tr -d ' ')
    [ "$size" -le "$2" ] || {
        echo "$1: $size bytes, exceeds $2-byte budget" >&2
        exit 1
    }
}
fits build/boot/mbr.bin 512
fits build/boot/bl.bin $((loader_sectors * 512))

# Raw image: zero the reserved sectors, then write each stage at its LBA.
img=build/oslearning.img
dd if=/dev/zero of="$img" bs=512 count=$((kernel_lba + kernel_sectors)) 2>/dev/null
dd if=build/boot/mbr.bin of="$img" bs=512 conv=notrunc,sync seek=0 2>/dev/null
dd if=build/boot/bl.bin of="$img" bs=512 conv=notrunc,sync seek=1 2>/dev/null
dd if=build/boot/kernel.bin of="$img" bs=512 conv=notrunc,sync seek="$kernel_lba" 2>/dev/null

exec qemu-system-x86_64 -m 512 -serial mon:stdio -vga std \
    -drive file="$img",format=raw,if=ide "$@"

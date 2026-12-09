.intel_syntax noprefix
.code16

.equ VIDEO_SEGMENT, 0xb800   /* VGA text mode frame buffer */
.equ ATTRIBUTE, 0x70         /* background 7 (white), foreground 0 (black) */
.equ CODE_SEG, 0x08          /* GDT selector: flat 32-bit code */
.equ DATA_SEG, 0x10          /* GDT selector: flat 32-bit data */

/* Flat address where the Rust image must end up. */
.equ RUST_ORIGIN, 0x100000

/* BIOS disk reads cannot reach above 1MiB reliably: some BIOSes (SeaBIOS)
 * normalize a 0xFFFF:0x0010 destination down to physical 0, so the image is
 * staged below 1MiB and copied up in protected mode. */
.equ RUST_STAGE_ORIGIN, 0x10000

/* LBA after the MBR (0) and the loader (LOADER_SECTOR_SIZE sectors). */
.equ RUST_SECTOR_BASE, 5

/* Sectors reserved for the Rust image; the runner sizes the disk image to
 * match. shortcut: fixed 128KiB budget, raise when the kernel outgrows it. */
.equ RUST_SECTORS, 256

/* Sectors per INT 13h call; larger transfers are not reliable in all BIOSes.
 * GAS intel syntax treats '/' as a comment, so divisions are written as
 * shifts or factored constants. */
.equ RUST_CHUNK, 64
.equ RUST_CHUNKS, RUST_SECTORS >> 6          /* RUST_SECTORS / RUST_CHUNK */
.equ RUST_CHUNK_SEGMENT, RUST_CHUNK * 32     /* (RUST_CHUNK * 512) / 16 */

/* The MBR loads this image at 0x0000:0x7e00; the runner links it there. */

.section .text
.globl bl_entry

bl_entry:
    cld
    mov byte ptr [boot_drive], dl   /* BIOS passes the boot drive in DL */
    call print_banner
    call enable_a20                 /* must precede the 1MiB copy */
    call load_rust
    call setup_gdt
    call enable_32bit_mode

    /* Far jump into the 32-bit code segment; nothing returns here.
       Hand-encoded because GAS intel syntax has no immediate far-jump form. */
    .byte 0x66, 0xea            /* ljmp dword ptr CODE_SEG:code32_entry */
    .long code32_entry
    .word CODE_SEG

print_banner:
    mov ax, VIDEO_SEGMENT
    mov es, ax

    /* Clear the text screen with blank cells. */
    xor di, di
    mov cx, 80 * 25
    mov ax, 0x0720           /* space, light grey on black */
    rep stosw

    /* Draw "BL" in the top-left corner. */
    xor di, di
    mov ax, (ATTRIBUTE << 8) | 0x42    /* 'B' */
    stosw
    mov ax, (ATTRIBUTE << 8) | 0x4c    /* 'L' */
    stosw
    ret

/* Read the Rust image into RUST_STAGE_ORIGIN in RUST_CHUNK-sector calls. */
load_rust:
    mov byte ptr [chunks_left], RUST_CHUNKS
1:
    mov si, offset rust_dap
    mov dl, byte ptr [boot_drive]
    mov ax, 0x4200
    int 0x13
    /* The BIOS may clobber the segment registers; restore them. MOV keeps
       the flags, so the carry from INT 13h is still valid below. */
    mov ax, 0
    mov ds, ax
    mov es, ax
    jc load_error

    /* Advance to the next LBA and staging segment for the next chunk. */
    add dword ptr [rust_dap + 8], RUST_CHUNK
    add word ptr [rust_dap + 6], RUST_CHUNK_SEGMENT
    dec byte ptr [chunks_left]
    jnz 1b
    ret

load_error:
    mov si, offset error_msg
1:
    lodsb
    test al, al
    jz 2f
    mov ah, 0x0e                /* teletype output */
    xor bx, bx                  /* page 0 */
    int 0x10
    jmp 1b
2:
    cli
    hlt
    jmp 2b

error_msg:
    .asciz "Rust load error"

/* shortcut: fast A20 via port 0x92; boards that lack it need the KBC method */
enable_a20:
    in al, 0x92                 /* system control port A */
    or al, 2                    /* A20 gate on */
    and al, 0xfe                /* bit 0 is a CPU reset, keep it clear */
    out 0x92, al
    ret

setup_gdt:
    lgdt [gdt_ptr]
    ret

enable_32bit_mode:
    cli
    mov eax, cr0
    or al, 1                    /* CR0.PE: enter protected mode */
    mov cr0, eax
    ret

.balign 8
gdt:
    .quad 0                     /* null descriptor */
gdt_code:                       /* base 0, limit 4 GiB, 32-bit code, ring 0 */
    .word 0xffff, 0
    .byte 0, 0x9a, 0xcf, 0
gdt_data:                       /* base 0, limit 4 GiB, 32-bit data, ring 0 */
    .word 0xffff, 0
    .byte 0, 0x92, 0xcf, 0
gdt_end:
gdt_ptr:
    .word gdt_end - gdt - 1
    .long gdt

.balign 4
/* Disk address packet for reading the Rust image. */
rust_dap:
    .byte 16                    /* packet size */
    .byte 0                     /* reserved */
    .word RUST_CHUNK            /* sectors per call */
    .word (RUST_STAGE_ORIGIN & 0xf)   /* destination offset */
    .word (RUST_STAGE_ORIGIN >> 4)    /* destination segment */
    .quad RUST_SECTOR_BASE      /* starting LBA */

boot_drive:
    .byte 0
chunks_left:
    .byte 0

.code32
code32_entry:
    mov ax, DATA_SEG
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov esp, 0x7c00

    /* Move the staged image to its linked address, then hand over. */
    cld
    mov esi, RUST_STAGE_ORIGIN
    mov edi, RUST_ORIGIN
    mov ecx, RUST_SECTORS * 128      /* bytes / 4 */
    rep movsd
    jmp RUST_ORIGIN

.intel_syntax noprefix
.code16

.equ VIDEO_SEGMENT, 0xb800   /* VGA text mode frame buffer */
.equ ATTRIBUTE, 0x70         /* background 7 (white), foreground 0 (black) */
.equ CODE_SEG, 0x08          /* GDT selector: flat 32-bit code */
.equ DATA_SEG, 0x10          /* GDT selector: flat 32-bit data */

/* Flat physical address where the Rust image must end up. */
.equ KERNEL_ORIGIN, 0x100000

/* LBA after the MBR (0) and the loader (LOADER_SECTOR_SIZE sectors). */
.equ KERNEL_LBA, 5

/* Sectors occupied by the kernel image. The runner computes it from the
 * actual kernel size and passes it with --defsym, so the two cannot drift
 * and there is no fixed budget to raise. */
.ifndef KERNEL_SECTORS
.equ KERNEL_SECTORS, 256
.endif

/* Boot information handed to the kernel.  The loader reserves this many
 * bytes after its code and writes a length-prefixed blob:
 *   [0..1] u16 payload length, [2] u8 E820 entry count, [3] reserved,
 *   [4..] entries.  The reserved byte keeps the records 4-byte aligned, as
 * some BIOSes write the E820 output with aligned stores.
 * Each entry is the 24-byte INT 15h AX=E820h record (base, length, type,
 * ACPI attributes).  This lives in .bss, so growing it costs RAM, not
 * loader sectors.  Parsing belongs to Rust. */
.equ BOOT_INFO_SIZE, 2048
.equ E820_ENTRY_SIZE, 24
.equ BOOT_INFO_HEADER, 4
/* 85 * 24 + 4 = 2044 <= 2048.  GAS has no integer division in .equ, so the
 * product below is the guard that keeps this in step with BOOT_INFO_SIZE. */
.equ E820_MAX_ENTRIES, 85
.if E820_MAX_ENTRIES * E820_ENTRY_SIZE + BOOT_INFO_HEADER > BOOT_INFO_SIZE
.error "E820 entries do not fit in BOOT_INFO_SIZE"
.endif

/* Primary ATA channel (I/O ports 0x1f0-0x1f7), master drive, 28-bit LBA.
 * shortcut: only the primary master is probed; another controller or the
 * slave drive needs a different base port / drive-select bit. */
.equ ATA_DATA, 0x1f0
.equ ATA_DRIVE, 0x1f6
.equ ATA_STATUS, 0x1f7
.equ ATA_CMD_READ, 0x20
.equ ATA_BSY, 0x80
.equ ATA_DRQ, 0x08
.equ ATA_ERR, 0x01

/* The MBR loads this image at 0x0000:0x7e00; the runner links it there. */

.section .text
.globl bl_entry

bl_entry:
    cld
    call query_memory               /* must run while still in real mode */
    call print_banner
    call enable_a20                 /* the kernel and its page tables live >1MiB */
    call setup_gdt
    call enable_32bit_mode

    /* Far jump into the 32-bit code segment; nothing returns here.
       Hand-encoded because GAS intel syntax has no immediate far-jump form. */
    .byte 0x66, 0xea            /* ljmp dword ptr CODE_SEG:code32_entry */
    .long code32_entry
    .word CODE_SEG

/* Query the full physical memory map with INT 15h AX=E820h and store the
 * 24-byte records in boot_info.  The BIOS may clobber segment registers,
 * so DS/ES are reloaded after every call.  The write cursor is derived
 * from the entry count instead of trusting DI to survive the call. */
query_memory:
    xor ax, ax
    mov ds, ax
    mov es, ax

    /* Clear the area so unused bytes and short (20-byte) records come out
       zero-filled. */
    mov di, offset boot_info
    mov cx, BOOT_INFO_SIZE
    xor al, al
    rep stosb

    xor ebx, ebx                    /* continuation value: 0 starts the walk */
.Le820_next:
    cmp byte ptr [boot_info + 2], E820_MAX_ENTRIES
    jae .Le820_done

    movzx ax, byte ptr [boot_info + 2]
    imul ax, ax, E820_ENTRY_SIZE
    mov di, offset boot_info + BOOT_INFO_HEADER
    add di, ax                      /* ES:DI = next free entry */

    mov eax, 0xe820
    mov edx, 0x534d4150             /* 'SMAP' */
    mov ecx, E820_ENTRY_SIZE
    int 0x15

    /* Save the results before touching the segments again. */
    pushf
    push eax
    push ebx
    xor ax, ax
    mov ds, ax
    mov es, ax
    pop ebx
    pop eax
    popf

    jc .Le820_done                  /* CF: end of map or unsupported */
    cmp eax, 0x534d4150             /* EAX must echo 'SMAP' on success */
    jne .Le820_done

    inc byte ptr [boot_info + 2]
    test ebx, ebx
    jnz .Le820_next

.Le820_done:
    /* Payload length = header + one record per valid entry. */
    movzx ax, byte ptr [boot_info + 2]
    imul ax, ax, E820_ENTRY_SIZE
    add ax, BOOT_INFO_HEADER
    mov word ptr [boot_info], ax
    ret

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

.code32
code32_entry:
    mov ax, DATA_SEG
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov esp, 0x7c00

    /* Read the kernel straight into its linked physical address.  There is
     * no real-mode staging area, so the image size is bounded by RAM (and
     * the 4GiB direct map), not by the 1MiB real-mode address space. */
    cld
    mov esi, KERNEL_LBA
    mov edi, KERNEL_ORIGIN
    mov ebx, KERNEL_SECTORS
.Lload_sector:
    call ata_read_sector            /* EDI advances by 512 via rep insw */
    inc esi
    dec ebx
    jnz .Lload_sector

    /* Hand the boot info physical address to the kernel in EBX. */
    mov ebx, offset boot_info
    jmp KERNEL_ORIGIN

/* Wait until the drive clears BSY.  Times out instead of hanging when no
 * drive answers on the bus. */
ata_wait_busy:
    mov dx, ATA_STATUS
    mov ecx, 0x100000
.Lwait:
    in al, dx
    test al, ATA_BSY
    jz .Ldone
    dec ecx
    jnz .Lwait
    jmp ata_error
.Ldone:
    ret

/* Read one 512-byte sector from LBA ESI into ES:EDI.  EDI is advanced by
 * 512; ESI and EBX are preserved. */
ata_read_sector:
    call ata_wait_busy

    mov eax, esi
    shr eax, 24
    or al, 0xe0                 /* 1110_xxxx: master, LBA mode, LBA27-24 */
    mov dx, ATA_DRIVE
    out dx, al

    /* Give the drive 400ns to update its status after the drive select. */
    mov dx, ATA_STATUS
    in al, dx
    in al, dx
    in al, dx
    in al, dx

    call ata_wait_busy
    mov dx, 0x1f2
    mov al, 1                   /* one sector per command */
    out dx, al
    mov eax, esi
    mov dx, 0x1f3
    out dx, al                  /* LBA 7-0 */
    mov dx, 0x1f4
    shr eax, 8
    out dx, al                  /* LBA 15-8 */
    mov dx, 0x1f5
    shr eax, 8
    out dx, al                  /* LBA 23-16 */
    mov dx, ATA_STATUS
    mov al, ATA_CMD_READ
    out dx, al

    /* Poll for DRQ; BSY also covers the 400ns after the command. */
    mov ecx, 0x100000
.Lpoll:
    in al, dx
    test al, ATA_BSY
    jnz .Lnext
    test al, ATA_ERR
    jnz ata_error
    test al, ATA_DRQ
    jnz .Lready
.Lnext:
    dec ecx
    jnz .Lpoll
    jmp ata_error
.Lready:
    mov dx, ATA_DATA
    mov ecx, 256                /* 256 words = 512 bytes */
    rep insw
    ret

ata_error:
    mov word ptr [0xB8000], 0x0745  /* 'E': the drive never became ready */
.Lhalt:
    cli
    hlt
    jmp .Lhalt

/* Boot information area reserved for the kernel.  It sits after the loader
 * text; the loader writes every byte the kernel later reads. */
.section .bss
.balign 16
boot_info:
    .skip BOOT_INFO_SIZE

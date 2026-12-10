/* Master boot record sector of kernel.
 *
 * The BIOS loads this sector at 0x0000:0x7c00. It reads the bootloader
 * from the disk with the INT 13h LBA extensions and jumps to it.
 */

.intel_syntax noprefix
.code16

/* The BIOS loads this sector at 0x0000:0x7c00; the runner links it there. */

/* LBA sector that holds the first byte of the bootloader (LBA 0 is this MBR). */
.equ LOADER_SECTOR_BASE, 1

/* Number of 512-byte sectors occupied by the bootloader. */
.equ LOADER_SECTOR_SIZE, 4

/* Where the bootloader is loaded: right after the MBR. */
.equ LOADER_SEGMENT, 0x0000
.equ LOADER_OFFSET, 0x7e00

.section .text
.globl _start

_start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7c00              /* stack grows down below the MBR */
    sti

    mov byte ptr [boot_drive], dl   /* the BIOS passes the boot drive in DL */

    /* Read the bootloader into LOADER_SEGMENT:LOADER_OFFSET. */
    mov si, offset dap
    mov dl, byte ptr [boot_drive]
    mov ax, 0x4200              /* AH=0x42: extended read, AL=0 */
    int 0x13

    /* The BIOS may clobber the segment registers; restore them. MOV keeps
       the flags, so the carry from INT 13h is still valid below. */
    mov ax, 0
    mov ds, ax
    mov es, ax

    jc disk_error

    /* Pass the boot drive on and transfer control to the bootloader. */
    mov dl, byte ptr [boot_drive]
    jmp LOADER_SEGMENT:LOADER_OFFSET

disk_error:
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
    .asciz "Disk read error"

    .balign 4
/* Disk address packet for INT 13h AH=0x42. */
dap:
    .byte 16                    /* packet size */
    .byte 0                     /* reserved */
    .word LOADER_SECTOR_SIZE    /* number of sectors to read */
    .word LOADER_OFFSET         /* destination offset */
    .word LOADER_SEGMENT        /* destination segment */
    .quad LOADER_SECTOR_BASE    /* starting LBA */

boot_drive:
    .byte 0

/* MBR signature, required by the BIOS at offset 510. */
.org 510
.word 0xaa55

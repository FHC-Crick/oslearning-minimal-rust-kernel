/* ------------------------------------------------------------------ */
/* 32-bit entry: the whole boot flow in five calls.                    */
/* ------------------------------------------------------------------ */
.section .boot.text, "ax"
.code32
.global _start
_start:
    cli
    cld

    /* EBX holds the boot info physical address from the loader.  Every
     * helper below must preserve it until long_mode_entry forwards it. */
    mov esp, offset stack_phys_top

    call clear_screen
    call print_banner_32
    call setup_paging
    call enable_64bit_mode

    /* A 32-bit far jump cannot encode a 64-bit offset, so land in the low
     * trampoline, which jumps into the high-half entry. */
    .byte 0xEA
    .long long_mode_trampoline
    .word 0x08

/* Clear the 80x25 text buffer so only the banner remains. */
clear_screen:
    mov edi, 0xB8000
    mov eax, 0x0F200F20            /* two blank cells, white on black */
    mov ecx, (80 * 25 * 2) >> 2
    rep stosd
    ret

/* Banner line 1, straight to VGA text memory at 0xB8000. */
print_banner_32:
    mov dword ptr [0xb8000], 0x0f5c    /* '\' */
    mov dword ptr [0xb8002], 0x0f28    /* '(' */
    mov dword ptr [0xb8004], 0x0f5e    /* '^' */
    mov dword ptr [0xb8006], 0x0f6f    /* 'o' */
    mov dword ptr [0xb8008], 0x0f5e    /* '^' */
    mov dword ptr [0xb800a], 0x0f29    /* ')' */
    mov dword ptr [0xb800c], 0x0f2f    /* '/' */
    ret

/* Build the four-page table set:
 *   pml4, pdpt_direct - 4GiB direct map at HIGH_BASE (kernel, VGA, tables);
 *                       pml4[0] aliases the same PDPT as a transient
 *                       identity map for the 32-bit trampoline
 *   pd_stack, pt_stack- guarded stack mapping right after the direct map
 */
setup_paging:
    /* Zero all four pages (BSS is not zeroed by the bootloader). */
    mov edi, offset pml4
    xor eax, eax
    mov ecx, (4 * 4096) >> 2
    rep stosd

    /* PML4[0] = direct-map PDPT, giving the 32-bit trampoline an identity
     * map. long_mode_entry drops this entry before running Rust. */
    mov eax, offset pdpt_direct
    or eax, 0x3                    /* present | writable */
    mov dword ptr [pml4], eax
    mov dword ptr [pml4 + 4], 0

    /* PML4[256] = direct-map PDPT: HIGH_BASE + physical 0..4GiB. */
    mov eax, offset pdpt_direct
    or eax, 0x3
    mov dword ptr [pml4 + 256 * 8], eax
    mov dword ptr [pml4 + 256 * 8 + 4], 0

    xor ecx, ecx
.Lmap_direct:
    mov eax, ecx
    shl eax, 30
    or eax, 0x83
    mov dword ptr [pdpt_direct + ecx * 8], eax
    mov dword ptr [pdpt_direct + ecx * 8 + 4], 0
    inc ecx
    cmp ecx, 4
    jb .Lmap_direct

    /* PDPT_direct[4] covers the 1GiB right after the direct map.  Its
     * first 2MiB is described by a PD whose first entry points at the
     * stack PT. */
    mov eax, offset pd_stack
    or eax, 0x3
    mov dword ptr [pdpt_direct + 4 * 8], eax
    mov dword ptr [pdpt_direct + 4 * 8 + 4], 0

    mov eax, offset pt_stack
    or eax, 0x3
    mov dword ptr [pd_stack], eax
    mov dword ptr [pd_stack + 4], 0

    /* PTE 0 stays zero: the guard page.  The stack body starts at PTE 1. */
    lea edx, [stack_phys_bottom]
    lea ebp, [stack_phys_top]      /* keep EBX (boot info address) intact */
    mov ecx, 1
.Lmap_stack:
    mov eax, edx
    or eax, 0x3
    mov dword ptr [pt_stack + ecx * 8], eax
    mov dword ptr [pt_stack + ecx * 8 + 4], 0
    add edx, 4096
    inc ecx
    cmp edx, ebp
    jb .Lmap_stack
    ret

/* Load the GDT, enable PAE and LME, point CR3 at the PML4 and set CR0.PG.
 * Returns in 32-bit compatibility mode; the far jump in _start then
 * activates 64-bit mode. */
enable_64bit_mode:
    /* GDTR base is the physical address: .boot.data lives at 1MiB. */
    lgdt [boot_gdtr]

    mov eax, cr4
    or eax, 0x20                   /* PAE: required for long mode */
    mov cr4, eax

    mov ecx, 0xC0000080            /* EFER */
    rdmsr
    or eax, 0x100                  /* LME: long mode enable */
    wrmsr

    mov eax, offset pml4
    mov cr3, eax

    /* Setting PG turns LME into LMA; PE is already set by the loader. */
    mov eax, cr0
    or eax, 0x80000001             /* PG | PE */
    mov cr0, eax
    ret

/* ------------------------------------------------------------------ */
/* 64-bit trampoline (identity address) and high-half entry            */
/* ------------------------------------------------------------------ */
.code64
long_mode_trampoline:
    /* movabs rax, long_mode_entry: the direct-map address does not fit a
     * sign-extended 32-bit immediate. */
    .byte 0x48, 0xb8
    .quad long_mode_entry
    jmp rax

.section .text, "ax"
long_mode_entry:
    /* Switch to the guarded stack before the transient identity map goes
     * away; the low physical stack below would no longer be mapped. */
    mov rsp, qword ptr [rip + stack_top_virt_ptr]

    /* The 32-bit path loaded GDTR with the GDT's physical base, which is
     * only reachable through the identity map.  Point it at the direct-map
     * alias: interrupt delivery re-reads the GDT through that base. */
    lgdt [rip + gdtr64]

    /* Drop the temporary identity map.  Only the trampoline used it. */
    call drop_temp_identities_map
    call print_banner_64

    call serial_init
    lea rsi, [rip + some_msg]
    call serial_puts

    /* Announce the Rust entry, then call it. */
    lea rsi, [rip + enter_rust_msg]
    call serial_puts

    /* Pass the boot info physical address (still in EBX) to main(). */
    mov edi, ebx
    call main

    /* Reaching this point means Rust returned normally. */
    lea rsi, [rip + return_from_rust_msg]
    call serial_puts
halt:
    hlt
    jmp halt

/* Drop the trampoline identity map.  The store goes through the direct-map
 * alias, which stays mapped; reloading CR3 flushes stale TLB entries for the
 * low addresses. */
drop_temp_identities_map:
    lea rcx, [pml4]
    mov rax, 0xFFFF800000000000
    add rax, rcx
    mov qword ptr [rax], 0
    mov rax, cr3
    mov cr3, rax
    ret

/* Banner line 2 is 160 bytes past 0xB8000.  The identity map is gone, so
 * write through the direct-map alias. */
print_banner_64:
    mov rdx, 0xFFFF8000000B80A0
    mov rax, 0x0F6F0F5E0F280F5C    /* '\', '(', '^', 'o' */
    mov qword ptr [rdx], rax
    mov rax, 0x0F200F2F0F290F5E    /* '^', ')', '/', ' ' */
    mov qword ptr [rdx + 8], rax
    ret

/* UART16550 Base IO port of COM1. */
.equ COM1_BASE, 0x3f8

/* Initialize COM1: 115200 baud, 8 data bits, no parity, 1 stop bit. */
serial_init:
    mov dx, COM1_BASE + 1          /* IER */
    xor al, al
    out dx, al                     /* disable all UART interrupts */

    mov dx, COM1_BASE + 3          /* LCR */
    mov al, 0x80
    out dx, al                     /* DLAB = 1 (access divisor latches) */

    mov dx, COM1_BASE              /* DLL */
    mov al, 1
    out dx, al                     /* divisor = 1 -> 115200 baud */

    mov dx, COM1_BASE + 1          /* DLM */
    xor al, al
    out dx, al

    mov dx, COM1_BASE + 3          /* LCR */
    mov al, 0x03
    out dx, al                     /* 8N1, DLAB = 0 */

    mov dx, COM1_BASE + 2          /* FCR */
    mov al, 0xC7
    out dx, al                     /* enable + clear FIFOs, 14-byte trigger */

    mov dx, COM1_BASE + 4          /* MCR */
    mov al, 0x0B
    out dx, al                     /* DTR | RTS | OUT2 */
    ret

/* Write the character in AL. */
serial_putc:
    mov ah, al
.Lwait_thr:
    mov dx, COM1_BASE + 5          /* LSR */
    in al, dx
    test al, 0x20                  /* THR empty? */
    jz .Lwait_thr

    mov dx, COM1_BASE              /* THR */
    mov al, ah
    out dx, al
    ret

/* Write the NUL-terminated string at RSI. */
serial_puts:
    push rbx
    mov rbx, rsi
.Lnext:
    mov al, [rbx]
    test al, al
    jz .Ldone
    call serial_putc
    inc rbx
    jmp .Lnext
.Ldone:
    pop rbx
    ret




/* -------------------------------------------------------------------- */
/* Data: flat 64-bit GDT, loaded only by the 32-bit entry and messages. */
/* -------------------------------------------------------------------- */
.section .boot.data, "aw"
.align 8
gdt:
    .quad 0
    .quad 0x00AF9A000000FFFF       /* 64-bit code, DPL0 */
    .quad 0x00CF92000000FFFF       /* flat data, DPL0 */
gdt_end:
boot_gdtr:
    .word gdt_end - gdt - 1
    .long gdt


.section .data, "aw"
some_msg:
    .asciz "Hello world from serial!\r\n"

enter_rust_msg:
    .asciz "Entering `main()` ...\r\n"

return_from_rust_msg:
    .asciz "Entering Rust and return successfully, halting.\r\n"

/* The 64-bit entry cannot load stack_top_virt as an immediate because it
 * does not fit in a sign-extended 32-bit move; read it from memory. */
.align 8
stack_top_virt_ptr:
    .quad stack_top_virt

/* Long-mode GDTR: same GDT descriptors, base moved to the direct-map alias
 * that survives dropping the identity map.  The literal must match
 * HIGH_BASE in linker.ld. */
.align 8
gdtr64:
    .word gdt_end - gdt - 1
    .quad gdt + 0xFFFF800000000000

/* Four page-table pages, contiguous and page aligned. */
.section .boot.bss, "aw", @nobits
.align 4096
pml4:
    .skip 4096
pdpt_direct:
    .skip 4096
pd_stack:
    .skip 4096
pt_stack:
    .skip 4096


/* The kernel stack behind a guard page; the linker wraps this section with
 * stack_bottom/stack_top and computes its physical and virtual aliases. */
.section .kstack, "aw", @nobits
.align 16
    .skip 65536

.section .note.GNU-stack, "", @progbits

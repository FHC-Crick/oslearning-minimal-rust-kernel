OUTPUT_FORMAT(elf64-x86-64)
ENTRY(_start)

/* The kernel runs inside the 4GiB direct map: VMA = HIGH_BASE + physical.
 * Only .boot stays at its physical address for the 32-bit trampoline. */
HIGH_BASE   = 0xFFFF800000000000;
KERNEL_BASE = HIGH_BASE;
STACK_GUARD = HIGH_BASE + 0x100000000;
STACK_VA    = STACK_GUARD + 0x1000;

SECTIONS
{
    /* The 32-bit trampoline, page tables and GDT load at 1MiB. */
    . = 1M;

    .boot : ALIGN(4096)
    {
        *(.boot.text)
        *(.boot.data)
        *(.boot.bss)
    }

    /* Move the VMA into the direct map.  Each section below keeps its
     * physical load address through AT(): LMA = VMA - HIGH_BASE. */
    . = ALIGN(4096);
    boot_end = .;
    . = boot_end + KERNEL_BASE;

    .text : AT(ADDR(.text) - KERNEL_BASE)
    {
        *(.text .text.* .ltext .ltext.*)
    }

    /* Rust string literals and const tables.  These must live in the high
     * half too: the 32-bit entry is the only user of the identity map and
     * it is dropped before Rust runs. */
    .rodata : AT(ADDR(.rodata) - KERNEL_BASE) ALIGN(16)
    {
        *(.rodata .rodata.* .lrodata .lrodata.*)
    }

    .data : AT(ADDR(.data) - KERNEL_BASE) ALIGN(16)
    {
        *(.got .got.*)
        *(.data.rel.ro .data.rel.ro.*)
        *(.data .data.*)
    }

    .bss : AT(ADDR(.bss) - KERNEL_BASE) ALIGN(4096)
    {
        *(.bss .bss.*)
        *(COMMON)

        /* Stack last and page aligned; the boot trampoline maps these
         * physical pages behind a 4KiB virtual guard page. 64KiB total. */
        . = ALIGN(4096);
        stack_bottom = .;
        KEEP(*(.kstack))
        . = ALIGN(16);
        stack_top = .;
    }

    /* Symbols consumed by startup.asm. */
    stack_size        = stack_top - stack_bottom;
    stack_phys_bottom = stack_bottom - KERNEL_BASE;
    stack_phys_top    = stack_top - KERNEL_BASE;
    stack_top_virt    = STACK_VA + stack_size;

    ASSERT((stack_bottom & 0xFFF) == 0, "stack_bottom is not page aligned")
    ASSERT((stack_size & 0xFFF) == 0, "stack size is not a page multiple")
    ASSERT(stack_size <= 511 * 4096, "stack needs more than one page table")

    /DISCARD/ :
    {
        *(.eh_frame)
        *(.comment)
        *(.note*)
    }
}

OUTPUT_FORMAT(elf64-x86-64)
ENTRY(_start)

/* Higher-half layout.  The low .boot image stays identity mapped while
 * paging is enabled; the kernel is linked in the top 2GiB because the
 * 64-bit entry runs there. */
HIGH_BASE   = 0xFFFF800000000000;
KERNEL_BASE = 0xFFFFFFFF80000000;
STACK_GUARD = HIGH_BASE + 0x100000000;
STACK_VA    = STACK_GUARD + 0x1000;

SECTIONS
{
    /* Multiboot2 header and the 32-bit trampoline load at 1MiB. */
    . = 1M;

    .boot : ALIGN(4096)
    {
        KEEP(*(.multiboot))
        *(.boot.text)
        *(.boot.data)
        *(.boot.bss)
    }

    /* Switch the VMA to the kernel half.  Each section below keeps its
     * physical load address through AT(): LMA = VMA - KERNEL_BASE. */
    . = ALIGN(4096);
    boot_end = .;
    . = boot_end + KERNEL_BASE;

    .text : AT(ADDR(.text) - KERNEL_BASE)
    {
        *(.text .text.*)
    }

    /* Rust string literals and const tables.  These must live in the high
     * half too: the 32-bit entry is the only user of the identity map and
     * it is dropped before Rust runs. */
    .rodata : AT(ADDR(.rodata) - KERNEL_BASE) ALIGN(16)
    {
        *(.rodata .rodata.*)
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
         * physical pages behind a 4KiB virtual guard page. */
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

    /* Physical aliases used by the 32-bit entry to stash the Multiboot2
     * entry registers (EAX/EBX) before paging is enabled. */
    mbi_magic_phys = mbi_magic - KERNEL_BASE;
    mbi_base_phys  = mbi_base  - KERNEL_BASE;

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

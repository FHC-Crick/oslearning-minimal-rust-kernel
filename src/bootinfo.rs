//! Boot information written by the BIOS loader.
//!
//! The loader reserves a 2048-byte area and fills it with a length-prefixed
//! blob: a little-endian u16 length, an entry count, then the INT 15h
//! AX=E820h records.  The kernel reads it through the direct map.

use core::ptr;

/// Bytes reserved by the loader for the blob.
pub const SIZE: usize = 2048;

/// Physical base of the direct map (`HIGH_BASE` in linker.ld).
const DIRECT_MAP_BASE: u64 = 0xFFFF_8000_0000_0000;

/// Header: u16 payload length, u8 entry count, u8 reserved (entry alignment).
const HEADER: usize = 4;

/// One E820 record: base, length, type, ACPI attributes.
const ENTRY_SIZE: usize = 24;

/// ACPI 3.0 attribute bit meaning "ignore this entry".
const ACPI_IGNORE: u32 = 1;

/// Type some BIOSes use as an end-of-map marker.
pub const TYPE_END: u32 = 0xFFFF_FFFF;

/// Type of usable RAM.
pub const TYPE_USABLE: u32 = 1;

/// One physical memory range reported by the BIOS.
pub struct Region {
    pub base: u64,
    pub len: u64,
    pub kind: u32,
    pub flags: u32,
}

impl Region {
    /// The BIOS asked the OS to ignore this entry.
    pub fn ignored(&self) -> bool {
        self.flags & ACPI_IGNORE != 0 || self.kind == TYPE_END || self.len == 0
    }

    /// RAM the kernel may use.
    pub fn usable(&self) -> bool {
        self.kind == TYPE_USABLE && !self.ignored()
    }
}

/// The E820 memory map, read back through the direct map.
pub struct MemoryMap {
    phys: u64,
    pub count: usize,
}

impl MemoryMap {
    /// Read entry `i`.  Panics if `i >= self.count`.
    pub fn region(&self, i: usize) -> Region {
        assert!(i < self.count);
        let addr = DIRECT_MAP_BASE + self.phys + (HEADER + i * ENTRY_SIZE) as u64;
        let p = addr as *const u8;

        // SAFETY: the loader wrote `count` records there; `i` is bounded.
        unsafe {
            Region {
                base: ptr::read_unaligned(p as *const u64),
                len: ptr::read_unaligned(p.add(8) as *const u64),
                kind: ptr::read_unaligned(p.add(16) as *const u32),
                flags: ptr::read_unaligned(p.add(20) as *const u32),
            }
        }
    }
}

/// Parse the boot info at physical address `phys`.
pub fn memory_map(phys: u64) -> Option<MemoryMap> {
    let base = (DIRECT_MAP_BASE + phys) as *const u8;

    // SAFETY: the loader wrote this area and the direct map covers it.
    let len = unsafe { ptr::read_unaligned(base as *const u16) } as usize;
    let count = unsafe { base.add(2).read() } as usize;

    if len < HEADER || len > SIZE || HEADER + count * ENTRY_SIZE > len || count == 0 {
        return None;
    }
    Some(MemoryMap { phys, count })
}

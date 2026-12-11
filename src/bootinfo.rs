//! Boot information written by the BIOS loader.
//!
//! The loader reserves a 512-byte area and fills it with a length-prefixed
//! blob: byte 0 is the number of valid payload bytes that follow.  The
//! kernel reads it through the direct map and parses it here.

/// Bytes reserved by the loader for the blob.
pub const SIZE: usize = 512;

/// Physical base of the direct map (`HIGH_BASE` in linker.ld).
const DIRECT_MAP_BASE: u64 = 0xFFFF_8000_0000_0000;

/// System memory size parsed from the INT 15h AX=E801h result.
pub struct Memory {
    pub total_kib: u64,
}

/// Parse the boot info at physical address `phys`.
///
/// The only payload so far is the raw INT 15h AX=E801h result: byte 0 holds
/// the flags (bit 0 = CF), followed by AX, BX, CX and DX as little-endian
/// u16 values.
pub fn memory(phys: u64) -> Option<Memory> {
    let base = (DIRECT_MAP_BASE + phys) as *const u8;

    // SAFETY: the loader wrote this area and the direct map covers it.
    let len = unsafe { base.read() } as usize;
    if len != 9 || len > SIZE - 1 {
        return None;
    }

    let mut payload = [0u8; 9];
    for (i, byte) in payload.iter_mut().enumerate() {
        // SAFETY: bounded by the length check above.
        *byte = unsafe { base.add(1 + i).read() };
    }

    if payload[0] & 1 != 0 {
        return None; // INT 15h reported an error
    }

    let ax = u16::from_le_bytes([payload[1], payload[2]]) as u64;
    let bx = u16::from_le_bytes([payload[3], payload[4]]) as u64;

    // E801: AX is KiB between 1MiB and 16MiB, BX is 64KiB blocks above 16MiB.
    Some(Memory {
        total_kib: 1024 + ax + bx * 64,
    })
}

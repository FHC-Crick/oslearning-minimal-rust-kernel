#![no_std]
#![no_main]

mod bootinfo;
mod dev;
mod print;

core::arch::global_asm!(include_str!("asm/startup.asm"));

#[unsafe(no_mangle)]
pub extern "C" fn main(boot_info_phys: u64) {
    match bootinfo::memory_map(boot_info_phys) {
        Some(map) => {
            println!("E820 memory map ({} entries):", map.count);
            let mut usable_kib = 0u64;
            for i in 0..map.count {
                let region = map.region(i);
                if region.ignored() {
                    continue;
                }
                println!(
                    "  [0x{:016x} - 0x{:016x}) type {}",
                    region.base,
                    region.base.saturating_add(region.len),
                    region.kind
                );
                if region.usable() {
                    usable_kib += region.len / 1024;
                }
            }
            println!(
                "Usable memory: {} KiB ({} MiB)",
                usable_kib,
                usable_kib / 1024
            );
        }
        None => println!("Boot info: no usable memory map"),
    }
    println!("Hello world is back!");
}

#[panic_handler]
fn panic_handler(info: &core::panic::PanicInfo) -> ! {
    println!("{}", info);
    loop {}
}

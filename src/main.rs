#![no_std]
#![no_main]

mod bootinfo;
mod dev;
mod print;

core::arch::global_asm!(include_str!("asm/startup.asm"));

#[unsafe(no_mangle)]
pub extern "C" fn main(boot_info_phys: u64) {
    match bootinfo::memory(boot_info_phys) {
        Some(memory) => println!(
            "System memory: {} KiB ({} MiB)",
            memory.total_kib,
            memory.total_kib / 1024
        ),
        None => println!("Boot info: no usable memory information"),
    }
    println!("Hello world is back!");
}

#[panic_handler]
fn panic_handler(info: &core::panic::PanicInfo) -> ! {
    println!("{}", info);
    loop {}
}

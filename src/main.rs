// src/main.rs
#![no_std]
#![no_main]

mod dev;
mod print;

core::arch::global_asm!(include_str!("asm/startup.asm"));

#[unsafe(no_mangle)]
pub extern "C" fn start_rust_kernel(_mbi_magic: u32, _mbi_base: u64) {
    println!("{:#x}, {:#x}", _mbi_magic, _mbi_base);
    main();
}

pub extern "C" fn main() {
    println!("Hello world is back!");
}

#[panic_handler]
fn panic_handler(info: &core::panic::PanicInfo) -> ! {
    println!("{}", info);
    loop {}
}

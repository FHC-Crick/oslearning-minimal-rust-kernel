# OSLearning Minimal Rust Kernel

一个用于学习 x86_64 裸机启动的极简 Rust 内核：由 GRUB（Multiboot2）以 BIOS 方式引导，从 32 位保护模式切换到 64 位长模式，建立自己的页表进入高半区，然后在串口和 VGA 上输出信息并挂起。

## 当前功能

- GRUB Multiboot2 引导，构建可启动 ISO
- 32 位入口 → 开启 PAE/LME → 进入 64 位长模式
- 自建 6 页页表：
  - 低 1GiB 临时 identity map（仅启动阶段使用，进入 64 位后删除）
  - `0xFFFF800000000000` 起 4GiB direct map
  - 带 4KiB guard page 的内核栈映射
  - `0xFFFFFFFF80000000` 起的内核高半区窗口
- COM1 串口（115200 8N1）输出 Multiboot2 magic、MBI 地址和运行日志
- VGA 文本模式输出两行 banner `\(^o^)/`
- 从汇编调用 Rust `start_rust_kernel(mbi_magic, mbi_base)`，Rust 返回后 `hlt` 挂起

## 运行效果

串口输出（`mbi_base` 每次启动可能不同，`0x36D76289` 是 Multiboot2 的 boot magic）：

```text
Hello world from serial!
Entering `start_rust_kernel()` ...
0x36d76289, 0x1bef10
Hello world is back!
Entering Rust and return successfully, halting.
```

VGA 文本模式前两行：

```text
\(^o^)/
\(^o^)/
```

之后 CPU 停在 `halt` 处的 `hlt` 循环中。

## 环境要求

- Rust（edition 2024；开发验证使用 rustc 1.102.0-nightly）
- `x86_64-unknown-none` target
- QEMU
- GRUB 的 BIOS 模块、xorriso、mtools（`grub-mkrescue` 需要）

Debian/Ubuntu 下可以这样安装：

```sh
sudo apt install qemu-system-x86 grub-pc-bin grub-common xorriso mtools
rustup target add x86_64-unknown-none
```

## 构建与运行

```sh
cargo build            # debug
cargo build --release  # release

cargo run              # 构建 ISO 并启动 QEMU，串口输出到当前终端
cargo run --release
```

runner 会生成 `build/oslearning-bios.iso` 并启动 QEMU，等价于：

```sh
qemu-system-x86_64 -m 512 -serial mon:stdio -vga std \
    -cdrom build/oslearning-bios.iso
```

`cargo run -- <args>` 中 `--` 之后的参数会透传给 QEMU，例如无图形界面运行：

```sh
cargo run -- -display none
```

## 启动流程

1. GRUB 按 Multiboot2 协议把 ELF 加载到物理 `0x100000` 并跳转到 `_start`。此时 `EAX = 0x36D76289`，`EBX` 是 Multiboot2 信息结构（MBI）的物理地址。
2. `src/asm/startup.asm` 的 32 位入口保存 magic/MBI 到物理别名，切换临时栈，清屏并画第一行 banner。
3. 在 `.boot.bss` 中构建页表：临时 identity map、direct map、栈映射和内核窗口。
4. 加载 GDT，打开 PAE、`EFER.LME` 和 `CR0.PG`，然后远跳转到低地址的 64 位 trampoline。
5. `long_mode_entry` 切到高半区带 guard page 的栈，删除低地址 identity map 并重新加载 CR3。
6. 通过 direct map 写 VGA 第二行 banner，初始化 COM1，输出串口日志。
7. 调用 `start_rust_kernel(mbi_magic, mbi_base)` → `main()`；返回后输出提示并进入 `hlt` 循环。

## 内存布局

| 区域 | 虚拟地址 | 物理地址 | 说明 |
| --- | --- | --- | --- |
| `.boot`（Multiboot2 头、32 位入口、页表、GDT） | `0x00100000` | `0x00100000` | 唯一使用 identity map 的部分 |
| 内核 `.text` / `.rodata` / `.data` / `.bss` | `0xFFFFFFFF80000000 + off` | `off` | 链接时 `LMA = VMA - KERNEL_BASE` |
| direct map | `0xFFFF800000000000 + phys` | `0..4GiB` | 访问 VGA、页表等物理内存 |
| 栈 guard page | `0xFFFF800100000000` | 未映射 | 4KiB，写入会触发缺页 |
| 内核栈 | `0xFFFF800100001000 - 0xFFFF800100005000` | 16KiB | 向下增长 |

页表项对应关系：

- `PML4[0]` → `pdpt_low`：低 1GiB identity map，进入 64 位后删除
- `PML4[256]` → `pdpt_direct`：4GiB direct map
- `pdpt_direct[4]` → `pd_stack` / `pt_stack`：内核栈
- `PML4[511]` → `pdpt_kernel`：`pdpt_kernel[510]` 用 1GiB 页把虚拟 `0xFFFFFFFF80000000` 映射到物理 `0..1GiB`

## 代码结构

```text
.
├── .cargo/
│   ├── config.toml      # 目标三元组、rustflags、QEMU runner
│   └── runner.sh        # 生成 GRUB ISO 并启动 QEMU
├── Cargo.toml
├── grub.cfg             # GRUB 菜单，3 秒超时
├── linker.ld            # 高半区链接布局、栈符号、物理别名
└── src/
    ├── main.rs          # Rust 入口、main、panic handler
    ├── print.rs         # COM1 Printer 与 print!/println!
    ├── dev/mod.rs       # inb/outb
    └── asm/startup.asm  # Multiboot2 头、32/64 位入口、页表、GDT、串口
```

## 调试

查看 CPU 异常/triple fault 原因：

```sh
cargo run -- -display none -d int,cpu_reset,guest_errors -D /tmp/qemu.log
```

日志里重点看 `check_exception` 和 `CR2`：

- `CR2` 指向低地址（如 `0x107xxx`）：通常是有段被链接到了低地址，而 identity map 已被删除
- 连续出现 `check_exception ... new 0xd` 后跟 `Triple fault`：异常处理链断裂（当前没有 IDT）

VGA 截图（QEMU monitor）：

```text
screendump /tmp/vga.ppm
```

## 注意事项

- 当前没有安装 IDT，`cli` 后也不处理中断，因此任何早期 CPU 异常都会直接升级为 double fault / triple fault。
- 单 CPU，没有 SMP、堆分配器、进程或调度器。
- 依赖 BIOS + GRUB 引导链，已在 QEMU 11.1.3（SeaBIOS）上验证。
- panic handler 只打印信息后死循环。
- **链接脚本必须显式处理所有 allocatable section**：只有 `.boot` 留在低地址，`.text`、`.rodata`、`.data`、`.bss` 都要放进高半区。曾经因为 `.rodata` 被链接器按 orphan section 放在 `0x107000`，进入 Rust 后第一次读字符串就 page fault，最终 triple fault；这类问题可以通过上面的 QEMU 异常日志快速定位。

## License

MIT，见 [LICENSE](LICENSE)。

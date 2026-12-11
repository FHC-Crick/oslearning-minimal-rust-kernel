# OSLearning Minimal Rust Kernel

一个用于学习 x86_64 裸机启动的极简 Rust 内核：由自带的 MBR + 二级 loader 引导（不依赖 GRUB），loader 在 32 位保护模式下通过 ATA PIO 直接把内核读入内存，再切换到 64 位长模式，建立自己的页表进入高半区，然后在串口和 VGA 上输出信息并挂起。

## 当前功能

- 自建两级引导：MBR 读入二级 loader，loader 在 32 位保护模式下用 ATA PIO 把内核直接读到 `0x100000`，构建原始磁盘映像
- loader 在实模式用 INT 15h `AX=E820h` 获取完整物理内存布局（每条 `base/len/type/ACPI flags`），写入长度前缀的 `boot_info`，由内核解析并打印
- 32 位入口 → 开启 PAE/LME → 进入 64 位长模式
- 自建 4 页页表：
  - `0xFFFF800000000000` 起 4GiB direct map，内核 `.text/.rodata/.data/.bss` 也链接在这段映射里
  - 带 4KiB guard page、64KiB 的内核栈映射
  - 临时 identity map 复用 direct-map 的 PDPT，只给 32 位 trampoline 用，进入 64 位后删除
- COM1 串口（115200 8N1）输出运行日志
- VGA 文本模式输出两行 banner `\(^o^)/`
- 从汇编直接调用 Rust `main()`，返回后 `hlt` 挂起

## 运行效果

串口输出：

```text
Hello world from serial!
Entering `main()` ...
E820 memory map (7 entries):
  [0x0000000000000000 - 0x000000000009fc00) type 1
  [0x000000000009fc00 - 0x00000000000a0000) type 2
  [0x00000000000f0000 - 0x0000000000100000) type 2
  [0x0000000000100000 - 0x000000001ffe0000) type 1
  [0x000000001ffe0000 - 0x0000000020000000) type 2
  [0x00000000fffc0000 - 0x0000000100000000) type 2
  [0x000000fd00000000 - 0x0000010000000000) type 2
Usable memory: 523775 KiB (511 MiB)
Hello world is back!
Entering Rust and return successfully, halting.
```

type 1 为可用 RAM，type 2 为保留区域；内核会跳过 ACPI 3.0 忽略项和结束标记。

VGA 文本模式前两行：

```text
\(^o^)/
\(^o^)/
```

之后 CPU 停在 `halt` 处的 `hlt` 循环中。

## 环境要求

- nightly Rust（`build-std` 是 unstable 特性）
- `x86_64-unknown-none` target、`rust-src` component
- QEMU（runner 用 `-drive if=ide`，内核由 loader 从 ATA 主通道主盘读取）
- 能汇编 16/32 位 GAS Intel 语法的 binutils：macOS/ARM 等用 `x86_64-elf-as/ld/objcopy`；x86_64 主机可直接用系统自带 `as/ld/objcopy`。runner 默认先找 `x86_64-elf-*`，找不到就用无前缀工具，也可用 `PREFIX=<前缀>` 覆盖

Debian/Ubuntu 下可以这样安装：

```sh
sudo apt install qemu-system-x86 binutils
rustup target add x86_64-unknown-none
rustup component add rust-src
```

内核链接在 direct map（`0xFFFF800000000000 + phys`）里，超出 32 位绝对重定位范围，所以使用 `-Z build-std` + `-C code-model=large` 重新编译 `core`。这是 `.cargo/config.toml` 中的 `[unstable] build-std` 配置，首次构建会编译 `core`，之后有缓存。

## 构建与运行

```sh
cargo build            # 只构建内核（debug）
cargo build --release  # 只构建内核（release）

cargo run              # 构建磁盘映像并启动 QEMU，串口输出到当前终端
cargo run --release
```

`cargo run` 的 runner 会汇编 `src/asm/mbr.asm` 和 `src/asm/bl.asm`，把内核 ELF 转成扁平二进制，按扇区拼成 `build/oslearning.img`（LBA0 = MBR，LBA1-4 = loader，LBA5 起 = 内核）。内核扇区数由实际二进制大小自动算出并传给 loader，没有固定预算。然后启动 QEMU，等价于：

```sh
qemu-system-x86_64 -m 512 -serial mon:stdio -vga std \
    -drive file=build/oslearning.img,format=raw,if=ide
```

`cargo run -- <args>` 中 `--` 之后的参数会透传给 QEMU，例如无图形界面运行：

```sh
cargo run -- -display none
```

## 启动流程

1. BIOS 把 MBR 载入 `0x7c00`；`mbr.asm` 用 INT 13h LBA 扩展把 `bl.asm`（4 个扇区）读到 `0x7e00` 并跳转。
2. `bl.asm` 先在实模式用 INT 15h `AX=E820h` 把物理内存布局写入 `boot_info`（loader `.bss` 里的 2KiB 长度前缀区），然后清屏画 "BL"，开 A20，进入 32 位保护模式，用 ATA PIO（主通道 `0x1F0`、28 位 LBA、轮询）把内核逐扇区直接读到 `0x100000` 并跳转。
3. `src/asm/startup.asm` 的 32 位入口切换临时栈，清屏并画第一行 banner。
4. 在 `.boot.bss` 中构建页表：direct map（`PML4[0]` 临时复用它的 PDPT 作为 identity map）和带 guard page 的栈。
5. 加载 GDT，打开 PAE、`EFER.LME` 和 `CR0.PG`，然后远跳转到低地址的 64 位 trampoline。
6. `long_mode_entry` 切到带 guard page 的栈，删除临时 identity map 并重新加载 CR3。
7. 通过 direct map 写 VGA 第二行 banner，初始化 COM1，输出串口日志。
8. 调用 `main()`；返回后输出提示并进入 `hlt` 循环。

## 内存布局

| 区域 | 虚拟地址 | 物理地址 | 说明 |
| --- | --- | --- | --- |
| `.boot`（32 位入口、页表、GDT） | `0x00100000` | `0x00100000` | 唯一使用 identity map 的部分 |
| 内核 `.text` / `.rodata` / `.data` / `.bss` | `0xFFFF800000000000 + off` | `off` | 链接时 `LMA = VMA - HIGH_BASE` |
| direct map | `0xFFFF800000000000 + phys` | `0..4GiB` | 内核、VGA、页表等都通过它访问 |
| 栈 guard page | `0xFFFF800100000000` | 未映射 | 4KiB，写入会触发缺页 |
| 内核栈 | `0xFFFF800100001000 - 0xFFFF800100011000` | 64KiB | 向下增长 |

页表项对应关系：

- `PML4[0]` → `pdpt_direct`：trampoline 用的临时 identity map，进入 64 位后清零
- `PML4[256]` → `pdpt_direct`：4GiB direct map，内核也在这段
- `pdpt_direct[4]` → `pd_stack` / `pt_stack`：64KiB 内核栈 + guard page

## 代码结构

```text
.
├── .cargo/
│   ├── config.toml      # 目标三元组、rustflags、QEMU runner
│   └── runner.sh        # 汇编引导、拼接磁盘映像并启动 QEMU
├── Cargo.toml
├── linker.ld            # direct map 内链接布局、栈符号
└── src/
    ├── main.rs          # Rust 入口、main、panic handler
    ├── print.rs         # COM1 Printer 与 print!/println!
    ├── dev/mod.rs       # inb/outb
    └── asm/
        ├── mbr.asm      # MBR：读入二级 loader 并跳转
        ├── bl.asm       # loader：进入 32 位模式，用 ATA PIO 读内核到 0x100000
        └── startup.asm  # 32/64 位入口、页表、GDT、串口
```

## 调试

查看 CPU 异常/triple fault 原因：

```sh
cargo run -- -display none -d int,cpu_reset,guest_errors -D /tmp/qemu.log
```

日志里重点看 `check_exception` 和 `CR2`：

- `CR2` 指向低地址（如 `0x107xxx`）：通常是有段被链接到了 direct map 之外，而临时 identity map 已被删除
- 连续出现 `check_exception ... new 0xd` 后跟 `Triple fault`：异常处理链断裂（当前没有 IDT）

VGA 截图（QEMU monitor）：

```text
screendump /tmp/vga.ppm
```

## 注意事项

- 当前没有安装 IDT，`cli` 后也不处理中断，因此任何早期 CPU 异常都会直接升级为 double fault / triple fault。
- 单 CPU，没有 SMP、堆分配器、进程或调度器。
- 依赖 BIOS 引导链，已在 QEMU 11.1.3（SeaBIOS）上验证。
- 内核由 loader 用 ATA PIO 直接读到 `0x100000`，没有实模式暂存区，大小只受可用 RAM 和 4GiB direct map 限制；读盘用轮询而非中断，loader 不初始化 IDT/PIC。
- loader 只探测 ATA 主通道（`0x1F0`）主盘，走 28 位 LBA；换控制器或从盘需要改 `bl.asm` 的端口和驱动选择。
- loader 只加载内核二进制，不处理 `.bss`；目前 `.bss` 里只有内核栈，新增的 `.bss` 静态数据默认不会清零。
- panic handler 只打印信息后死循环。
- **链接脚本必须显式处理所有 allocatable section**：只有 `.boot` 留在低地址，`.text`、`.rodata`、`.data`、`.bss` 都要放进 direct map。用 large code model 时 rustc 还会生成 `.ltext.*` / `.lrodata.*`，脚本里已一并收集；漏掉会变成低位 orphan section，进 Rust 后第一次执行/读字符串就 page fault。
- 内核必须保持在 direct map（或任何 64 位可寻址区）内，且 `code-model=large` 不能去掉，否则 `core` 里的 32 位绝对重定位会超出范围。

## License

MIT，见 [LICENSE](LICENSE)。

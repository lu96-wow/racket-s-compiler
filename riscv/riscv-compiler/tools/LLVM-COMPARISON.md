# instruction-effects 与 LLVM RISC-V 后端的对照

对照源码：

```text
~/work/tmp/llvm-project/llvm/lib/Target/RISCV/
```

当前目录下没有找到 GCC 的 `gcc/config/riscv/` 源码，所以这份对照只覆盖 LLVM。

对照目标不是逐条比较编码，而是比较：

- 显式操作数的读写；
- TableGen 里的 `Defs` / `Uses` 隐式寄存器；
- CSR / SSP / VL / VTYPE / FRM 这类隐式状态；
- Zcmp / Zcmt / Zclsd / Zilsd / Zacas / Zicfiss / Zalasr 的特殊形态。

## 已对齐

| 项 | LLVM 事实 | instruction-effects |
| --- | --- | --- |
| `amocas.d` RV32 | `AMOCAS_D_RV32` 使用 `GPRPair` | 已按 RV32 展开两个 GPR 读写 |
| `amocas.q` RV64 | `GPRPairRV64` | 已按寄存器对处理 |
| vector 普通指令 | `RVInstVBase` 等 `Uses = [VL, VTYPE]` | 非 `vset*` 向量指令的 `csr-reads` 加 `vl` / `vtype` |
| `vset*` | `Defs = [VL, VTYPE]` | `csr-writes` 加 `vl` / `vtype` |
| scalar FP 动态舍入 | `rm = 111` 时使用 `frm` | `rm = dyn` / `7` 时 `csr-reads` 加 `frm` |
| 向量 FP 舍入 | `Uses = [FRM, VL, VTYPE]` 的向量 FP 分组 | 按 `vector-frm-read?` 表加 `frm` |
| `rdcycleh` / `rdtimeh` / `rdinstreth` | 读 `cycleh` / `timeh` / `instreth` | 已使用对应高 CSR，而不是低 CSR |
| `sspush` / `sspopchk` / `ssrdp` | `Uses = [SSP]`，push/pop 还有 `Defs = [SSP]` | 读/写 `ssp` 已建模 |
| `c.mop.1` / `c.mop.5` | alias：`c.sspush ra` / `c.sspopchk t0` | 已按 x1/x5 + `ssp` 处理 |
| `cm.mvsa01` / `cm.mva01s` | `Uses/Defs = [X10, X11]` + sreg 操作数 | 已按 a0/a1 与 sreg 展开 |
| `CM_JALT` | `Defs = [X1]` | 写 `x1` |
| `CM_PUSH` / `CM_POP*` | `Uses/Defs = [X2]` | 读/写 `x2` |
| `C_JAL` | `Defs = [X1]` | 写 `x1` |
| `C_ADDI16SP` / `C_ADDI4SPN` / `C_*SP` | 显式 `SP` 操作数 | 隐式 `x2` |
| `Zalasr` | 显式 `rs1` / `rs2` | 读地址/数据，load 写 `rd` |
| `Zicfiss` | `SSP` uses/defs | 已建模 |

## 有意比 LLVM 更精确的地方

LLVM 的 `cm.push` / `cm.pop*` 只把 `x2` 放进 `Uses/Defs`，`c_rlist` 是立即数式操作数，
所以 LLVM 的机器寄存器依赖看不到 rlist 里的 GPR。

`instruction-effects` 按 ISA 语义展开：

- `cm.push` 读 `c_rlist` 中的寄存器 + `x2`，写 `x2`；
- `cm.pop*` 读 `x2`，写 `c_rlist` 中的寄存器 + `x2`；
- `cm.popretz` 额外写 `x10`。

这不是冲突，而是本工具比 TableGen 的隐式寄存器列表更细。

## 仍然存在的差异

### 1. 向量 FP 的 `FRM` 读（已对齐）

LLVM 对一部分向量 FP 指令写：

```text
Uses = [FRM, VL, VTYPE]
```

例如 `vfadd`、`vfmul`、`vfdiv`、`vfsqrt`、`vfrec7`、
大部分 `vfcvt.*` / `vfwcvt.*` / `vfncvt.*`、
`vfredosum/vfredusum`、`vfwmaccbf16` 等。

`instruction-effects` 现在用 `tables.rkt` 里的
`vector-frm-read-names` / `vector-frm-read?` 精确匹配这张名单；
不读 `frm` 的指令（`vfmin/vfmax`、`vfsgnj*`、`vfmv*`、`vfmerge`、
`vfslide1*`、`vfrsqrt7`、`vfcvt.rtz.*`、`vfncvt.rod.*` 等）不加 `frm`。

### 2. Zilsd `sd` 的本地元数据缺口

LLVM 有 `SD_RV32`，使用 `GPRPairRV32`。

本仓库的 `riscv-opcodes/extensions/rv32_zilsd` 第二行看起来是笔误：

```text
$pseudo_op rv64_i::ld ld imm12hi rs1 rs2_e imm12lo ...
```

这行也写成了 `ld`，所以生成的 `rv32_zilsd` 只有一条 `ld`，没有 `sd`。
`instruction-effects` 因此无法为 RV32 `sd` 返回读写集；这是元数据问题，不是规则问题。

### 3. 标量 FP 的 `fflags`

LLVM 用 `mayRaiseFPException` 表示 FP 指令可能改 FP 异常标志，
但没有把 `FFLAGS` 放进普通 `Defs`。

当前工具同样不把 FP 指令的异常标志写入算进 `csr-writes`；
只建模显式 `fscsr/fsflags/...` 这类 CSR 指令。

### 4. 特权返回

LLVM 的 `MRET` / `SRET` / `DRET` / `MNRET` 也没有列出 `mstatus` / `sstatus` /
`hstatus` / `vsstatus` / `dcsr` / `mnstatus` 的字段级 `Defs/Uses`。

当前工具同样不建模；这依赖当前特权模式、CSR 当前值和实现配置。

## 结论

- 显式 GPR/FPR/vector 操作数：与 LLVM 基本一致。
- 隐式 X1/X2/X10/X11、SSP、VL/VTYPE：已对齐，部分比 LLVM 更细。
- 向量 FP 的 `FRM` 读：已用精确 mnemonic 表对齐。
- 主要剩余差异：Zilsd `sd` 元数据、FP `fflags` 异常标志。

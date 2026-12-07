# instruction-effects 使用手册

> 输入一条指令，返回它读取和修改的架构寄存器。

> 目录：`riscv/riscv-compiler/tools/`
>
> 入口：`tools/instruction-effects/main.rkt`
>
> 命令行：`tools/instruction-effects-cli.rkt`

本文说明如何把一条 native RISC-V s-expression 指令交给工具，得到它读取和修改的架构寄存器。

---

## 目录

1. [定位](#1-定位)
2. [快速开始](#2-快速开始)
3. [输入语法](#3-输入语法)
4. [输出格式](#4-输出格式)
5. [扩展选择](#5-扩展选择)
6. [向量与 LMUL](#6-向量与-lmul)
7. [分层结构](#7-分层结构)
8. [维护与扩展](#8-维护与扩展)
9. [错误与限制](#9-错误与限制)
10. [测试](#10-测试)
11. [文件索引](#11-文件索引)

---

## 1. 定位

`instruction-effects` 回答：

```text
(mnemonic operand ...)  ->  哪些 x/f/v/CSR 被读、哪些被写
```

它不是编码器，也不是反汇编器：

- 不生成机器码；
- 不改 `riscv-compiler` 流水线；
- 不分析内存、TLB、特权状态；
- 事实来源是 `riscv-asm` 生成的 `instruction-info`，外加一层手写语义表。

适合用来做：

- liveness / def-use 的读集和写集输入；
- 指令选择后的 clobber 检查；
- 测试里判断某条展开是否改到了不该改的寄存器；
- 调试手写汇编的隐式写（`x1` / `x2` / `cm.pop*` / `vset*` 等）。

---

## 2. 快速开始

### 2.1 命令行

在 `riscv/riscv-compiler` 目录下：

```bash
racket tools/instruction-effects-cli.rkt --all '(add a0 a1 a2)'
```

输出：

```text
xlen: rv64
extensions: all (94)
instruction: (add a0 a1 a2)
((reads (gpr x11 x12) (fpr) (vector) (csr))
 (writes (gpr x10) (fpr) (vector) (csr)))
```

常用例子：

```bash
# 默认是 --all + rv64
racket tools/instruction-effects-cli.rkt '(add a0 a1 a2)'

# 显式扩展列表
racket tools/instruction-effects-cli.rkt --ext rv_i,rv_m,rv_a,rv_c,rv_zicsr,rv_zifencei '(add a0 a1 a2)'

# 浮点：rd 是 FPR
racket tools/instruction-effects-cli.rkt --all '(fadd.s f0 f1 f2 rne)'

# 浮点转换：rd 是 GPR
racket tools/instruction-effects-cli.rkt --all '(fcvt.w.s a0 f1 rtz)'

# 向量：默认 LMUL=1
racket tools/instruction-effects-cli.rkt --all '(vadd.vv 1 v2 v3 v4)'

# 向量：LMUL=4
racket tools/instruction-effects-cli.rkt --all --lmul 4 '(vadd.vv 1 v2 v3 v4)'

# RV32 压缩指令
racket tools/instruction-effects-cli.rkt --all --xlen rv32 '(c.jal 8)'

# CSR
racket tools/instruction-effects-cli.rkt --all '(csrrw a0 a1 mstatus)'
```

CLI 选项：

| 选项 | 含义 | 默认 |
| --- | --- | --- |
| `--all` | 当前 xlen 下的全部扩展 | 是 |
| `--ext rv_i,rv_m,...` | 显式扩展列表 | |
| `--xlen rv64\|rv32` | XLEN；显式列表里有 `rv32_*`/`rv64_*` 时可推断 | `rv64` |
| `--lmul N` | 普通向量指令的组大小 | `1` |

`--all` 和 `--ext` 互斥。

### 2.2 Racket API

```racket
(require "tools/instruction-effects/main.rkt")
```

最常用：

```racket
(instruction-write-registers '(add a0 a1 a2))
;; => '(x10)

(instruction-read-registers '(add a0 a1 a2))
;; => '(x11 x12)

(instruction-write-registers '(fadd.s f0 f1 f2 rne))
;; => '(f0)

(instruction-read-registers '(fadd.s f0 f1 f2 rne))
;; => '(f1 f2)

(instruction-write-registers '(vadd.vv 1 v2 v3 v4) #:lmul 4)
;; => '(v4 v5 v6 v7)

(instruction-read-registers '(vadd.vv 1 v2 v3 v4) #:lmul 4)
;; => '(v2 v3 v4 v5 v6)
```

需要分开看 GPR / FPR / vector / CSR 时，直接读数据：

```racket
(define e (instruction-effect '(csrrw a0 a1 mstatus)))
;; => ((reads  (gpr x11) (fpr) (vector) (csr (mstatus . 768)))
;;     (writes (gpr x10) (fpr) (vector) (csr (mstatus . 768))))

(define reads  (cdr (assq 'reads e)))
(define writes (cdr (assq 'writes e)))

(cdr (assq 'gpr reads))     ; '(x11)
(cdr (assq 'fpr reads))     ; '()
(cdr (assq 'vector reads))  ; '()
(cdr (assq 'csr reads))     ; '((mstatus . 768))

(cdr (assq 'gpr writes))    ; '(x10)
(cdr (assq 'csr writes))    ; '((mstatus . 768))
```

只要扁平列表：

```racket
(instruction-read-registers '(csrrw a0 a1 mstatus))   ; '(x11)
(instruction-write-registers '(csrrw a0 a1 mstatus))  ; '(x10)
(instruction-csr-reads '(csrrw a0 a1 mstatus))        ; '(mstatus)
(instruction-csr-writes '(csrrw a0 a1 mstatus))       ; '(mstatus)
```

---

## 3. 输入语法

### 3.1 基本形状

输入是 Racket 真列表：

```racket
(mnemonic operand ...)
```

操作数顺序是 `riscv-opcodes` native 顺序，也就是
`instruction-info-operands` 的顺序去掉 `aq` / `rl`。

常见例子：

```racket
(add a0 a1 a2)          ; rd rs1 rs2
(addi a0 a0 1)          ; rd rs1 imm12
(lw t0 sp 8)            ; rd rs1 imm12
(sw 8 sp t0)            ; simm12 rs1 rs2
(beq (L) a0 a1)         ; bimm12 rs1 rs2
(jal ra (L))            ; rd jimm20
(jalr x0 ra 0)          ; rd rs1 imm12
(csrrw a0 a1 mstatus)   ; rd rs1 csr
(amoadd.d.aqrl a0 a1 a2)
```

这不是 GAS 文本语法：

```racket
;; 不支持
lw t0, 8(sp)
beq a0, a1, L
```

### 3.2 寄存器写法

规范名是：

```text
x0..x31
f0..f31
v0..v31
```

ABI 名只是输入兼容别名，入口统一转换到规范名：

```scheme
;; GPR 别名
zero ra sp gp tp t0..t6 s0..s11 a0..a7 fp
;; FPR 别名
ft0..ft11 fs0..fs11 fa0..fa7
```

规则：

- 输入可以写整数、`xN/fN/vN` 或 ABI 别名；
- 物理名在内部角色、隐式写、`effect` 和输出里一律写作 `xN/fN/vN`；
- 输出永远不会出现 `sp`、`a0`、`fa0` 这类 ABI 名；
- `x0` 写入和读取都会从读写集里删除；
- CSR 名字/编号是独立命名空间，不和 GPR/FPR/vector 混用。

除以上名字外，任何符号都不报错，而是当成“不透明寄存器身份”原样输入、原样输出。
这样前端优化可以直接用自己的命名（虚拟寄存器）来问读写集：

```racket
(instruction-write-registers '(add myout mya myb))   ; => (myout)
(instruction-read-registers  '(add myout mya myb))   ; => (mya myb)
```

不透明名字的边界（推不出来就不猜）：

- `x0` 只在物理名 `x0/zero` 上删除；虚拟名保留；
- 寄存器对（`amocas.q`、`rd_rs1_p` 等）只回答基名；
- 向量组（LMUL > 1、`vlNr.*`、`vmvNr.v`）只回答基名，不展开 `vN..vN+count-1`；
- 隐式寄存器（`c.jal -> x1`、`cm.pop*` 的 `c_rlist` 等）仍是物理名。

可用 `physical-register?` / `opaque-register?` 区分两类名字。

CSR 支持：

```scheme
mstatus
0 .. 4095
```

### 3.3 压缩指令和隐式写

工具会补上压缩指令的隐式写：

```racket
(c.addi16sp 16)   ; => (x2)
(c.jalr a0)       ; => (x1)
(c.j 8)           ; => ()
(c.lwsp a0 8)     ; => (x10)
(c.jal 8)         ; RV32 => (x1)
```

`cm.*` 的 `c_rlist` 是编码字段 4..15：

```racket
(cm.push 4 0)      ; => (x2)
(cm.pop 4 0)       ; => (x1 x2)
(cm.pop 15 0)      ; => (x1 x8 x9 x18 ... x27 x2)
(cm.popretz 4 0)   ; => (x1 x2 x10)
(cm.mvsa01 s0 a0)  ; => (x8 x10)
(cm.mva01s s0 a0)  ; => (x10 x11)
(cm.jalt 1)        ; => (x1)
```

`c_rlist` 不接受 GAS 风格 `{ra, s0-s2}`，因为 native 编码里它就是 4 位整数。

### 3.4 浮点

同一个 `rd` 可能是 FPR，也可能是 GPR：

```racket
(fadd.s f0 f1 f2 rne)     ; => (f0)
(fcvt.w.s a0 f1 rtz)      ; => (x10)
(fcvt.l.s a0 f1 rtz)      ; => (x10)
(fcvt.s.l f0 a0 rtz)      ; => (f0)
(fmv.x.w a0 f1)           ; => (x10)
(fmv.w.x f0 a0)           ; => (f0)
(flw f0 a0 0)             ; => (f0)
(c.fldsp f0 8)            ; => (f0)
(c.flw f0 a0 0)           ; RV32 => (f0)
```

### 3.5 向量

向量操作数也是 native 顺序。比如 `vadd.vv` 是：

```text
vm, vs2, vs1, vd
```

所以：

```racket
(vadd.vv 1 v2 v3 v4)
;; vm=1（不掩码），vs2=v2，vs1=v3，vd=v4
;; => LMUL=1: (v4)
;; => LMUL=4: (v4 v5 v6 v7)
```

整寄存器指令：

```racket
(vl2re8.v a0 v4)   ; => (v4 v5)
(vmv8r.v v2 v4)    ; => (v4 v5 v6 v7 v8 v9 v10 v11)
(vlm.v a0 v0)      ; => (v0)，mask load 固定 1 个
```

store 不写向量寄存器：

```racket
(vse8.v 0 1 a0 v4) ; => ()
```

向量扩展里的 `rd` 仍然可能是 GPR：

```racket
(vmv.x.s v2 a0)    ; => (x10)
(vsetvli 0 a1 a0)  ; => (x10)，另外写 vl/vtype
(vfmv.f.s v2 f0)   ; => (f0)
```

### 3.6 CSR

CSR 写单独返回：

```racket
(csrrw a0 a1 mstatus)     ; GPR x10，CSR mstatus
(csrrs a0 x0 mstatus)     ; GPR x10，不写 CSR
(csrw a1 mstatus)         ; 不写 GPR，写 mstatus
(csrrsi a0 mstatus 0)     ; GPR x10，不写 CSR
(csrrsi a0 mstatus 1)     ; GPR x10，写 mstatus
(fscsr a0 a1)             ; GPR x10，写 fcsr
(fsrm a0 a1)              ; GPR x10，写 frm
(frrm a0)                 ; GPR x10，不写 CSR
(vsetvli 0 a1 a0)         ; GPR x10，写 vl/vtype
```

### 3.7 显式伪形式

工具也接受编译器自己的显式形式：

```racket
(li a0 42)                     ; => (x10)
(la-pcrel a0 (d))              ; => (x10)
(la-pcrel-li-add a0 t0 (d))    ; => (x10 x5)
(branch-jal beq a0 a1 (L))     ; => ()
(branch-auipc-jalr t0 beq a0 a1 (L)) ; => (x5)
(jump-auipc-jalr ra t0 (L))    ; => (x1 x5)
```

### 3.8 非代码 item

这些 item 不写寄存器，返回空：

```racket
(label main)
(align 8)
(pad 4)
(inline-data (value 8 0))
```

### 3.9 `.aq` / `.rl` 与 Zalasr

AMO 的后缀：

```racket
(amoadd.d.aqrl a0 a1 a2)
(lr.d.aq a0 a1)
(sc.d.rl a0 a1 a2)
```

Zalasr 的 `.aq` / `.rl` 是指令名的一部分：

```racket
(lb.aq a0 a1)   ; => (x10)
(sb.rl a0 a1)   ; => ()
```

工具会先按完整名字查，查不到才拆后缀；如果拆出的基名不接受 `aq`/`rl`，会报错。

---

## 4. 输出格式

### 4.1 `instruction-write-registers`

```racket
(instruction-write-registers insn
                             #:extensions 'all
                             #:xlen #f
                             #:lmul 1)
```

返回写集，顺序是：

1. GPR
2. FPR
3. 展开后的向量寄存器

同名只出现一次。`x0` 永远不在结果里。

`csr-writes` 只表示**显式 CSR 写**（`csrrw` / `csrw` / `fscsr` / `vset*` / `sspush` 等）。
`mret` / `sret` / `dret` / `mnret` 的隐式特权状态修改不建模。

### 4.2 `instruction-read-registers`

```racket
(instruction-read-registers insn
                            #:extensions 'all
                            #:xlen #f
                            #:lmul 1)
```

返回读集，顺序与写集一致。特点：

- `add` 读 `rs1` / `rs2`，不读 `rd`；
- `addi a0 a0 1` 读 `a0` 并写 `a0`；
- `lw t0 sp 8` 读 `sp`，写 `t0`；
- `sw 8 sp t0` 读 `sp` / `t0`，不写寄存器；
- `c.addi16sp` 读并写 `x2`；
- `c.jal` 不读 GPR，写 `x1`；
- `c.jalr` 读 `rs1`，写 `x1`；
- `ret` 读 `x1`；
- `fadd.s` 读 `f1 f2`，写 `f0`；
- `fcvt.w.s` 读 `f1`，写 `x10`；
- `fcvt.s.w` 读 `x10`，写 `f0`；
- `vadd.vv vm=0` 额外读 `v0` mask；
- 普通向量指令的 `csr-reads` 包含 `vl` / `vtype`；`vset*` 只写不读；
- 向量 FP 的 `frm` 读按精确 mnemonic 表加入，例如 `vfadd.vv` 读 `frm`，
  `vfmin.vv` / `vfsgnj.vv` / `vfcvt.rtz.*` 不读；
- `vse8.v` 读地址 GPR 和 `vs3` 向量源；
- `cm.push` 读 `c_rlist` 里的寄存器 + `sp`，写 `sp`；
- `cm.pop*` 读 `sp`，写 `c_rlist` + `sp`；
- `cm.mvsa01` 读 `a0/a1`，写两个 sreg；
- `cm.mva01s` 读两个 sreg，写 `a0/a1`；
- `c.mop.1` / `c.mop.5` 按 LLVM alias 处理成 `c.sspush ra` / `c.sspopchk t0`；
- `amocas.d` 在 RV32 读写寄存器对，在 RV64 读写单个 GPR。

`csr-reads` 包含：

- 显式 CSR 读（`csrrw` / `csrr` / `frrm` / `rdcycle` 等）；
- FP 动态舍入：`rm = dyn` 或 `rm = 7` 时读 `frm`；
- 非 `vset*` 向量指令读 `vl` / `vtype`（与 LLVM `Uses = [VL, VTYPE]` 对齐）；
- 一部分向量 FP 指令额外读 `frm`，由 `tables.rkt` 的
  `vector-frm-read-names` 精确列出；
- shadow stack 的 `ssp` 读写。

`mret` / `sret` 等特权状态读不建模。

### 4.3 `instruction-effect`

```racket
(instruction-effect insn
                    #:extensions 'all
                    #:xlen #f
                    #:lmul 1)
```

返回纯数据（列表/点对，没有 struct）：

```racket
((reads
   (gpr    x11 x12 ...)              ; (gpr . (x1..x31))
   (fpr    f1 f2 ...)                ; (fpr . (f0..f31))
   (vector (base count source) ...)  ; 每个组是一个三元列表
   (csr    (name . number) ...))     ; 每个 CSR 是一个点对
 (writes
   (gpr    ...)
   (fpr    ...)
   (vector ...)
   (csr    ...)))
```

每一项都是 `(类别 . 内容)`，用 `(cdr (assq 'gpr (cdr (assq 'reads e))))` 取值。
`x0` 不会出现；没有内容的类别是空列表，例如 `(fpr)`。

示例：

```racket
(instruction-effect '(add a0 a1 a2))
;; => ((reads  (gpr x11 x12) (fpr) (vector) (csr))
;;     (writes (gpr x10) (fpr) (vector) (csr)))

(instruction-effect '(vadd.vv 1 v2 v3 v4) #:lmul 4)
;; => ((reads  (gpr) (fpr) (vector (v2 4 lmul) (v3 4 lmul))
;;             (csr (vl . 3104) (vtype . 3105)))
;;     (writes (gpr) (fpr) (vector (v4 4 lmul)) (csr)))
```

### 4.4 `vector` 项

```racket
(base count source)
```

- `base`：`v0`..`v31`，或前端自己的不透明名字；
- `count`：这一条指令读/写的寄存器个数；
- `source`：
  - `'fixed`：组大小由助记符决定，例如 `vl2re8.v`、`vmv8r.v`、`vlm.v`、`vsm.v`
  - `'lmul`：组大小由 `#:lmul` 决定

### 4.5 `csr` 项

```racket
(name . number)
```

例如：

```racket
(mstatus . 768)
(vl . 3104)
```

### 4.6 `effect->data`

分层入口 `roles->effect` 返回的是内部 struct；`effect->data` 把它投影成上面的纯数据：

```racket
(effect->data (roles->effect roles lmul))  ; struct -> 数据
;; => ((reads  (gpr x11) (fpr) (vector) (csr (mstatus . 768)))
;;     (writes (gpr x10) (fpr) (vector) (csr (mstatus . 768))))
```

---

## 5. 扩展选择

工具不再使用 `target-rv64-base` / `target-rv64-all` / `target-rv32-all`
这种 profile 映射。只有两种扩展选择：

```racket
#:extensions 'all
#:extensions '(rv_i rv_m rv_a rv_c rv_zicsr rv_zifencei)
```

### 5.1 `'all`

```racket
(instruction-write-registers '(add a0 a1 a2))
;; 默认 #:extensions 'all, #:xlen 'rv64
```

`'all` 表示当前 `#:xlen` 下的全部扩展：

- `#:xlen 'rv64`：所有非 `rv32_*` 扩展；
- `#:xlen 'rv32`：所有非 `rv64_*` 扩展。

因此：

```racket
(instruction-write-registers '(c.jal 8)
                             #:extensions 'all
                             #:xlen 'rv32)
;; => (x1)
```

### 5.2 显式列表

```racket
(instruction-write-registers '(add a0 a1 a2)
                             #:extensions '(rv_i rv_m rv_a))
```

列表必须非空，元素是扩展符号。如果列表里有 `rv32_*` 或 `rv64_*`，
工具会推断 XLEN：

```racket
#:extensions '(rv_i rv32_c)   ; 推断 rv32
#:extensions '(rv_i rv64_c)   ; 推断 rv64
#:extensions '(rv_i)          ; 无前缀，默认 rv64
```

混用会报错：

```racket
#:extensions '(rv32_c rv64_c) ; error
```

显式 `#:xlen` 和列表冲突也会报错：

```racket
#:extensions '(rv_i rv32_c) #:xlen 'rv64 ; error
```

### 5.3 指令不存在

如果指令不在当前扩展选择里，会报：

```text
unknown instruction: ...
```

例如 `c.jal` 只在 `rv32_*` 一侧：

```racket
(instruction-write-registers '(c.jal 8) #:extensions 'all #:xlen 'rv64)
;; error
```

---

## 6. 向量与 LMUL

普通向量指令的组大小来自运行时 `vtype.LMUL`，静态指令里没有。

```racket
(instruction-write-registers '(vadd.vv 1 v2 v3 v4))
;; 默认 LMUL=1 => (v4)

(instruction-write-registers '(vadd.vv 1 v2 v3 v4) #:lmul 4)
;; => (v4 v5 v6 v7)
```

允许的 LMUL：

```text
1/8  1/4  1/2  1  2  4  8
```

小于 1 的 LMUL 仍然占一个寄存器。

固定组大小指令不受 `#:lmul` 影响：

```racket
(vl2re8.v a0 v4)       ; 固定 2
(vmv8r.v v2 v4)        ; 固定 8
(vlm.v a0 v0)          ; 固定 1
```

向量组越过 `v31` 会报错：

```racket
(vadd.vv 1 v2 v3 v31)  ; LMUL=4 => error
```

---

## 7. 分层结构

流水线：

```text
s-exp
  -> form      (native | pseudo | non-code ...)
  -> resolved  (instruction-info + bound operands)
  -> roles     (write-gpr / write-fpr / write-vector / ... 读角色 + 写角色)
  -> effect    (expand pair/vector, CSR condition, drop x0; 读 + 写)
  -> output    (effect -> data / flat lists)
```

| 层 | 文件 | 只回答什么 |
| --- | --- | --- |
| form | `instruction-effects/form.rkt` | 真指令 / 编译器伪形式 / label-data |
| resolve | `instruction-effects/resolve.rkt` | 查 `instruction-info`，绑定操作数 |
| roles | `instruction-effects/roles.rkt` | 操作数角色、隐式读写、CSR 读写条件 |
| lower | `instruction-effects/lower.rkt` | 读/写角色 -> 寄存器对、向量组、CSR 条件、`x0` |
| output | `instruction-effects/output.rkt` | 对外纯数据 |
| tables | `instruction-effects/tables.rkt` | 手写语义表 |
| main | `instruction-effects/main.rkt` | 串流水线、导出 API |

调试时可以直接看中间层：

```racket
(insn->form '(add a0 a1 a2))
;; => (native add (a0 a1 a2))

(define ctx (make-context #:extensions 'all #:xlen 'rv64))

(form->resolved ctx (insn->form '(add a0 a1 a2)))
;; => (resolved (native add) (extension rv_i)
;;     (tokens (("rd" . a0) ("rs1" . a1) ("rs2" . a2)))
;;     (operands-bound? #t))

(resolved->roles ctx
          (form->resolved ctx (insn->form '(add a0 a1 a2))))
;; => (roles add (write-gpr x10) (read-gpr x11) (read-gpr x12))
```

---

## 8. 维护与扩展

手写规则集中在 `tables.rkt` 和 `roles.rkt`。改规则时不要动 `resolve.rkt` / `lower.rkt` 的遍历逻辑。

### 8.1 新增源操作数 token

1. 在 `tables.rkt` 的 `source-gpr-tokens` / `source-pair-tokens` /
   `source-vector-tokens` 里加 token；
2. 在 `roles.rkt` 的 `gpr-source-token->roles` / `source-roles` 里补类别；
3. 跑测试。

### 8.2 新增目的操作数 token

1. 在 `tables.rkt` 的 `destination-tokens` 里加 token；
2. 在 `roles.rkt` 的 `destination-token->roles` 里给它分类；
3. 跑测试。覆盖检查会因为新 token 失败，直到补完。

### 8.3 新增 FP 扩展里写 GPR / FP 源 GPR 的指令

在 `tables.rkt` 的 `fp-gpr-destination?` 加写规则；
FP 源寄存器是 GPR 还是 FPR 的例外加到 `fp-source-is-gpr?`。

### 8.4 新增隐式读/写

在 `roles.rkt` 的 `implicit-write-roles` / `implicit-read-roles` 里加 `case` 分支。
如果是 `c_rlist`/`c_sreg` 这类编码字段，复用 `rlist-registers` / `c-sreg-value`。

### 8.5 新增 CSR 读写规则

在 `tables.rkt` 里加到对应集合：

- `csr-always-names`
- `csr-rs1-nonzero-names`
- `csr-zimm-nonzero-names`
- `csr-zimm-always-names`
- `csr-fixed-table`
- `csr-vset-names`
- `csr-ssp-names`

### 8.6 新增固定向量组

在 `tables.rkt` 的 `fixed-vector-write-group-size` 里加模式或名字。

### 8.7 新增编译器伪形式

- `form.rkt` 的 `pseudo-names` 加名字；
- `roles.rkt` 的 `pseudo-write-roles` 加角色。

---

## 9. 错误与限制

### 9.1 会报错的情况

```racket
(definitely-not-an-instruction) ; unknown instruction
(add.aq a0 a1 a2)               ; aq 后缀用在不接受 aq 的指令上
(amocas.q a1 a2 a3)             ; 奇数寄存器不能做 pair
(vadd.vv 1 v2 v3 v4) #:lmul 3   ; 非法 LMUL
(vadd.vv 1 v2 v3 v31) #:lmul 4  ; 向量组越过 v31
(cm.push 3 0)                   ; c_rlist 不在 4..15
```

### 9.2 不建模的内容

- 特权指令对 `mstatus` / `sstatus` / `hstatus` / `vsstatus` / `dcsr` /
  `mnstatus` 的隐式字段读写。这些行为依赖当前特权模式、CSR 当前值、
  已实现扩展和平台配置，不能只由一条指令 s-exp 静态确定；
  因此 `mret` / `sret` / `dret` / `mnret` 的 CSR 读写都为空。
  需要时应在更高层用显式声明/上下文建模；
- 内存写、TLB、页表、cache、`sfence.*`；
- `cbo.*` 的 cache 副作用；
- 运行时 `vtype` 之外的向量状态；
- 陷阱、异常、`ecall` / `ebreak` 的软件约定。

### 9.3 其它边界

- 输入必须是 native 顺序，不是 GAS 顺序；
- `c_rlist` 必须是编码整数 4..15；
- `x0` 写入被丢弃；
- CSR 读写和 GPR/FPR/vector 读写分开返回；
- 普通向量指令的读组和写组都需要调用方提供 `#:lmul`；
- Zilsd RV32 的 `sd` 在当前 `riscv-opcodes` 元数据里缺失，因此工具暂时无法返回它的读写集；
- `riscv-compiler` 目前还不能编码 FPR/vector 表面语法；本工具只按 `instruction-info` 回答读写集。

---

## 10. 测试

```bash
cd riscv/riscv-compiler-test

# 只跑这个工具
racket instruction-effects-test.rkt

# 跑整个 riscv-compiler 测试套件
racket run.rkt
```

测试覆盖：

- GPR / 压缩隐式写 / FP / vector / CSR；
- Zcmp / Zcmt / Zclsd / Zilsd / Zacas / Zicfiss；
- 编译器伪形式；
- 错误路径；
- 分层中间结果；
- 任意命名（虚拟寄存器）透传；
- 公开输出是纯数据（递归检查不含 struct）；
- 所有 `rd*` / `vd` token 的覆盖检查。

---

## 11. 文件索引

| 文件 | 作用 |
| --- | --- |
| `tools/instruction-effects/main.rkt` | 公共 API + 流水线 |
| `tools/instruction-effects/form.rkt` | 第 0 层：s-exp -> form |
| `tools/instruction-effects/resolve.rkt` | 第 1 层：form -> resolved |
| `tools/instruction-effects/roles.rkt` | 第 2 层：resolved -> roles |
| `tools/instruction-effects/lower.rkt` | 第 3 层：roles -> effect（读 + 写） |
| `tools/instruction-effects/output.rkt` | 第 4 层：effect -> 对外表示 |
| `tools/instruction-effects/tables.rkt` | 手写语义表 |
| `tools/instruction-effects/context.rkt` | 扩展选择：`'all` 或显式列表 + xlen |
| `tools/instruction-effects/registers.rkt` | x/f/v 名字规范化；其它名字原样透传 |
| `tools/instruction-effects/types.rkt` | effect / vector-group / csr-access |
| `tools/instruction-effects-cli.rkt` | 命令行包装 |
| `tools/LLVM-COMPARISON.md` | 与 LLVM RISC-V 后端的对照记录 |
| `riscv-compiler-test/instruction-effects-test.rkt` | 回归测试 |

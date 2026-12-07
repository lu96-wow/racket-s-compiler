# instruction-effects：一条指令读/写了哪些寄存器

完整使用手册见 [`USAGE.md`](USAGE.md)。

与 LLVM RISC-V 后端的对照见 [`LLVM-COMPARISON.md`](LLVM-COMPARISON.md)。

这个目录回答一个问题：

> 输入一条 native RISC-V s-expression 指令，返回它读取和修改的寄存器（物理名或前端自己的命名）。

它不是编码器，也不改 `riscv-compiler` 流水线；事实来源仍然是
`riscv-asm` 的 `instruction-info`，这里只补“操作数名 -> 读/写语义”的缺口。

## 快速使用

```racket
(require "tools/instruction-effects/main.rkt")

(instruction-write-registers '(add a0 a1 a2))
;; => '(x10)

(instruction-read-registers '(add a0 a1 a2))
;; => '(x11 x12)

(instruction-write-registers '(fadd.s f0 f1 f2 rne))
;; => '(f0)

(instruction-write-registers '(vadd.vv 1 v2 v3 v4) #:lmul 4)
;; => '(v4 v5 v6 v7)

(instruction-effect '(csrrw a0 a1 mstatus))
;; => ((reads  (gpr x11) (fpr) (vector) (csr (mstatus . 768)))
;;     (writes (gpr x10) (fpr) (vector) (csr (mstatus . 768))))
```

命令行：

```bash
cd riscv/riscv-compiler
racket tools/instruction-effects-cli.rkt --all '(add a0 a1 a2)'
racket tools/instruction-effects-cli.rkt --all --lmul 4 '(vadd.vv 1 v2 v3 v4)'
racket tools/instruction-effects-cli.rkt --all --xlen rv32 '(c.jal 8)'
```

## 命名约定

规范寄存器名是 `xN/fN/vN`。`zero/ra/sp/a0`、`ft0/fa0` 等 ABI 名只是输入兼容别名，
入口会统一转换；物理名在内部角色、隐式写和输出里一律写作 `xN/fN/vN`。

除此之外的任何符号（前端优化里的虚拟寄存器 `my-vreg`、`%r1` 等）不会被拒绝：
它按“不透明寄存器身份”原样进、原样出，所以可以直接用前端自己的命名问读写集。

```racket
(instruction-write-registers '(add myout mya myb))
;; => '(myout)

(instruction-read-registers '(add myout mya myb))
;; => '(mya myb)
```

不透明名字的规则是“推不出来就不猜”：

- `x0` 只在物理名 `x0/zero` 上从读写集删除；虚拟名永远保留；
- 寄存器对（`amocas.q` 等）只回答基名，不会编造第二个名字；
- 向量组（LMUL > 1、`vlNr` 等）只回答基名，不做 `vN..vN+count-1` 展开；
- 隐式寄存器（`c.jal -> x1`、`cm.pop` 的 `c_rlist` 等）仍然是物理名；
- CSR 仍然只认名字或编号，不属于寄存器命名空间。

要区分两类名字时用 `physical-register?` / `opaque-register?`。

## 扩展选择

工具只接受两种形式：

```racket
(instruction-write-registers '(add a0 a1 a2))                  ; 默认 'all + rv64
(instruction-write-registers '(add a0 a1 a2)
                             #:extensions '(rv_i rv_m rv_a))  ; 显式列表
(instruction-write-registers '(c.jal 8)
                             #:extensions 'all
                             #:xlen 'rv32)
```

- `#:extensions` 是 `'all` 或非空扩展符号列表；
- `#:xlen` 默认 `rv64`；显式列表里有 `rv32_*` / `rv64_*` 时会推断并校验；
- 不再使用 `target-rv64-base` / `target-rv64-all` 这种 profile 映射。

## 输出

公开入口只返回纯数据（列表 / 点对），不返回 struct：

```racket
(instruction-effect insn ...)
;; => ((reads  (gpr ...) (fpr ...) (vector ...) (csr ...))
;;     (writes (gpr ...) (fpr ...) (vector ...) (csr ...)))
```

- 每一项是 `(类别 . 内容)`；`(gpr x11 x12)`、`(fpr)`、`(vector)`、`(csr)`；
- `vector` 项是 `(base count source)`，`source` 为 `'fixed` 或 `'lmul`；
- `csr` 项是 `(名字 . 编号)` 点对，例如 `(mstatus . 768)`；
- 取某项用 `(cdr (assq 'gpr (cdr (assq 'reads e))))`。

```racket
(csrrw a0 a1 mstatus)
=> ((reads  (gpr x11) (fpr) (vector) (csr (mstatus . 768)))
    (writes (gpr x10) (fpr) (vector) (csr (mstatus . 768))))

(vadd.vv 1 v2 v3 v4) #:lmul 4
=> ((reads  (gpr) (fpr) (vector (v2 4 lmul) (v3 4 lmul))
            (csr (vl . 3104) (vtype . 3105)))
    (writes (gpr) (fpr) (vector (v4 4 lmul)) (csr)))

(add myout mya myb)
=> ((reads  (gpr mya myb) (fpr) (vector) (csr))
    (writes (gpr myout) (fpr) (vector) (csr)))
```

只需要扁平列表时用：

```racket
(instruction-write-registers insn ...)  ; 写集：gpr + fpr + 展开后的 vector
(instruction-read-registers insn ...)   ; 读集：gpr + fpr + 展开后的 vector
(instruction-csr-writes insn ...)       ; CSR 写集（名字列表）
(instruction-csr-reads insn ...)        ; CSR 读集（名字列表）
```

`effect->data` 接受分层入口 `roles->effect` 的 struct 结果，同样返回上面的纯数据。
`effect` / `vector-group` / `csr-access` 这些 struct 只出现在分层内部（`lower.rkt`）。

## 分层

流水线只有四步，每一步只做一件事：

```text
s-exp
  -> form      (native | pseudo | non-code ...)        ; 形状分类
  -> resolved  (查 instruction-info + 绑定操作数)       ; 编码事实
  -> roles     (read-gpr / write-gpr / read-vector / write-vector / ...)  ; 语义角色
  -> effect    (展开寄存器对/向量组、CSR 条件、丢 x0)   ; 读集 + 写集
  -> output    (effect -> 纯数据 / 扁平列表)
```

对应文件：

| 层 | 文件 | 只回答什么 |
| --- | --- | --- |
| form | `instruction-effects/form.rkt` | 这是真指令、编译器伪形式，还是 label/data |
| resolve | `instruction-effects/resolve.rkt` | 名字对应的 `instruction-info` 是哪个，操作数怎么一一绑定 |
| roles | `instruction-effects/roles.rkt` | 每个操作数的语义角色；隐式读写；CSR 读写条件 |
| lower | `instruction-effects/lower.rkt` | 读/写角色 -> 寄存器对、向量组、CSR 条件、x0 的机械展开 |
| output | `instruction-effects/output.rkt` | 如何投影成对外纯数据 |
| tables | `instruction-effects/tables.rkt` | 手写语义表；不放遍历逻辑 |
| main | `instruction-effects/main.rkt` | 串流水线，导出公共 API |

## 语义从哪里来

1. **操作数名** 来自 `instruction-info-operands`，所以 `aq`/`rl` 仍然按后缀处理。
2. **寄存器类别** 不能只看名字：`fadd.s` 的 `rd` 是 FPR，`fcvt.w.s` 的 `rd` 是 GPR；
   向量扩展里的 `rd` 也可能是 GPR（`vmv.x.s`、`vsetvli`）或 FPR（`vfmv.f.s`）。
   这些规则集中在 `tables.rkt`。
3. **隐式写** 在 `roles.rkt` 单独列表：`c.addi16sp -> x2`、
   `c.jal/c.jalr/cm.jalt -> x1`、`cm.pop*` 的 `c_rlist`、
   `cm.mvsa01`/`cm.mva01s` 等。
4. **特殊形态**：`fence`/`fence.tso`/`fence.i` 的 `rd` 不是写目的；
   `amocas.q`、`ld`/`c.ld`/`c.ldsp` 的 `_e` 字段写寄存器对；
   `csrr*` 有条件地写 CSR；`vset*` 写 `vl`/`vtype`。
5. **手写表只放事实**：目的 token 集合、FP/GPR 例外、隐式写、CSR 规则、
   固定向量组大小都在 `tables.rkt` / `roles.rkt`，不散在遍历代码里。

## 覆盖范围

当前 `riscv-asm` 生成表（本仓库快照）：

| 扩展选择 | 扩展数 | instruction-info 数 | 唯一助记符数 | 查表冲突 |
| --- | ---: | ---: | ---: | ---: |
| `'all` + `#:xlen 'rv64` | 94 | 1152 | 1010 | 0 |
| `'all` + `#:xlen 'rv32` | 88 | 1086 | 957 | 0 |
| 全部 generated 扩展 | 110 | 1232 | - | - |

`instruction-effects/` 对所有 `rd*` / `vd` 目的操作数 token 已覆盖；
`riscv-compiler-test/instruction-effects-test.rkt` 里有一个覆盖检查，
新增 token 时测试会失败，提醒补规则。测试里还按层检查
`insn->form -> form->resolved -> resolved->roles -> roles->effect` 的中间结果。

另外用一次性审计脚本对 110 个扩展、1232 条 `instruction-info`
逐条用合成操作数跑过，0 报错。这个审计验证的是“每条 info 都能解析、
所有目的 token 都有分类”，不替代 ISA 语义审查。

## 已知边界

- **向量组大小**：普通向量指令的读组和写组大小来自运行时 `vtype` 的 LMUL。
  工具用 `#:lmul` 参数；默认 1。整寄存器指令和 mask load/store 不受它影响。
- **读集**：`csr-reads` 包含显式 CSR 读、FP 动态舍入的 `frm` 读、
  `rdcycle` 等、shadow stack 的 `ssp`，以及非 `vset*` 向量指令的
  `vl` / `vtype` 读。`vadd.vv` 在 `vm=0` 时会读 `v0` mask。
  `mret` / `sret` 等特权状态读不建模。
- **已知对照差异**：Zilsd RV32 的 `sd` 在当前 `riscv-opcodes` 元数据里缺失；
  FP `fflags` 异常标志不建模。向量 FP 的 `FRM` 读已按精确 mnemonic 表对齐。
  详见 [`LLVM-COMPARISON.md`](LLVM-COMPARISON.md)。
- **CSR / 特权状态**：`csr-writes` 只列显式 CSR 指令、`vset*` 的
  `vl`/`vtype`、shadow stack 的 `ssp`。`mret`/`sret`/`dret`/`mnret`
  对 `mstatus`/`sstatus`/`hstatus`/`vsstatus`/`dcsr`/`mnstatus`
  的隐式字段修改依赖运行时特权模式、CSR 值和实现配置，不在范围；
  需要时应在更高层用显式声明/上下文建模。
- **`c_rlist`**：Zcmp 的 `c_rlist` 是 4 位编码字段 4..15；工具按规范解码。
  不把 GAS 风格 `{ra, s0-s2}` 文本当输入。
- **编译器表面语法**：`riscv-compiler` 目前只实现 GPR / CSR 的 operand kind；
  FPR / vector 的 s-expression 还不能走 `encode-instruction`。
  本工具按 `instruction-info` 直接回答读写集，不代表这些形式已经能编码。
- **内存/平台副作用**：store、AMO、`cbo.*`、`sfence.*` 等不改架构 GPR 时返回空；
  它们对内存/TLB 的影响不是“被修改的寄存器”。

## 文件

| 文件 | 作用 |
| --- | --- |
| `instruction-effects/main.rkt` | 公共 API + 四层流水线 |
| `instruction-effects/form.rkt` | 第 0 层：s-exp -> form |
| `instruction-effects/resolve.rkt` | 第 1 层：form -> resolved |
| `instruction-effects/roles.rkt` | 第 2 层：resolved -> roles |
| `instruction-effects/lower.rkt` | 第 3 层：roles -> effect（读 + 写） |
| `instruction-effects/output.rkt` | 第 4 层：effect -> 对外表示 |
| `instruction-effects/tables.rkt` | 手写语义表 |
| `instruction-effects/context.rkt` | 扩展选择：`'all` 或显式列表 + xlen |
| `instruction-effects/registers.rkt` | x/f/v 名字规范化；其它名字原样透传 |
| `instruction-effects/types.rkt` | effect / vector-group / csr-access |
| `instruction-effects-cli.rkt` | 命令行包装 |

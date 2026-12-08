# riscv-compiler

RISC-V s-expression 汇编器。

> **只认 `riscv-opcodes` native 顺序；不再提供 GAS 方言层。**

## 流水线

```text
[可选] rich-data + program-items
  -> [可选] expand-data
  -> [可选] flatten
  -> [可选] lower-code        ; 前端结构: blocks + falls
  -> validate                 ; 显式形式 arity/形状
  -> [可选] emit-unit         ; 布局前接口
  -> layout
  -> check
  -> bind-labels
  -> encode
  -> [可选] emit-program
```

核心后端只有 `(validate layout check bind-labels encode)`（`core-flow`），
输入 `code + data-items + layout-spec`。label 名字表 / 跨单元接口 / program 壳
都是可选功能：不选进 flow 就不需要对应输入，产物里也不会出现空的元数据字段。

输入是 canonical native；没有可选别名层。

```racket
core-flow    = '(validate layout check bind-labels encode)
default-flow = '(expand-data flatten lower-code validate emit-unit
                 layout check bind-labels encode emit-program)
```

`lower-code` 只做前端结构（blocks + falls），不建 CFG、不做 DCE。`layout` 只度量位置；`check` 只检查前端显式选择的跳转/地址形式，不改尺寸。

## native 顺序

canonical 操作数顺序来自 `riscv-asm` 的 `instruction-info-operands`，去掉 `aq` / `rl`：

```scheme
(sw 8 sp t0)            ; simm12 rs1 rs2
(beq (L) a0 a1)         ; bimm12 rs1 rs2
(csrrw a0 a1 mstatus)   ; rd rs1 csr
(ble (L) a1 a0)         ; bimm12 rs2 rs1
```

`aq` / `rl` 仍然用助记符后缀：

```scheme
(amoadd.d.aqrl a0 a1 a2)
```

## 文档

| 文档 | 内容 |
| --- | --- |
| [`API.md`](API.md) | **统一对外入口 `api.rkt`：主流程、编码、尺寸、层入口、读取器** |
| [`USAGE.md`](USAGE.md) | **完整使用手册：语法、API、流水线、产物、边界** |
| [`SYNTAX.md`](SYNTAX.md) | native 表面语法 |
| [`RICH-DATA.md`](RICH-DATA.md) | rich-data 的完整数据语法与展开规则 |
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | 分层地图与 stage |
| [`IR.md`](IR.md) | 层间 IR 类型 |
| [`DATA.md`](DATA.md) | 数据形状、解析入口、共享解析器与重复逻辑清单 |
| [`encode/syntax/DESIGN.md`](encode/syntax/DESIGN.md) | native plan / direct form |
| [`flow/DESIGN.md`](flow/DESIGN.md) | 构建流与硬边界 |
| `*/DESIGN.md` | 每层细节 |

## 跑

```bash
cd riscv-compiler
racket test/compiler-test.rkt
```

外部依赖：

- `../riscv-asm`：指令编码表
- `../riscv-help`：`li` / `la` / 显式形式展开，以及统一的 `instruction-size`

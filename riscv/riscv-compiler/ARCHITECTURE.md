# riscv-compiler 架构

> 每层只关心自己的 s-exp 和设计。层作用、s-exp 类型、设计思路放在各自的 `DESIGN.md`。
> 人写的输入语法见 [`SYNTAX.md`](SYNTAX.md)。
> **跨层硬边界集中在 [`flow/DESIGN.md`](flow/DESIGN.md)**；尺寸/寄存器策略约束见 [`CONSTRAINTS.md`](CONSTRAINTS.md)。本文只做地图。

## 流水线

```text
[可选] rich-data + program-items
  -> [可选] expand-data
  -> [可选] flatten
  -> [可选] lower-code
  -> validate
  -> [可选] emit-unit
  -> layout
  -> check
  -> bind-labels
  -> encode
  -> [可选] emit-program
```

**核心后端**只有 `validate -> layout -> check -> bind-labels -> encode`
（`flow.rkt` 的 `core-flow`），输入是 `code` + `data-items` + `layout-spec`，输出
`build`（`link` + `provides` + `segment`）。它不认识 unit、program。

上面标 `[可选]` 的层是功能扩展，按需加进 flow：

| 可选功能 | 层 | 产物 |
| --- | --- | --- |
| rich 数据 | `expand-data` | `data-items` |
| label 名字表 | `flatten` | `names`（链 → 位置） |
| 扁平 code | `lower-code` | `code` |
| 跨单元接口 | `emit-unit` | `unit` |
| 最终 program 壳 | `emit-program` | `program` |

不跑某个可选层，就不需要它的输入，产物里也不会出现它的空壳字段。

- 输入是 canonical native；没有可选别名层。
- `lower-code` 是前端结构层：扁平 item -> `code`（blocks + falls），不建 CFG、不做 DCE。
- code 段可以包含受控的 `inline-data`（静态数据/地址），它是 block terminator，
  不是 label，也不引入任何 ABI 语义。
- `layout` 只度量位置；`check` 检查显式形式，不改尺寸。
- `measured-layout` 只有 `anchors`，没有绝对地址。
- `bind-labels` 把 `anchors` 落到 `symbols`，产出可编码的 `bound-layout`。

## 外部调用方：`api.rkt`

[`api.rkt`](api.rkt) 是**唯一的对外入口**。其它后端 / 前端
（`riscv-core`、未来的 L0 降级器）只允许 require 它，不直接依赖
`encode/insn.rkt`、`target.rkt`、`flow/`、`layout/` 等内部路径。

按用途分区：

| 分区 | 内容 |
| --- | --- |
| 主流程 | `compile` / `run-flow` / `run-stage` / `core-flow` / `default-flow` / stage 表 |
| 指令编码 | `encode-instruction` / `instruction-arity` / `known-instruction?` |
| 指令尺寸 | `instruction-size` / `instructions-size` / `li` / `la` / 分支跳转展开 |
| target | `target?` / `target-xlen` / `target-extensions` / profile / padding |
| 层入口 | `expand-data` / `blockify` / `layout-program` / `check-layout` / ... |
| 数据模型 | `form?` / `code?` / `layout-*` / `symbol-*` / `eval-address` |
| 接口文件 | `unit` / `program` / `link-file` / `externs` |

`api.rkt` 只做 re-provide，不实现逻辑。这样内部模块搬家（例如
`riscv-encode/`）时，只需要改这一个文件。完整 API 见 [`API.md`](API.md)。

## 层索引

| stage | 文件 | 作用 |
| --- | --- | --- |
| `expand-data` | `expand-data/expand.rkt` | [可选] rich 数据 → 核心数据 item |
| `flatten` | `flatten/flatten.rkt` | [可选] label 链整理 + 名字表 |
| `lower-code` | `frontend/blockify.rkt` | [可选] 扁平 item -> `code`（blocks + falls） |
| `validate` | `code/validate.rkt` | 显式形式 arity/形状检查；不改代码 |
| `emit-unit` | `unit.rkt` | [可选] 布局前接口：label 声明 / kind |
| `layout` | `layout/layout.rkt` | 放置 + 尺寸 + anchors/problems；不选形式 |
| `check` | `check/check.rkt` | 检查显式控制转移/地址形式；只报 problems |
| `bind-labels` | `bind-labels/bind.rkt` | anchors → symbols，最终宽度/容量检查 |
| `encode` | `encode/encode.rkt` | bound-layout → 每段字节 |
| `emit-program` | `program.rkt` | [可选] 组装 `(program (internal …) (external …))` |
| `flow` | `flow/flow.rkt` | 用 stage 表 + 选择器串流程 |

使用手册：

- [`USAGE.md`](USAGE.md)

每层细节：

- [`SYNTAX.md`](SYNTAX.md)
- [`expand-data/DESIGN.md`](expand-data/DESIGN.md)
- [`flatten/DESIGN.md`](flatten/DESIGN.md)
- [`layout/DESIGN.md`](layout/DESIGN.md)
- [`check/DESIGN.md`](check/DESIGN.md)
- [`bind-labels/DESIGN.md`](bind-labels/DESIGN.md)
- [`encode/DESIGN.md`](encode/DESIGN.md)
- [`encode/syntax/DESIGN.md`](encode/syntax/DESIGN.md)
- [`flow/DESIGN.md`](flow/DESIGN.md)
- [`CONSTRAINTS.md`](CONSTRAINTS.md)

## 顶层共享模块

| 文件 | 内容 |
| --- | --- |
| `sexp.rkt` | form / name / path / as-items；数据 item（含 `inline-data` 外壳）；地址表达式形状与 `eval-address(expr, resolve)` |
| `code.rkt` | backend 代码契约：`code` / `blocks` / `falls`；不含 CFG |
| `code/insn.rkt` | 指令分类、目标位置、显式形式 arity |
| `frontend/blockify.rkt` | 前端参考结构：扁平 item -> `code` |
| `meta.rkt` | 带标签元数据的公共读取器：`tagged-form?` / `tag-ref` / `tag-ref*` / `tag-values` / `row-ref*` / `row-values*` |
| `unit.rkt` | 布局前接口：label 声明 / kind |
| `target.rkt` | `(struct target (xlen extensions))`；端序固定 little；`integer->bytes` / `padding-bytes` |

## 外部包

| 包 | 用途 |
| --- | --- |
| `../riscv-asm` | 指令编码表与位域检查 |
| `../riscv-help` | `li` / `la` / 显式分支跳转展开、判据、`instruction-size` |

## 文档约定

每层 `DESIGN.md` 只写三件事：

1. 这层做什么。
2. 它认识哪些 s-exp、吃什么/吐什么。
3. 为什么这样设计，以及它不碰什么。

跨层阶段、绝对地址、problems 等硬规则放在 `flow/DESIGN.md`；尺寸与寄存器策略约束放在 `CONSTRAINTS.md`。

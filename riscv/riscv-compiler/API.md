# riscv-compiler 统一 API

外部调用方只需要依赖一个文件：

```racket
(require "riscv-compiler/api.rkt")
```

从 `riscv-compiler-test/` 里使用时：

```racket
(require "../riscv-compiler/api.rkt")
```

`api.rkt` 只做 re-provide，不实现逻辑。包内各层仍然直接依赖自己的模块；
包外不应该 require `flow/`、`layout/`、`bind-labels/`、`encode/`、`target.rkt`
这类内部路径。

---

## 1. 稳定性约定

| 类别 | 内容 | 稳定性 |
| --- | --- | --- |
| 主流程 | `compile` / `run-flow` / `stage` 表 | 稳定 |
| 指令编码 | `encode-instruction` / `instruction-arity` / `known-instruction?` | 稳定 |
| 指令尺寸 | `instruction-size` / `instructions-size` | 稳定 |
| target | `target?` / `target-xlen` / `target-extensions` | 稳定 |
| 层入口 | `expand-data` / `layout-program` / `check-layout` / ... | advanced，随 IR 形状演进 |
| s-exp / layout 读取器 | `form?` / `code?` / `layout-*` / `symbol-*` | advanced |
| 内部模块 | `encode/insn.rkt`、`target.rkt`、`flow/flow.rkt` 等 | 不作为对外路径承诺 |

如果只需要“编译一份程序”，用主流程即可。只有需要自己做部分流水线、
或读取中间产物时，才使用“层入口”和“读取器”。

---

## 2. 主流程

| API | 作用 |
| --- | --- |
| `compile target seeds [flow]` | 跑完整默认流，返回 `build` |
| `run-flow target selector seeds` | 按层名 / 层组 / 片段跑，返回 context |
| `run-stage target stage-name seeds` | 只跑一层，返回该层 `provides` |
| `flow-value context name` | 从 context 取一个在途值 |
| `core-flow` | `(validate layout check bind-labels encode)` |
| `default-flow` | 包含全部可选层的默认流 |
| `stage-table` / `stage-names` | 查询 stage |
| `stage?` / `stage-name` / `stage-requires` / `stage-provides` / `stage-doc` | stage 元数据 |
| `providers-of` | 查询谁提供某个在途值 |
| `stage-groups` / `group-names` / `select-stages` | 层组与选择器 |

示例：

```racket
(require "riscv-compiler/api.rkt")

(define target target-rv64-base)

(define seeds
  (list (cons 'code
              (blockify '((label main)
                          (jalr x0 ra 0))))
        (cons 'data-items '())
        (cons 'layout-spec
              '((segments
                 (segment (name c) (kind code)
                          (start #x1000) (end #x1100) (align 4)))
                (place c (main))))))

(define build (compile target seeds core-flow))
```

需要分两段跑：

```racket
(define front (run-flow target 'frontend seeds))
(define back  (run-flow target 'backend front))
(define build (flow-value back 'build))
```

---

## 3. 指令编码

| API | 作用 |
| --- | --- |
| `encode-instruction target name operands` | 真实指令 → `(values word byte-width)` |
| `instruction-arity target name` | 该指令接受的表面操作数个数 |
| `known-instruction? target name` | target 的扩展集下是否认识该指令 |

示例：

```racket
(define-values (word width)
  (encode-instruction target 'add '(a0 a1 a2)))

;; word  = 指令字
;; width = 4
```

注意：

- `encode-instruction` 只接受真实指令；
- `li` / `la-pcrel` / `branch-jal` / `branch-auipc-jalr` / `jump-auipc-jalr`
  这类后端显式形式要先由 `riscv-help` 展开；
- ABI 专用伪指令（例如 `ret`）不进入 core 语法。

---

## 4. 指令尺寸与伪指令展开

### 4.1 尺寸

| API | 作用 |
| --- | --- |
| `instruction-size insn #:word-size` | 单条形式的字节数 |
| `instructions-size insns #:word-size` | 多条形式的字节总数 |
| `la-pcrel-li-add-size #:word-size` | 远 `la` 的固定上界 |

```racket
(instruction-size '(add a0 a1 a2))                     ; 4
(instruction-size '(c.addi a0 1))                      ; 2
(instruction-size '(li a0 2048))                       ; 8
(instruction-size '(la-pcrel a0 (x)))                  ; 8
(instruction-size '(la-pcrel-li-add a0 t0 (x)))        ; 40 (rv64)
(instruction-size '(branch-jal beq a0 a1 (x)))         ; 8
(instruction-size '(branch-auipc-jalr t0 beq a0 a1 (x))) ; 12
(instruction-size '(jump-auipc-jalr ra ra (x)))        ; 8
```

支持的真实指令 / 显式形式：

- `c.*` → 2
- `li` → 由常量精确决定
- `la-pcrel` → 8
- `la-pcrel-li-add` → rv32 16 / rv64 40 固定上界
- `branch-jal` → 8
- `branch-auipc-jalr` → 12
- `jump-auipc-jalr` → 8
- 其它 native → 4

`instruction-size` 是尺寸 API，不是合法性检查 API：

- 不认识的 form 也按 4 字节返回；
- 不检查寄存器、立即数范围、跳转距离；
- 不需要 label 地址；
- `la-pcrel-li-add` 返回上界，短出来的部分由 `encode` 补 `nop`。

### 4.2 常量 / 地址装载

| API | 作用 |
| --- | --- |
| `li rd value` | 常量装载展开 |
| `li-size rd value` | 常量装载尺寸 |
| `load-pcrel rd delta` | PC 相对地址装载 |
| `load-pcrel-size` | 近 `la` 尺寸 |
| `load-pcrel-far rd delta #:scratch ...` | 远 PC 相对装载 |
| `load-pcrel-far-size` | 远 `la` 尺寸 |
| `la-gp` / `la-frame` / `*-size` | 平台基址 / 栈帧相对地址 |

### 4.3 跳转 / 分支 / 范围

| 类别 | API |
| --- | --- |
| 跳转 | `jump-cj` / `jump-cjal` / `jump-jal` / `jump-auipc-jalr` / `jump-jalr` / `jump-pcrel-far` / `jump-abs` |
| 分支 | `branch-c` / `branch-b` / `branch-long` |
| 范围判断 | `fits-s12?` / `fits-cjump?` / `fits-branch?` / `fits-cbranch?` / `fits-jal?` / `fits-jalr12?` / `fits-auipc-pair?` |
| 寄存器 | `register?` / `register->number` / `same-register?` / `zero-register?` / `compressed-branch-register?` |

这些函数只做“已知数值的展开”，不解析 label、不做 reloc、不做布局。

---

## 5. target

| API | 作用 |
| --- | --- |
| `target` / `target?` | target 结构 |
| `target-xlen` | `'rv32` / `'rv64` |
| `target-extensions` | 扩展集 |
| `target-rv64-base` | 当前默认 rv64 profile |
| `target-rv64-all` | rv64 + 所有非 rv32 扩展 |
| `target-rv32-all` | rv32 + 所有非 rv64 扩展 |
| `integer->bytes` | 按 little-endian 落字节 |
| `padding-bytes` | code 填 nop / data 填 0 |

端序固定 little。`target` 是显式参数，没有全局 current-target。

---

## 6. 层入口（advanced）

| 层 | API |
| --- | --- |
| `expand-data` | `expand-data` / `expand-item` / `width-form?` / `width-of` |
| `flatten` | `flatten-program` / `flatten-inputs` / `flatten-items` |
| `lower-code` | `blockify` / `code-of` |
| `validate` | `validate-code` |
| `layout` | `layout-program` |
| `check` | `check-layout` |
| `bind-labels` | `bind-labels` |
| `encode` | `encode-layout` |
| `emit-unit` | `make-unit` |
| `emit-program` | `make-program` |

示例：只跑核心后端，但自己读中间产物：

```racket
(define measured
  (layout-program target code data-items layout-spec))

(define checked
  (check-layout target measured))

(define bound
  (bind-labels checked))

(define build
  (encode-layout target bound))
```

这些入口的输入 / 输出形状由 `IR.md` 和各层 `DESIGN.md` 定义。

---

## 7. 数据模型与读取器

### 7.1 s-exp 基础

| API | 作用 |
| --- | --- |
| `form?` / `name?` / `path?` / `normalize-path` | 形状 |
| `as-items` | 把输入壳剥成 item 列表 |
| `byte?` | 0..255 |
| `label-form?` / `bytes-form?` / `align-form?` / `pad-form?` / `fill-form?` / `value-form?` | 核心数据 item |
| `inline-data-form?` / `inline-data-items` | code 内嵌数据 |
| `address-expr?` / `address-expr-chains` / `eval-address` | 地址表达式 |

地址表达式：

```racket
expr := integer
      | (链)
      | (+ expr expr ...)
      | (- expr expr ...)
```

### 7.2 `code` 模型

| API | 作用 |
| --- | --- |
| `code?` / `code-blocks` / `code-falls` | 读取 `code` |
| `make-code` | 构造 `code` |
| `block-head` / `block-items` / `make-block` | block |
| `fall-from` / `fall-to` / `make-fall` | fall |
| `code->sexp` / `sexp->code` | 转换 |

### 7.3 指令分类

| API | 作用 |
| --- | --- |
| `branch-instruction?` / `jump-instruction?` / `indirect-instruction?` / `trap-instruction?` | 分类 |
| `ends-block?` / `falls-through?` | 控制流事实 |
| `unconditional-jump?` | 无条件直接跳转 |
| `jump-target` / `jump-target-position` / `jump-register` | 目标位置 / link 寄存器 |
| `check-transfer-arity!` | 显式形式 arity |
| `label-path` | label 的链 |

### 7.4 数据 / 段 / 显式形式

| API | 作用 |
| --- | --- |
| `compressed-form?` | `c.*` |
| `reserve-form?` / `reserve-size` | hole 段位置 |
| `value-width` / `value-payload` | value 字段 |
| `la-pcrel-form?` / `la-pcrel-li-add-form?` / `la-pcrel-li-add-tmp` | `la` 形式 |
| `branch-auipc-jalr-scratch` / `jump-auipc-jalr-link` / `jump-auipc-jalr-base` | 显式远形式字段 |
| `item-kind` / `item-size` / `item-kind-allowed-in?` | item 分类 / 尺寸 / 段约束 |
| `branch-form?` / `jump-form?` / `control-form?` / `control-target` / `control-target-position` | 控制转移 |
| `form-range` | 形式范围 |
| `segment-form?` / `segment-kind?` / `segment-field` / `segment-field*` / `segment-items` | 段读取 |

### 7.5 layout / bound-layout

| API | 作用 |
| --- | --- |
| `layout-phase` / `layout-origin` / `layout-externs` | measured / bound 公共字段 |
| `layout-problems` / `layout-segments` / `layout-anchors` | 布局字段 |
| `bound-layout?` | 是否 bound |
| `layout-symbols` / `layout-link` / `layout-provides` | bound 的符号 / link / provides |
| `symbol-row` / `symbol-address` | 符号行 |
| `eval-symbol-address` | 用最终符号表求地址表达式 |

---

## 8. unit / program / link / externs

| API | 作用 |
| --- | --- |
| `unit-form?` / `parse-units` | unit 形状 |
| `unit-target` / `unit->label-kinds` / `unit->label-decls` / `unit-label-declarations` | unit 读取 |
| `program-internal` / `program-external` | 读取最终 program |
| `link-file` / `link-file->string` / `write-link-file` | 从 build 写 link 文件 |
| `parse-externs` / `extern-rows` / `extern-names` / `extern-link-tables` | 读取输入侧外部符号 |

link 文件形状：

```racket
(link (base B) (symbol 链 地址) ...)
```

它和输入侧 `externs` 完全同形，可以直接作为下一份编译的输入。

---

## 9. 不应该依赖的内部模块

包外不要直接 require：

```text
flow/flow.rkt
layout/layout.rkt
layout/forms.rkt
check/check.rkt
bind-labels/bind.rkt
encode/encode.rkt
encode/insn.rkt
encode/syntax/*
target.rkt
```

这些模块的边界、命名和参数设计属于实现细节。需要新增对外能力时：

1. 先判断是否属于主流程、层入口、数据模型还是接口文件；
2. 在本文件的对应分区里 re-provide；
3. 同步更新 `API.md`；
4. 如果只是内部使用，不要加进 `api.rkt`。

---

## 10. 相关文档

| 文档 | 内容 |
| --- | --- |
| [`USAGE.md`](USAGE.md) | 完整使用手册 |
| [`SYNTAX.md`](SYNTAX.md) | native 表面语法 |
| [`RICH-DATA.md`](RICH-DATA.md) | rich data |
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | 分层地图 |
| [`IR.md`](IR.md) | 层间 IR 类型 |
| [`flow/DESIGN.md`](flow/DESIGN.md) | flow 与硬边界 |

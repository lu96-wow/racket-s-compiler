# RISC-V 数据输入手册

> 适用目录：`riscv/riscv-compiler/`
>
> 本文完整描述两件事：
>
> 1. **怎么把数据交给 `riscv-compiler`**（API、seed、流水线、驱动方式）；
> 2. **它能接受的数据表面语法**（rich-data、核心 data item、struct、layout spec、外部符号）。
>
> 代码指令的表面语法不在本文范围；见 `riscv/riscv-compiler/SYNTAX.md` 与 `USAGE.md`。
>
> 本文以仓库当前实现为准，示例均已在本机跑过。对应源码：
>
> - `riscv/riscv-compiler/expand-data/expand.rkt`
> - `riscv/riscv-compiler/struct/struct.rkt`
> - `riscv/riscv-compiler/layout/layout.rkt`
> - `riscv/riscv-compiler/flow/flow.rkt`
>
> 原始分层文档：`USAGE.md`、`RICH-DATA.md`、`STRUCT.md`、`DATA.md`、`IR.md`。

---

## 目录

1. [定位与能力边界](#1-定位与能力边界)
2. [快速开始](#2-快速开始)
3. [入口与 API](#3-入口与-api)
4. [通用 s-expression 约定](#4-通用-s-expression-约定)
5. [数据表面语法：rich-data](#5-数据表面语法rich-data)
6. [核心数据 item](#6-核心数据-item)
7. [struct：具名布局与静态数据](#7-struct具名布局与静态数据)
8. [段与 layout-spec](#8-段与-layout-spec)
9. [名字、模块、外部符号](#9-名字模块外部符号)
10. [产物读取](#10-产物读取)
11. [错误与 problems](#11-错误与-problems)
12. [尺寸、值域、对齐速查](#12-尺寸值域对齐速查)
13. [限制与不支持项](#13-限制与不支持项)
14. [完整示例](#14-完整示例)
15. [文件索引](#15-文件索引)

---

## 1. 定位与能力边界

### 1.1 它是什么

`riscv-compiler` 是一个 **Racket 库**，把 s-expression 形式的 RISC-V 程序、数据和布局描述变成：

- 每个段的字节；
- 符号表和 `link` 表；
- 给下一份编译单元使用的接口元数据；
- 最终 `(program (internal …) (external …))` s-expression。

它 **不是** GAS 文本汇编器：没有词法/语法解析器，输入直接就是 Racket 的
真列表、symbol、number、string。

### 1.2 数据相关流水线

```text
rich-data + program-items
  -> expand-struct      ; struct 定义 / 静态数据 / 字段访问展开
  -> expand-data        ; rich 数据 -> 核心 data item
  -> flatten            ; module / provide / require 名字解析
  -> lower-code         ; 扁平 item -> code(blocks + falls)
  -> validate           ; 显式形式 arity/形状
  -> emit-unit          ; 布局前接口
  -> layout             ; 段、对齐、偏移、anchors
  -> check              ; 目标/范围/scratch 检查
  -> bind-labels        ; 绝对地址、link、宽度/容量
  -> encode             ; 字节
  -> emit-program       ; 最终 (program …)
```

数据只走其中几层：

```text
rich-data
  -> expand-struct
  -> expand-data
  -> flatten
  -> layout
  -> check
  -> bind-labels
  -> encode
```

`expand-data` 之后，rich 名字（`b32`、`utf-stringz`、`bN-array`）全部消失，
只剩核心 item：`label` / `value` / `bytes` / `fill` / `pad` / `align`。

### 1.3 能力边界

支持：

- 定宽整数、数组、UTF-8 字符串、对齐；
- 地址表达式（label 地址、加、减）；
- `struct` 布局、静态数据、`sizeof` / `offsetof`、字段 load/store；
- 模块 `provide` / `require` / `prefix-in` / `rename-in` / `rename-out`；
- 外部符号 link 表、跨编译单元的 struct/label 元数据；
- 段 `code` / `data` / `hole`；
- 数据段字节输出。

不支持：

- 读取源文件、命令行入口（核心是库；驱动要自己写）；
- 外部二进制文件内嵌（没有 `incbin`；需前端自己变成 `(bytes …)`）；
- ELF / 重定位 / 动态链接；
- bitfield、union、packed、显式字段 offset、动态数组下标；
- 自动短/远形式选择、自动 relaxation。

---

## 2. 快速开始

> 下面的 Racket 例子假设脚本放在仓库根目录（与 `amd64/`、`riscv/` 同级），
> 所以 `require` 写的是 `"riscv/riscv-compiler/..."`。如果脚本放在别处，
> 把路径改成相对脚本的位置，或用 `(file "…")`。

### 2.1 纯数据：最小可运行例子

```racket
#lang racket
(require "riscv/riscv-compiler/flow/flow.rkt"
         "riscv/riscv-compiler/target.rkt")

(define target target-rv64-base)

(define rich-data
  '((label d table)
    (b32 #x11223344)
    (utf-stringz "hi")))

(define layout-spec
  '((origin #x100000)
    (segments
     (segment (name d) (kind data) (start #x200000) (end #x200FFF) (align 8)))
    (place d (d table))))

(define ctx
  (run-flow target default-flow
            (list (cons 'program-items '())   ; 纯数据可以给空
                  (cons 'rich-data rich-data)
                  (cons 'layout-spec layout-spec))))

(define build (flow-value ctx 'build))
```

实际输出（本机运行结果）：

```scheme
(segment (name d) (kind data) (start 2097152) (size 7)
         (bytes #"D3\"\21hi\0"))
```

即：

```text
44 33 22 11 68 69 00
```

`#x11223344` 按 little-endian 落成 `44 33 22 11`，`"hi"` 落成 `68 69`，
`utf-stringz` 末尾补 `00`。

### 2.2 代码 + 数据

```racket
#lang racket
(require "riscv/riscv-compiler/flow/flow.rkt"
         "riscv/riscv-compiler/target.rkt")

(define target target-rv64-base)

(define program-items
  '((label main)
    (la-pcrel t0 (table))
    (ld t1 t0 0)
    (add a0 a0 t1)
    (jalr x0 ra 0)))

(define rich-data
  '((struct (point) (x b32) (y b32))
    (label table)
    (struct-data point (x 1) (y 2))
    (utf-stringz "ok")))

(define layout-spec
  '((origin #x100000)
    (segments
     (segment (name c) (kind code) (start #x100000) (end #x100FFF) (align 16))
     (segment (name d) (kind data) (start #x200000) (end #x200FFF) (align 8)))
    (place c (main))
    (place d (table))))

(define ctx
  (run-flow target default-flow
            (list (cons 'program-items program-items)
                  (cons 'rich-data rich-data)
                  (cons 'layout-spec layout-spec))))

(define build (flow-value ctx 'build))
```

本机输出：

```scheme
(segment (name c) (kind code) (start 1048576) (size 20)
         (bytes #"\227\2\20\0\223\202\2\0\3\263\2\0003\5e\0g\200\0\0"))
(segment (name d) (kind data) (start 2097152) (size 11)
         (bytes #"\1\0\0\0\2\0\0\0ok\0"))
```

### 2.3 只展开数据

```racket
(require "riscv/riscv-compiler/expand-data/expand.rkt")

(expand-data '((b16 258)))
;; => ((value 2 258))

(expand-data '((utf-stringz "hi")))
;; => ((bytes 104 105 0))

(expand-data '((b8-array 5 1 2)))
;; => ((value 1 1) (value 1 2) (fill 3 2))

(expand-data '((b32-array 4 0)))
;; => ((fill 16 0))

(expand-data '((b64 (+ (d t) 8))))
;; => ((value 8 (+ (d t) 8)))
```

或用 stage API：

```racket
(define out (run-stage target 'expand-data (list (cons 'rich-data rich-data))))
(hash-ref out 'data-items)
```

---

## 3. 入口与 API

### 3.1 seed（在途值）

`run-flow` / `run-stage` / `compile` 的输入是 seed 列表：`((名字 . 值) …)`。

数据相关 seed：

| seed | 内容 | 谁产出 / 谁消费 |
| --- | --- | --- |
| `rich-data` | 人写的数据定义 | seed → `expand-struct` / `expand-data` |
| `data-items` | 核心数据 item | `expand-data` / seed → `flatten` / `layout` |

> 注意：默认流里 `expand-data` 会用 `rich-data` 的结果 **覆盖** `data-items`。
> 如果你要直接给核心 `data-items`（例如带 `reserve` 的 hole 段），要么
> 不给 `rich-data` 并跳过 `expand-struct` / `expand-data`，要么把两者写成
> 同一个数据流，别指望 seed 里的 `data-items` 和 `rich-data` 合并。
| `program-items` | 扁平程序 item | seed / `flatten` |
| `code` | `(code (blocks …) (falls …))` | `lower-code` / seed |
| `layout-spec` | 段 + `place` | seed → `layout` |
| `externs` | 上一份的 `link` 表 | seed → `flatten` / `check` |
| `extern-units` | 上一份的 `unit` | seed → `load-units` |
| `extern-structs` | 上一份的 struct 元数据 | seed → `load-units` / `expand-struct` |
| `extern-struct-provides` | 上一份的 struct provide 表 | seed → `load-units` / `flatten` |
| `extern-label-provides` | 上一份的 label provide 表 | seed → `load-units` / `flatten` |

### 3.2 四个入口

```racket
(run-flow target selector seeds-or-context)
(run-stage target stage-name seeds)
(compile target seeds)                 ; 默认流，返回 build
(flow-value context 'build)            ; 从 context 里取值
```

`selector` 可以是：

```scheme
'expand-data                  ; 单层
'frontend                     ; 层组
'(expand-data flatten)        ; 片段
'default-flow                 ; 全部
```

默认流：

```scheme
'(load-units expand-struct expand-data flatten lower-code validate emit-unit
  layout check bind-labels encode emit-program)
```

层组：

```scheme
'frontend = (load-units expand-struct expand-data flatten lower-code)
'backend  = (validate emit-unit layout check bind-labels encode emit-program)
'all      = default-flow
```

`seeds-or-context` 既可以是 `((名字 . 值) …)`，也可以是上一次 `run-flow` 的
context。片段可以串联：

```racket
(define front (run-flow target 'frontend seeds))
(define back  (run-flow target 'backend front))
```

### 3.3 target

```racket
(require "riscv/riscv-compiler/target.rkt")

target-rv64-base   ; rv64 + 基础整数扩展
target-rv64-all
target-rv32-all

(target 'rv64 '(rv_i rv_m rv_a rv_c rv64_i rv64_m rv64_a))
```

- `xlen`：`'rv32 | 'rv64`
- 端序固定 little
- target 是显式参数，没有全局 `current-target`
- `ptr` 的大小和对齐由 XLEN 决定

### 3.4 从文件接入

核心库不读文件。要文件输入，自己写一层驱动：

```racket
#lang racket
(require "riscv/riscv-compiler/flow/flow.rkt"
         "riscv/riscv-compiler/target.rkt"
         "riscv/riscv-compiler/link-file.rkt")

(define (read-one path)
  (with-input-from-file path (lambda () (read))))

(define (read-all path)
  (with-input-from-file path
    (lambda ()
      (let loop ()
        (define d (read))
        (if (eof-object? d) '() (cons d (loop)))))))

(define seeds
  (list (cons 'program-items (read-one "prog.sexp"))
        (cons 'rich-data     (read-one "data.sexp"))
        (cons 'layout-spec   (read-one "layout.sexp"))))

(define build (compile target-rv64-base seeds))
(write-link-file build "out.link")
```

注意：

- `read` 一次只读一个 datum；多顶层 form 用 `read-all`。
- `link-file.rkt` 只负责 **写**；读 link 文件用调用方的 `read`。
- 外部二进制 blob 没有内建语法，需要先读成字节，再生成 `(bytes …)` 或
  `(b8-array …)`。

---

## 4. 通用 s-expression 约定

```scheme
name   := symbol | string | number
chain  := (name ...)        ; 非空
form   := (head arg ...)    ; 真列表
```

- label、模块、struct 的名字都用 **链**。
- `(label data table)` 表示链 `(data table)`，不是两个 label。
- 规范写法一律写链；裸原子只在少数位置当单节链。
- 入口接受 `(quote …)` / `(begin …)` 外壳，出口一律是 plain list。

地址表达式：

```scheme
expr := integer
      | chain
      | (+ expr expr ...)    ; 至少 2 个操作数
      | (- expr expr ...)    ; 至少 2 个；第一个减后面所有
```

例子：

```scheme
(b64 (d t))
(b64 (+ (d t) 8))
(b64 (- (d end) (d start)))
(b32 (+ (- (d end) (d start)) 4))
```

地址表达式 **不在前端求值**：`layout` 用临时 anchor，`bind-labels` 之后才有
绝对地址，`encode` 最后落字节。

---

## 5. 数据表面语法：rich-data

`rich-data` 是 `expand-data` 的输入，也就是“人写的数据定义”。

### 5.1 总表

```scheme
(label chain ...)          ; 数据 label
(b8 v) (b16 v) (b32 v) (b64 v)

(b8-array  n v ...)
(b16-array n v ...)
(b32-array n v ...)
(b64-array n v ...)

(utf-string  "…")
(utf-stringz "…")

(align n)                  ; 对齐请求
```

`module` 壳也可以出现在 rich-data 里：

```scheme
(module m
  (provide t)
  (require d)
  (label d t)
  (b16 258))
```

`expand-data` 会递归展开 `module` 内的数据，但保留 `module` 壳和
`provide` / `require` 子句；它们的语义属于 `flatten`。

### 5.2 `label`

```scheme
(label main)
(label data table)
```

同一位置多个名字，连续写：

```scheme
(label a f)
(label a g)      ; 同一位置，另一个名字
```

引用时写完整链：

```scheme
(value 8 (main))
(value 8 (data table))
```

### 5.3 定宽整数 `bN`

```scheme
(b8  v)
(b16 v)
(b32 v)
(b64 v)
```

| 形式 | 宽度 | 输出 |
| --- | ---: | --- |
| `(b8 v)` | 1 | `(value 1 v)` |
| `(b16 v)` | 2 | `(value 2 v)` |
| `(b32 v)` | 4 | `(value 4 v)` |
| `(b64 v)` | 8 | `(value 8 v)` |

值域：

```text
v ∈ [-2^(8w-1), 2^(8w))
```

同时接受有符号下界和无符号上界：

```scheme
(b8 255)     ; 合法
(b8 -128)    ; 合法
(b8 256)     ; 错误
(b8 -129)    ; 错误
```

整数按补码取低 `8w` 位。端序不在 `expand-data` 决定；`(value w v)` 只携带
宽度和值，实际落字节在 `encode`（固定 little-endian）。

### 5.4 地址字

`bN` 的值也可以是地址表达式：

```scheme
(b64 (d table))
(b64 (+ (d table) 8))
(b32 (- (d end) (d start)))
```

`expand-data` 只检查形状，不求值：

```scheme
(b64 (d table))          -> (value 8 (d table))
(b64 (+ (d table) 8))    -> (value 8 (+ (d table) 8))
```

### 5.5 字符串

```scheme
(utf-string  "abc")
(utf-stringz "hi")
```

- `utf-string`：按 UTF-8 编码，不加结尾。
- `utf-stringz`：按 UTF-8 编码，末尾补一个 `0` 字节。
- 参数必须恰好是一个字符串。

```scheme
(utf-string "abc")    -> (bytes 97 98 99)
(utf-stringz "hi")    -> (bytes 104 105 0)
(utf-string "")       -> (bytes)
(utf-stringz "")      -> (bytes 0)
```

### 5.6 数组 `bN-array`

```scheme
(b8-array  n v ...)
(b16-array n v ...)
(b32-array n v ...)
(b64-array n v ...)
```

`n` 是 **元素个数**，不是字节数。

规则：

- `n` 必须是非负整数。
- `n = 0`：不允许有初值，输出空字节 `(bytes)`。
- `n > 0`：至少给一个初值。
- 初值个数不能超过 `n`。
- 前 `k` 个位置用 `v1..vk`，剩余位置全部重复最后一个 `vk`。

例子：

```scheme
(b32-array 4 1 2)   ; 1 2 2 2
(b8-array  5 1 2)   ; 1 2 2 2 2
(b16-array 3 258)   ; 258 258 258
(b8-array  0)       ; 空
```

数组初值可以是地址表达式：

```scheme
(b8-array 3 (d table))
(b64-array 2 (f) (+ (g) 8))
```

地址元素不会被压缩成 `fill`；每个元素各产生一条 `(value w expr)`：

```scheme
(b8-array 3 (t))
-> ((value 1 (t)) (value 1 (t)) (value 1 (t)))
```

压缩规则：`expand-data` 只在 **与端序无关** 时把尾部压缩成 `fill`：

- 宽度是 1；或
- 所有被压缩的值都是 `0`。

```scheme
(b8-array 5 0)       -> (fill 5 0)
(b8-array 5 1 2)     -> (value 1 1) (value 1 2) (fill 3 2)
(b32-array 4 0)      -> (fill 16 0)
(b32-array 4 1 2)    -> (value 4 1) (value 4 2) (value 4 2) (value 4 2)
```

为什么 `(b32-array 4 1 2)` 不能直接写成 `bytes`：端序还没定，不能把 32-bit
值提前摊成字节序列。

### 5.7 `align`

```scheme
(align 8)
(align 16)
```

`n` 必须是正整数。`align` 是请求，不是固定字节数：

- `code` / `data` 段里由 `layout` 转成 `(pad n)`；
- `hole` 段里由 `layout` 转成 `(reserve n)`。

与 `pad` 的区别：

- `align`：位置要对齐到 `n`，补多少取决于当前游标；
- `pad`：就插 `n` 字节，与地址无关。

### 5.8 错误案例

```scheme
(b8 256)                 ; 值超出 b8
(b8 -129)                ; 值低于 b8
(b32 1.5)                ; 不是整数
(b32 "x")                ; 不是整数/地址表达式
(utf-string 42)          ; 参数不是字符串
(utf-string "a" "b")     ; 字符串个数不对
(b8-array -1 0)          ; 数组大小非法
(b8-array 3)             ; n > 0 但没有初值
(b8-array 2 1 2 3)       ; 初值多于数组大小
(b8-array 0 1)           ; 0 大小不能有初值
(b64 (+ (d t)))          ; + 至少要两个操作数
(b64 (* (d t) 8))        ; 未知算术头
(reserve 8)              ; rich 层不接受 reserve
(unknown-form 1)         ; 未知数据形式
```

---

## 6. 核心数据 item

`expand-data` 的输出，也可以直接作为 `data-items` seed 输入。

```scheme
(label chain ...)
(value width expr)       ; width = 1 | 2 | 4 | 8
(bytes b ...)            ; 每个 b 是 0..255
(fill n b)               ; b 重复 n 次
(pad n)                  ; 精确补 n 字节
(align n)                ; 对齐请求
(reserve n)              ; 只占位置，不产生文件字节；只允许 hole 段
```

`value` 的值可以是整数或地址表达式：

```scheme
(value 8 (main))
(value 8 (+ (d t) 8))
(value 8 (- (d end) (d start)))
```

整数按宽度检查，端序由 `encode` 决定（little-endian）。

### 6.1 输出词汇

`expand-data` 的输出只会出现这些头：

```scheme
label
bytes
fill
pad
value
align
module
```

不会出现：

```scheme
b8 b16 b32 b64
b8-array b16-array b32-array b64-array
utf-string utf-stringz
```

### 6.2 幂等性

核心形式可以再次喂给 `expand-data`，输出不变：

```scheme
(expand-data '((label d t) (b16 258) (utf-stringz "hi")))
;; => ((label d t) (value 2 258) (bytes 104 105 0))

(expand-data '((label d t) (value 2 258) (bytes 104 105 0)))
;; => ((label d t) (value 2 258) (bytes 104 105 0))
```

`module` 壳会继续递归展开，但不会丢失壳。

### 6.3 `reserve` 的边界

- `reserve` **不是** rich 形式，只属于核心 `data-items`。
- 只能出现在 `kind hole` 的段里。
- `hole` 段只表示“这些地址存在”；`build` 里它的 `bytes` 是空字节串，
  `size` 保留。
- `hole` 段不接受 `bytes` / `fill` / `value` / `pad` / 指令。

---

## 7. struct：具名布局与静态数据

`struct` 是 **前端布局描述**，不是后端 `layout` 阶段。它在 `layout` 之前展开成
确定的 `value` / `align` / `pad` / native load/store。

### 7.1 定义

名字和 label 一样是链：

```scheme
(struct (point)
  (x b32)
  (y b32))

(struct (rect)
  (p point)
  (w b16)
  (h b16))
```

`point` 是 `(point)` 的单元素简写。

Struct 内部可以写字段和布局指令：

```scheme
(struct (aligned)
  (a b8)
  (align 8)     ; 内部对齐
  (b b32)
  (pad 3)       ; 显式空洞
  (c b16))
```

语法：

```scheme
(field-name type)
(align n)       ; n 必须是 2 的正整数次幂
(pad n)         ; n 是非负整数，插入 n 字节空洞
```

字段名必须是 symbol；同一 struct 内不能重名。
`align` / `pad` 是保留字，不能当字段名。

### 7.2 类型

标量：

```scheme
b8 b16 b32 b64
s8 s16 s32 s64
ptr
```

| 类型 | 大小 | 对齐 | load | store |
| --- | ---: | ---: | --- | --- |
| `b8` | 1 | 1 | `lbu` | `sb` |
| `s8` | 1 | 1 | `lb` | `sb` |
| `b16` | 2 | 2 | `lhu` | `sh` |
| `s16` | 2 | 2 | `lh` | `sh` |
| `b32` | 4 | 4 | RV64 `lwu` / RV32 `lw` | `sw` |
| `s32` | 4 | 4 | `lw` | `sw` |
| `b64` / `s64` | 8 | 8 | `ld` | `sd` |
| `ptr` | XLEN/8 | XLEN/8 | RV64 `ld` / RV32 `lw` | RV64 `sd` / RV32 `sw` |

`b64` / `s64` 在 RV32 上可以参与布局和静态数据，但字段访问会报错。

数组：

```scheme
(array n type)
```

- `n` 是非负整数。
- 大小 = `n * sizeof(type)`。
- 对齐 = `alignof(type)`。

嵌套 struct：

```scheme
(struct rect
  (p point)
  (w b16)
  (h b16))
```

### 7.3 布局规则

v1 使用自然对齐：

1. 字段按声明顺序排列。
2. 每个字段向上对齐到自己的 align。
3. `(align n)` 把当前 offset 向上对齐到 `n`；它同时提高 struct 的 align。
4. `(pad n)` 插入 `n` 字节空洞，不改变 align。
5. struct 的 size 向上对齐到最大 align。
6. 空 struct：size = 0，align = 1。
7. 不支持 packed、bitfield、union。

例子：

```scheme
(struct point
  (x b32)
  (y b32))
```

```text
size  = 8
align = 4
x: offset 0, size 4, align 4
y: offset 4, size 4, align 4
```

```scheme
(struct rect
  (p point)
  (w b16)
  (h b16))
```

```text
size  = 12
align = 4
p: offset 0,  size 8, align 4
w: offset 8,  size 2, align 2
h: offset 10, size 2, align 2
```

内部对齐 / 空洞：

```scheme
(struct (aligned)
  (a b8)
  (align 8)
  (b b32)
  (pad 3)
  (c b16))
```

```text
size  = 24
align = 8
a: offset 0,  size 1,  align 1
b: offset 8,  size 4,  align 4
c: offset 16, size 2,  align 2

padding:
  align 8 at offset 1,  size 7
  pad 3   at offset 12, size 3
```

`c` 前面的 1 字节是字段自然对齐产生的；`padding` 只记录显式的 `align` / `pad`。

### 7.4 静态数据 `struct-data`

```scheme
(label d p)
(struct-data point
  (x 1)
  (y 2))
```

展开成：

```scheme
(label d p)
(align 4)
(value 4 1)
(value 4 2)
```

字段值可以是整数或地址表达式：

```scheme
(struct-data point
  (x 1)
  (y (+ (d base) 8)))
```

缺省字段补 0：

```scheme
(struct-data rect
  (w 3))
```

等价于：

```scheme
(struct-data rect
  (p (x 0) (y 0))
  (w 3)
  (h 0))
```

嵌套 struct 初始化写成字段对：

```scheme
(struct-data rect
  (p (x 1) (y 2))
  (w 3)
  (h 4))
```

数组字段初始化可以写成：

```scheme
(a (array 1 2 3))
```

也可以直接写值：

```scheme
(a 1 2 3)
```

数组元素少于 `n` 时，尾部补 0。

数组元素是 struct 时：

```scheme
(struct arr
  (a (array 2 point)))

(struct-data arr
  (a (array ((x 1) (y 2))
            ((x 3) (y 4)))))
```

显式 `(pad n)` 和内部 `(align n)` 产生的空洞，在 data 段里都写 0。

### 7.5 `sizeof` / `offsetof`

两者都是编译期整数，会直接替换成数字：

```scheme
(sizeof point)        ; 8
(offsetof point y)    ; 4
(sizeof rect)         ; 12
(offsetof rect w)     ; 8
```

可以放在普通操作数位置：

```scheme
(li t0 (sizeof rect))
(la-pcrel t1 (+ (d r) (offsetof rect w)))
```

`offsetof` v1 只支持直接字段，不支持 `(offsetof rect p x)` 这种路径。

### 7.6 动态访问

短形式：

```scheme
(struct-load rd base point y)        ; (lwu rd base 4)
(struct-store base point y rs)       ; (sw 4 base rs)
(struct-address dst base rect w)     ; (addi dst base 8)
```

短形式要求字段偏移在：

```text
[-2048, 2047]
```

超出范围会报错，要求使用 far 形式。

far 形式：

```scheme
(struct-load-far rd base rect w tmp)
(struct-store-far base rect w rs tmp)
(struct-address-far dst base rect w tmp)
```

约束：

- `tmp` 不能是 `x0`；
- `struct-load-far` 的 `tmp` 不能等于 `base`；
- `struct-store-far` 的 `tmp` 不能等于 `base` 或 `rs`；
- `struct-address-far` 的 `tmp` 不能等于 `base`。

`struct-load` / `struct-store` 只接受标量字段。数组或嵌套 struct 字段用
`struct-address` 先算地址，再自己决定加载什么。

### 7.7 模块作用域与跨编译单元

Struct 名字按模块解析：

```scheme
(module m
  (struct point (x b32) (y b32))
  (label main)
  (struct-load t0 t1 point x))
```

最终元数据里的名字是完整链 `(m point)`。

跨模块：

```scheme
(module a
  (provide point)
  (struct point (x b32) (y b32)))

(module b
  (require a)
  (struct rect (p point) (w b32)))
```

跨编译单元时，把上一份 build 的 `structs` 和 `struct-provides` 分别作为
`extern-structs` / `extern-struct-provides` 输入：

```scheme
(extern-structs (structs
  (struct-def (name (a point)) (size 8) (align 4) ...)))

(extern-struct-provides
  (struct-provides
    (module (a) (provide (point) (a point)))))
```

`extern-structs` 接受：

- 上一份 `(build …)`；
- `(structs (struct-def …) …)`；
- `(struct-def …)` 列表。

外部定义直接作为已算好的布局使用，不再重算 offset/size/align；相同重复定义会
合并，同一个名字的两份不同定义或本单元与外部同名会报错。

### 7.8 最终导出

`build` 里会多一个 `structs` 字段：

```scheme
(structs
  (struct-def
    (name (point))
    (size 8)
    (align 4)
    (fields
      (field (name x) (type b32) (offset 0) (size 4) (align 4))
      (field (name y) (type b32) (offset 4) (size 4) (align 4)))
    (padding))
  ...)
```

有内部对齐 / 空洞时，`padding` 会记录：

```scheme
(padding
  (align (n 8) (offset 1) (size 7))
  (pad   (n 3) (offset 12) (size 3)))
```

字段类型保留：

- 标量：`b32` / `s16` / `ptr` …
- 数组：`(array 4 b32)`
- 嵌套 struct：`(struct-ref (m point))`

`structs` 按完整名字排序，保证产物稳定。

---

## 8. 段与 layout-spec

代码里没有 `.text` / `.data` / `.section`。段归属单独写在 `layout-spec`：

```scheme
'((origin #x100000)
  (segments
   (segment (name c) (kind code) (start #x100000) (end #x100FFF) (align 16))
   (segment (name d) (kind data) (start #x200000) (end #x200FFF) (align 8))
   (segment (name b) (kind hole) (start #x300000) (size #x2000) (align 4096)))
  (place c (main) (hot) (end))
  (place d (d table))
  (place b (bss) (buf)))
```

### 8.1 `origin`

```scheme
(origin #x100000)
```

- 可写多次，取第一条；
- 缺省为 0；
- 当段缺 `start` 时，`layout` 从这里按 `align` 递增求解。

### 8.2 `segment`

```scheme
(segment (name s)
         (kind code|data|hole)
         (align n)
         [(start a)]
         [(end e) | (size z)])
```

- `name`：段名，symbol/string/number；
- `kind`：`code` / `data` / `hole`；
- `align`：必须给且为正整数；
- `start`：可省略；省略时由 layout 求解；
- `end` / `size`：至少给一个，表示容量约束。

### 8.3 三种段 kind

| kind | 收的 item | `(align n)` 的产物 | 文件字节 |
| --- | --- | --- | --- |
| `code` | `label` / `align` / `pad` / 指令 | `(pad n)`，填 `nop` | 有 |
| `data` | `label` / `align` / `pad` / `bytes` / `fill` / `value` | `(pad n)`，填 0 | 有 |
| `hole` | `label` / `align` / `reserve` | `(reserve n)` | **没有** |

`hole` 段只回答“这些地址存在”；内容由加载器 / 程序 / 硬件决定。
`build` 里它的 `bytes` 是 `#""`，`size` 照旧。

### 8.4 `place`

```scheme
(place c (main) (hot) (end))
(place d (d table))
(place b (bss) (buf))
```

- 按 **精确链** 匹配块头或数据游程的 label（数据游程的任一 label 都可匹配）；
- 一个 `place` 链不能命中多个段；
- 一个数据 run 只进入一个段；没有 label 的 run 报 `unlabeled-run`；
- 代码块在段内的顺序保持 `code` 里的顺序；
- `code` 的 `falls` 表示物理顺序必须紧挨着，断了报 `broken-fallthrough`。

---

## 9. 名字、模块、外部符号

### 9.1 `module` / `provide` / `require`

```scheme
(module m
  (provide f)
  (provide (rename-out ((f fn))))
  (provide *)

  (require data)
  (require (prefix-in d: data))
  (require (rename-in data ((table tbl))))

  (label f)
  ...)
```

配对顺序：

```scheme
(rename-out (本地链 外部链) ...)
(rename-in  外部链 (外部链 本地链) ...)
```

规则：

- 默认私有；没有 `provide` 的 label 模块外引用不到；
- label 在声明它的模块及子模块可见，内层遮蔽外层；
- `require` 绑定在本模块及子模块可见；
- 循环 `require` 允许；这里只是名字解析；
- 同名冲突报错；
- `provide` 可以 re-export 通过 `require` 进来的名字；
- flatten 之后所有 label 和引用都是完整链，后续层看不到模块；
- struct 和 label 共用模块子句，但属于独立名字空间；
- `provide *` 同时导出本模块直接声明的 label 和 struct。

> **不要**把同一个 `module` 同时放进 `program-items` 和 `rich-data`。
> 模块声明只应有一处；数据和代码需要分开时，用两个模块加 `require`。

### 9.2 外部符号 `externs`

```scheme
(link (base B)
      (symbol 链 地址)
      (symbol 链 #f))
```

- 地址已知的参与距离判断，可做短跳；
- 地址为 `#f` 表示未链接，`check` 报 `unlinked-external`；
- 可以给多份 `(link …)`，也可以只给一份；
- `base` 只解析、不参与距离算术（距离用绝对地址相减）。

输入示例：

```scheme
(externs
  (link (base #x80000000)
        (symbol (lib f) #x80001000)
        (symbol (lib g) #f)))
```

### 9.3 link 文件

```racket
(require "riscv/riscv-compiler/link-file.rkt")

(link-file build)          ; build -> (link (base B) (symbol 链 地址) …)
(link-file->string build)  ; 一行 s-expression 字符串
(write-link-file build path)
```

文件内容：

```scheme
(link (base B) (symbol 链 地址) …)
```

只含 `provides` 里的名字，按地址升序；写出来的文件可以直接当另一份编译的
`externs` 输入。

**读** link 文件由调用方完成：

```racket
(define ext (with-input-from-file "out.link" read))
(list (cons 'externs ext) …)
```

---

## 10. 产物读取

### 10.1 measured-layout

```scheme
((phase measured)
 (origin 镜像基址)
 (externs ...)
 (segments
   (segment (name ...) (kind ...) (start ...) (end ...) (align ...)
            (items (offset k item) ...)
            (size n))
   ...)
 (anchors (anchor 链 段名 偏移) ...)
 (problems ...))
```

只有位置，没有绝对地址。

### 10.2 bound-layout

```scheme
((phase bound)
 (origin 镜像基址)
 (segments ...)
 (anchors ...)
 (symbols (symbol 链 段名 偏移 绝对地址) ...)
 (link (base B) (symbol 链 地址) ...)
 (provides 链 ...)
 (problems ...))
```

绝对地址 = 段 `start` + 段内偏移。

### 10.3 build

```scheme
(build
  (link (base B) (symbol 链 地址) ...)
  (provides 链 ...)
  (structs (struct-def ...) ...)
  (label-provides ...)
  (struct-provides ...)
  (unit ...)
  (segment (name ...) (kind ...) (start ...) (size ...) (bytes #vu8...))
  ...)
```

- `link` / `provides` / `segment` 是最终镜像；
- `label-provides` / `struct-provides` / `structs` / `unit` 是接口元数据；
- `hole` 段 `bytes` 为空。

取段字节：

```racket
(define (build-segment build name)
  (findf (lambda (x)
           (and (eq? (car x) 'segment)
                (eq? (cadr (assoc 'name (cdr x))) name)))
         (cdr build)))

(define seg (build-segment build 'd))
(define bytes (cadr (assoc 'bytes (cdr seg))))
```

### 10.4 program

```scheme
(program
  (internal
    (modules (module main (base B) ...))
    (rich-data ...)
    (functions (function (链 ...) (body item ...)) ...)
    (offsets (offset 链 相对偏移) ...))
  (external
    (modules ...)
    (rich-data ...)
    (functions ...)
    (offsets ...)))
```

绝对地址 = 项目根 module 的 `base` + `offsets` 里的偏移。

---

## 11. 错误与 problems

`layout` / `check` / `bind-labels` 只把失败写进 `problems`，不抛异常；
`encode` 遇到非空 `problems` 会拒绝出产物。

常见 problem：

```text
ambiguous-placement
bad-scratch
broken-fallthrough
code-data-mixed
data-code-mixed
external-conflict
hole-materialized-item
la-too-far
misaligned-external
misaligned-target
out-of-range
provide-unknown
reserve-outside-hole
segment-bad-range
segment-misaligned
segment-name-duplicated
segment-overflow
segment-overlap
undefined-target
unknown-segment
unlabeled-run
unlinked-external
unmatched-place
unplaced
unplaced-block
value-out-of-range
zero-scratch
```

数据相关最常见：

| problem | 原因 |
| --- | --- |
| `unplaced` | 数据 label 没有被任何 `place` 命中 |
| `unlabeled-run` | data item 之前没有 label，无法定位 |
| `ambiguous-placement` | 一个 place 链命中多个段 |
| `unknown-segment` | `place` 指向不存在的段 |
| `segment-overflow` | 数据超过 `(end …)` / `(size …)` 容量 |
| `segment-overlap` | 段区间重叠 |
| `segment-misaligned` | 段起点不满足自己的 `align` |
| `segment-bad-range` | `end < start` |
| `reserve-outside-hole` | `reserve` 出现在 code/data 段 |
| `hole-materialized-item` | hole 段里出现 `bytes` / `fill` / `value` / `pad` / 指令 |
| `value-out-of-range` | 解析后的 `(value w …)` 放不进宽度 |

`undefined label` / `unlinked-external` 通常意味着：引用了不存在的 label，
或者引用了外部符号但没有在 `externs` 里给出地址。

---

## 12. 尺寸、值域、对齐速查

### 12.1 数据 item 尺寸

| form | 尺寸 |
| --- | ---: |
| `(label …)` | 0 |
| `(align n)` | 由游标决定 |
| `(pad n)` | `n` |
| `(bytes b …)` | 元素个数 |
| `(fill n b)` | `n` |
| `(value w v)` | `w`（1/2/4/8） |
| `(reserve n)` | `n`（只占位置，hole） |

### 12.2 `bN` 值域

| 形式 | 宽度 | 合法值 |
| --- | ---: | --- |
| `b8` | 1 | `[-128, 255]` |
| `b16` | 2 | `[-32768, 65535]` |
| `b32` | 4 | `[-2^31, 2^32-1]` |
| `b64` | 8 | `[-2^63, 2^64-1]` |

### 12.3 struct 标量

| 类型 | 大小 | 对齐 |
| --- | ---: | ---: |
| `b8` / `s8` | 1 | 1 |
| `b16` / `s16` | 2 | 2 |
| `b32` / `s32` | 4 | 4 |
| `b64` / `s64` | 8 | 8 |
| `ptr` | XLEN/8 | XLEN/8 |

### 12.4 struct 访问范围

| 形式 | 范围 |
| --- | --- |
| `struct-load` / `struct-store` / `struct-address` | `[-2048, 2047]` |
| `*-far` | 由 `li` + `add` 决定，无 12 位偏移限制 |

---

## 13. 限制与不支持项

不支持：

- GAS 文本汇编；
- 源文件读取 / CLI（核心是库）；
- 外部二进制文件内嵌（`incbin`）；
- ELF / 重定位 / 链接器格式；
- 自动短/远形式选择、自动 relaxation / linker veneer；
- 自动 scratch 选择、ABI 默认寄存器；
- FPR / 向量寄存器 / 舍入模式表面语法；
- bitfield / union / packed / 显式字段偏移；
- 动态数组下标；
- 多层 `offsetof` 路径；
- 自动把超范围 struct 访问变成 far 形式；
- 自动给裸 `b64` / `b32` 数据加自然对齐。

设计原则：

> 前端显式选择形式，后端只检查、布局、绑定和编码。
> 尺寸在进入 `layout` 前固定；`layout` 之后不允许改 item 尺寸。

---

## 14. 完整示例

### 14.1 代码 + struct + 字符串

```racket
#lang racket
(require "riscv/riscv-compiler/flow/flow.rkt"
         "riscv/riscv-compiler/target.rkt"
         "riscv/riscv-compiler/link-file.rkt")

(define target target-rv64-base)

(define program-items
  '((label main)
    (la-pcrel t0 (table))
    (ld t1 t0 0)
    (add a0 a0 t1)
    (jalr x0 ra 0)))

(define rich-data
  '((struct (point)
      (x b32)
      (y b32))
    (label table)
    (struct-data point (x 1) (y 2))
    (utf-stringz "ok")))

(define layout-spec
  '((origin #x100000)
    (segments
     (segment (name c) (kind code) (start #x100000) (end #x100FFF) (align 16))
     (segment (name d) (kind data) (start #x200000) (end #x200FFF) (align 8)))
    (place c (main))
    (place d (table))))

(define ctx
  (run-flow target default-flow
            (list (cons 'program-items program-items)
                  (cons 'rich-data rich-data)
                  (cons 'layout-spec layout-spec))))

(define build (flow-value ctx 'build))

;; 代码段与数据段
(for ([s (in-list (cdr build))] #:when (eq? (car s) 'segment))
  (printf "~s\n" s))

;; 给下一份编译单元的 link 文件
(write-link-file build "out.link")
```

本机输出：

```scheme
(segment (name c) (kind code) (start 1048576) (size 20)
         (bytes #"\227\2\20\0\223\202\2\0\3\263\2\0003\5e\0g\200\0\0"))
(segment (name d) (kind data) (start 2097152) (size 11)
         (bytes #"\1\0\0\0\2\0\0\0ok\0"))
```

### 14.2 核心数据 + hole 段（含 `reserve`）

`reserve` 不是 rich 形式，所以这个例子直接给 `data-items`，并跳过
`expand-struct` / `expand-data` 两层：

```racket
#lang racket
(require "riscv/riscv-compiler/flow/flow.rkt"
         "riscv/riscv-compiler/target.rkt")

(define target target-rv64-base)

(define data-items
  '((label d table)
    (value 8 #x1122334455667788)
    (bytes 100 97 116 97 0)      ; "data\0"
    (label b bss)
    (reserve 4096)))

(define layout-spec
  '((origin #x80000000)
    (segments
     (segment (name d) (kind data) (start #x80001000) (end #x80001FFF) (align 8))
     (segment (name b) (kind hole) (start #x80002000) (size #x2000) (align 4096)))
    (place d (d table))
    (place b (b bss))))

;; 跳过 expand-struct / expand-data：reserve 只接受核心 data item
(define sel
  '(flatten lower-code validate emit-unit layout check bind-labels encode emit-program))

(define ctx
  (run-flow target sel
            (list (cons 'program-items '())
                  (cons 'data-items data-items)
                  (cons 'layout-spec layout-spec))))

(define build (flow-value ctx 'build))
```

本机输出：

```scheme
(segment (name d) (kind data) (start 2147487744) (size 13)
         (bytes #"\210wfUD3\"\21data\0"))
(segment (name b) (kind hole) (start 2147491840) (size 4096) (bytes #""))
```

注意：

- `reserve` 只能放在 `hole` 段；
- 纯 `data-items` 输入要跳过 `expand-struct` / `expand-data`，否则默认流会因为
  缺 `rich-data` 而报错；
- `hole` 段的 `bytes` 是空字节串，`size` 保留；
- 如果数据放在 `module` 里，`place` 要写完整链，例如 `(place d (data table))`。

---

## 15. 文件索引

| 文件 | 内容 |
| --- | --- |
| `riscv/riscv-compiler/USAGE.md` | 总使用手册：API、流水线、代码/数据/struct、产物、problems |
| `riscv/riscv-compiler/RICH-DATA.md` | rich-data 完整语法与展开规则 |
| `riscv/riscv-compiler/STRUCT.md` | struct 布局、静态数据、字段访问、跨单元 |
| `riscv/riscv-compiler/DATA.md` | 每层数据形状、解析入口、重复逻辑清单 |
| `riscv/riscv-compiler/SYNTAX.md` | 总表面语法（代码 + 数据摘要） |
| `riscv/riscv-compiler/IR.md` | 层间 IR 类型速查 |
| `riscv/riscv-compiler/CONSTRAINTS.md` | 尺寸、形式选择、layout 前后规则 |
| `riscv/riscv-compiler/flow/DESIGN.md` | stage 表、硬边界、problems |
| `riscv/riscv-compiler/layout/DESIGN.md` | 段、place、对齐、anchor |
| `riscv/riscv-compiler/expand-data/DESIGN.md` | rich 数据展开细节 |
| `riscv/riscv-compiler/struct/DESIGN.md` | struct 展开细节 |
| `riscv/riscv-compiler/link-file.rkt` | link 文件写出 |
| `riscv/riscv-compiler/externs.rkt` | 外部 link 表解析 |

可执行示例：

```text
riscv/riscv-compiler-test/expand-data-test.rkt
riscv/riscv-compiler-test/struct-test.rkt
riscv/riscv-compiler-test/layout-test.rkt
riscv/riscv-compiler-test/integration-test.rkt
riscv/riscv-compiler-test/link-file-test.rkt
riscv/riscv-compiler-test/flow-test.rkt
```

维护规则：

1. 新增数据形式，先改 `expand-data/expand.rkt` 或 `struct/struct.rkt`；
2. 同步改本文与 `RICH-DATA.md` / `STRUCT.md`；
3. 补 `riscv-compiler-test/` 里的测试；
4. 如果新增的是核心 item，还要确认 `layout` / `encode` 的尺寸契约与产物形状。

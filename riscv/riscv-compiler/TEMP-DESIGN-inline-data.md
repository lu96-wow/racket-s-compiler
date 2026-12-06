# TEMP DESIGN：code 内嵌数据（`inline-data`）

> 临时设计文档，给另一个实现者用。
>
> 目标仓库：`racket-s-compiler/riscv/riscv-compiler`
>
> 状态：已实现（保留作实现记录）。正式语法/用法见 [`SYNTAX.md`](SYNTAX.md)
> 与 [`USAGE.md`](USAGE.md) 的 `inline-data` 一节。
>
> **重要：`riscv-compiler` 是 ABI 中立的汇编器。本文不引入 RPH、`%ret`、frame、
> `values_error`、多值返回协议等任何 Scheme ABI 概念。**

---

## 1. 目标

让 `riscv-compiler` 的 **code 段**可以包含受控的静态数据/地址：

```scheme
(inline-data
  (value 8 (some-label))
  (value 8 0)
  (bytes 1 2 3)
  (fill 16 0))
```

要求：

1. code 段可以内嵌静态数据；
2. 数据可以包含可重定位地址表达式；
3. 数据不可执行，控制流不能 fallthrough 进入；
4. 数据大小在 layout 阶段静态确定；
5. layout/check/bind-labels/encode 全链路支持；
6. 不给后端引入任何 ABI 语义。

最终下游会用它表达 Scheme RPH：

```scheme
;; 这是下游 scheme 后端的事，不是 riscv-compiler 的事：
(align 8)
(inline-data
  (value 8 (scheme/runtime-v3 values_error))
  (value 8 0))
(label ret)
```

`riscv-compiler` 只知道“code 里有一段值/地址”，不知道它是 return-point header。

---

## 2. 非目标

明确不做：

- 不增加 `(rph ...)` form；
- 不增加 `ret` 伪指令；
- 不认识 `%ret`、`%ac`、`%sap`、frame、Scheme 多值；
- 不允许 inline-data 内出现 label；
- 不允许控制转移直接跳进 inline-data；
- 不允许 inline-data 出现在 data/hole 段；
- 不做代码搬移后的 relocation 表（沿用当前“code 静态”的假设）；
- 不改变现有 data segment 的语法/行为；
- 不改变现有 call/branch/jump 语法。

如果实现时发现需要上述任何一项，说明设计跑偏了。

---

## 3. 表面语法

### 3.1 新 form

```scheme
(inline-data data-item ...)
```

`data-item` 只允许：

```scheme
(value WIDTH EXPR)
(bytes B ...)
(fill N B)
```

其中：

- `WIDTH` 是 1/2/4/8 等现有 `value` 支持的宽度；
- `EXPR` 是整数或现有地址表达式：
  ```scheme
  integer
  chain
  (+ expr ...)
  (- expr ...)
  ```
- `(bytes B ...)` 的 `B` 是 0..255 整数；
- `(fill N B)` 是 N 个字节 B。

不允许：

```scheme
(label ...)   ; inline 内不能定义 label
(align ...)   ; 对齐放在 inline 外面
(pad ...)     ; 同上
(reserve ...) ; 不占文件字节的洞，不能出现在 code inline
```

对齐写法：

```scheme
(align 8)
(inline-data
  (value 8 (data table))
  (value 8 0))
```

### 3.2 示例

```scheme
(align 8)
(inline-data
  (value 8 (d table))
  (value 8 0))
(label c after-table)
```

含义：

```text
after-table - 16 开始是 16 字节数据
after-table 是下一条代码/数据的地址
after-table 这个 label 是后续 block 的 head
```

---

## 4. 语义 / 不变量

### 4.1 code-only

`inline-data` 只能出现在 `kind = code` 的段。

在 data 段里应该继续直接写：

```scheme
(value 8 ...)
(bytes ...)
(fill ...)
```

不要用 `inline-data` 包 data 段。

### 4.2 静态大小

`inline-data` 的尺寸 = 内部所有 item 尺寸之和：

```text
value WIDTH -> WIDTH
bytes B ... -> (length B...)
fill N B    -> N
```

没有内部 `align`，所以尺寸完全由 form 决定。

### 4.3 不可执行 / fallthrough barrier

`inline-data` 是 **block terminator**：

```text
ends-block? inline-data  => #t
falls-through? inline-data => #f
```

执行不能顺序落入 inline-data。

正确形态：

```scheme
(jalr x0 ra 0)       ; 或 j / ret / 其它 ends-block? item
(align 8)
(inline-data ...)
(label after)
```

错误形态：

```scheme
(addi a0 a0 1)       ; 会 fallthrough
(inline-data ...)
```

### 4.4 block 形状约束

含 `inline-data` 的 block 必须满足：

1. block 没有 label head：

   ```scheme
   (block () ...)   ; block-head = '()
   ```

2. block items 形状只能是：

   ```text
   (align ...) / (pad ...) 零个或多个
   然后 (inline-data ...) 一个或多个
   ```

3. `inline-data` 之后不能再有 align/pad/指令，直到下一个 block；
4. 它的前一个 block 必须存在，且前一个 block 的最后一个 item 是
   `ends-block?` 的 item（保证不会 fallthrough 进来）；
5. 它不能是整个 code 的第一个 block（没有前序 anchor 时会被
   `place-blocks` 报 `unplaced-block`）。

重要：**不需要在 `blockify` 里做“合并到前一个 block”的复杂逻辑。**

当前 `blockify` 在 `ends-block?` 后 flush：

```text
block 1: (<head>) ... jalr        ; flush
block 2: () align inline-data     ; 无 head，ends-block 后 flush
block 3: (label after) ...
```

这正是我们要的形状：

- block 2 无 head，`place-blocks` 会把它归到当前已放置的段；
- block 3 的 label 因为 `cur-insns` 为空，自动成为新 block 的 head；
- 所以 `place` 可以命中 `after`，不会出现 `unmatched-place`。

只需要在 `code/validate.rkt` 里检查 block 2 的形状，不需要改 blockify
的 flush/merge 逻辑。

### 4.5 label / place

- `inline-data` 不是 label，不进入 `place`；
- `inline-data` 后面紧跟的 label 是新的 block head，可以 `place`；
- 不允许控制转移目标指向 inline-data 内部（因为 inline 内没有 label，且
  含 inline 的 block 没有 head）。

### 4.6 地址表达式 / relocation

`value` 的 payload 走现有地址表达式规则：

```scheme
(value 8 (d table))
(value 8 (+ (d table) 8))
(value 8 (- (d end) (d start)))
```

要求：

- flatten 只重写地址表达式里的链；
- bytes/fill 的数字不能被当成 label；
- check 检查链是否存在；
- bind-labels 计算最终地址并检查宽度；
- encode 按 target 端序写 little-endian。

`inline-data` 内部不产生 symbol/anchor。

---

## 5. 推荐命名

正式名字用：

```text
inline-data
```

原因：

- `inline` 单独太泛，容易和函数 inline / inline asm 混淆；
- `inline-data` 明确表示“嵌入 code 的数据”；
- 它是 ABI 中立的布局概念；
- `rph` 属于下游 Scheme ABI，不属于这里。

内部命名建议：

```text
inline-data-form?
inline-data-items
inline-data-size
'inline-data      ; item-kind
```

---

## 6. 实现位置 / 函数级修改

### 6.1 `sexp.rkt`

如果 `form?` / `name?` / `path?` 的公共形状在这里，增加：

```scheme
(define (inline-data-form? x)
  (and (form? x) (eq? (car x) 'inline-data)))

(define (inline-data-items x)
  (cdr x))
```

不要在这里求值地址，只做形状。

### 6.2 `layout/forms.rkt`

在 item 分类和尺寸里加入：

```scheme
[(inline-data-form? x) 'inline-data]   ; item-kind
```

`item-kind-allowed-in?`：

```scheme
code: marker / align / pad / code / inline-data
data: marker / align / pad / materialized
hole: marker / align / space
```

`item-size`：

```scheme
[(inline-data-form? x)
 (for/sum ([it (in-list (inline-data-items x))])
   (data-item-size it))]
```

`data-item-size` 只接受 `value` / `bytes` / `fill`，其他形状报错。

注意：`inline-data` 的尺寸不能依赖当前地址，所以内部不能有 `align`。

### 6.3 `code/insn.rkt` / `frontend/blockify.rkt`

在分类里：

```scheme
(define (inline-data-form? x) ...)

;; falls-through?
[(inline-data-form? x) #f]

;; ends-block?
(or ... (inline-data-form? x))
```

`blockify` 保持现有 flush 逻辑即可。关键是 `inline-data` 会触发 flush。

如果 `blockify` 目前不 require `layout/forms.rkt`，不要在 `code/insn.rkt`
里 require 它造成循环依赖。可以在 `sexp.rkt` 放一个最小 shape 判断，或者
在 `code/insn.rkt` 里局部定义同样的形状判断（形状只有一个：`(inline-data ...)`）。

### 6.4 `code/validate.rkt`

在 `validate-code` 里增加 block 形状检查：

```scheme
(define (validate-inline-blocks! c)
  (define blocks (code-blocks c))
  (for ([b (in-list blocks)] [i (in-naturals)])
    (define items (block-items b))
    (define inline? (ormap inline-data-form? items))
    (when inline?
      ;; 1. 无 head
      (unless (null? (block-head b))
        (error 'validate "inline-data block 不能有 label head: ~e" (block-head b)))
      ;; 2. 形状: (align|pad)* (inline-data)+
      (unless (valid-inline-block-shape? items)
        (error 'validate "inline-data block 只能包含 align/pad + inline-data: ~e" items))
      ;; 3. 不能在第一个 block
      (when (zero? i)
        (error 'validate "inline-data 不能是第一个 block"))
      ;; 4. 前一个 block 必须以 ends-block? 结束
      (define prev (list-ref blocks (sub1 i)))
      (define last (and (pair? (block-items prev))
                        (last (block-items prev))))
      (unless (and last (ends-block? last))
        (error 'validate "inline-data 前一个 block 会 fallthrough: ~e" prev)))))
```

`valid-inline-block-shape?` 的规则：

```text
允许:
  ()
  ((align n) ...)
  ((pad n) ...)
  ((inline-data ...) ...)
  ((align|pad n) ... (inline-data ...) ...)

不允许:
  inline 之后出现 align/pad/指令
  inline 之前出现指令
```

注意：`pad` 可能来自前端显式写，`align` 来自 layout 之前的输入；两者都允许。

`check-transfer-arity!` 对 `inline-data` 不处理。

### 6.5 `flatten/flatten.rkt`

这是必须改的地方。当前 `rewrite-operands` 会把 `(bytes 1 2 3)` 的
`(1 2 3)` 当成链去 resolve，必须修。

增加 data-item-aware 重写：

```scheme
(define (rewrite-data-item x scope st)
  (cond
    [(and (form? x) (eq? (car x) 'value))
     (define w (cadr x))
     (define v (caddr x))
     (list 'value w
           (if (exact-integer? v)
               v
               (rewrite-operand st scope v)))]
    [(and (form? x) (memq (car x) '(bytes fill)))
     x]
    [else (error 'flatten "bad inline data item: ~e" x)]))

(define (rewrite-inline-data x scope st)
  (cons 'inline-data
        (for/list ([it (in-list (cdr x))])
          (rewrite-data-item it scope st))))
```

然后在 `rewrite-operands` 里优先匹配 `inline-data`：

```scheme
(cond
  [(and (form? item) (eq? (car item) 'inline-data))
   (rewrite-inline-data item scope st)]
  [else ...现有逻辑...])
```

不要递归重写 `bytes` / `fill` 的数字。

### 6.6 `layout/layout.rkt`

`measure` 已经按 `item-kind` / `item-size` 工作。加入 `inline-data` 后：

- `inline-data` 会被当成 code item 度量；
- `align` 在 code 段变成 `(pad k)`，encode 用 nop 填充；
- `inline-data` 内部不会再产生 `align`；
- `place-blocks` 对无 head 的 inline block 会沿用当前段，不需要改；
- 如果 inline block 是第一个 block，`place-blocks` 会报 `unplaced-block`，
  这是期望行为。

需要确认 `measure` 对无 head block 的处理：当前按源顺序遍历 blocks，
`emit!` 只依赖 items，不依赖 head，所以应该不需要改逻辑。

### 6.7 `check/check.rkt`

增加 inline-data 内部地址表达式的检查：

```scheme
(define (check-inline-data s positions unlinked problem!)
  (define it (site-item s))
  (when (inline-data-form? it)
    (for ([x (in-list (inline-data-items it))])
      (when (value-form? x)
        (define v (value-payload x))
        (when (not (exact-integer? v))
          (check-chains s v positions unlinked problem!))))))
```

在 `check-layout` 的每个 site 调用它。

控制转移检查不需要针对性修改：inline 内没有 label，且 inline block 没有
head，控制目标不可能落进去。

### 6.8 `bind-labels/bind.rkt`

`check-value-widths` 目前只看顶层 `value-form?`。增加 inline 遍历：

```scheme
(define (check-inline-value-widths it symbols problem!)
  (when (inline-data-form? it)
    (for ([x (in-list (inline-data-items it))])
      (when (value-form? x)
        ;; 复用现有 width 检查逻辑
        ...))))
```

- inline 内的 value 和 data 段的 value 使用同一个 `eval-symbol-address`；
- inline 不产生 symbol/anchor；
- 不改变 label 表。

### 6.9 `encode/encode.rkt`

在 `encode-materialized-segment` 的 item 循环里增加：

```scheme
[(inline-data-form? it)
 (for ([x (in-list (inline-data-items it))])
   (cond
     [(value-form? x)
      (emit! (value->bytes (value-width x) (value-payload x) symbols))]
     [(bytes-form? x) (emit! (cdr x))]
     [(fill-form? x)  (emit! (make-list (cadr x) (caddr x)))]
     [else (error 'encode "bad inline data item: ~e" x)]))]
```

注意：`inline-data` 是 code item，但 encode 时按 data item 写字节，不交给
`encode-code`。

`check-offset!` 和 segment size 检查继续生效。

### 6.10 `program.rkt` / `emit-program`

最终选择：没有 label head 的 code block 作为匿名块保留在 `functions`：

```scheme
(function () (body (align 8) (inline-data ...)))
```

- 不产生 label 元数据，因此不进 `declarations`，也没有对应 offset；
- 但不再丢弃这个 block，body 原样保留，避免 code 段 item 顺序丢失；
- 这比“把 inline-data 塞进前一个函数 body”更符合“它是独立 block”的事实。

如果 program 层只接收 code items，`inline-data` 已经在 code 内，应该透明。

### 6.11 文档

更新：

- `SYNTAX.md`：新增 `inline-data` 语法；
- `USAGE.md`：使用示例、block 约束；
- `DATA.md` / `RICH-DATA.md`：说明 inline-data 是 core item，不是 rich data；
- `IR.md`：item-kind 增加 `inline-data`；
- `CONSTRAINTS.md`：fallthrough/place 约束；
- `ARCHITECTURE.md`：code segment 允许受控 inline data。

文档中不要出现 RPH/ABI 解释，最多写“下游可以拿它表达 link-time header”。

---

## 7. 关键负例

实现必须拒绝：

```scheme
;; 1. inline 在 data 段
(data-items ((inline-data (value 8 1))))

;; 2. inline 内有 label
(inline-data (label x) (value 8 1))

;; 3. inline 内有 align
(inline-data (align 8) (value 8 1))

;; 4. inline 前一条会 fallthrough
(label c main)
(addi a0 a0 1)
(inline-data (value 8 1))
(label c after)

;; 5. inline block 有 head
(label c main)
(align 8)
(inline-data (value 8 1))
(label c after)

;; 6. inline 是第一个 block
(inline-data (value 8 1))
(label c after)

;; 7. 控制转移指向 inline 内部
(j (c inside-data))       ; inside-data 不存在，应 undefined
(inline-data (value 8 1))
```

第 7 条实际上由“inline 内不能定义 label + 控制目标必须存在”自然挡住。

---

## 8. 正例 / 验收测试

### 8.1 基本编码

```scheme
code:
  (label c main)
  (jal x0 (c after))          ; 跳过 inline
  (align 8)
  (inline-data
    (value 8 (d table))
    (value 8 0))
  (label c after)
  (jalr x0 ra 0)

data:
  (label d table)
  (value 8 1)

layout:
  (place c main after)
  (place d table)
```

期望：

- layout problems 为空；
- `after` 是 block head，可以 `place`；
- `after` 的地址等于 inline 起点 + 16；
- `after - 16` 的 8 字节等于 `(d table)` 的最终地址；
- `after - 8` 的 8 字节等于 0；
- 没有 `unmatched-place` / `unplaced-block` / `unlabeled-run`。

### 8.2 下游 RPH 形态

```scheme
(align 8)
(inline-data
  (value 8 (scheme/runtime-v3 values_error))
  (value 8 0))
(label ret)
```

应能 place `ret`，并编码出 16B。

### 8.3 负例测试

为第 7 节每条负例加 `check-error`。

### 8.4 既有测试

`riscv-compiler/test/compiler-test.rkt`、`riscv-compiler-test/*` 全部继续通过。

---

## 9. 实现顺序

建议按下面顺序，方便定位问题：

1. `sexp.rkt` / `layout/forms.rkt`：形状、kind、size；
2. `code/insn.rkt` / `frontend/blockify.rkt`：barrier；
3. `code/validate.rkt`：block 不变量；
4. `layout/layout.rkt`：度量/place 跑通；
5. `flatten/flatten.rkt`：修 bytes/fill + inline value；
6. `check/check.rkt` / `bind-labels/bind.rkt`：地址与宽度；
7. `encode/encode.rkt`：最终字节；
8. 测试 + 文档；
9. 下游 scheme-asm 再把 `pad 12 + j ret + patch` 换成
   `inline-data(value 8 mv, value 8 flags)`，并删除 patch 逻辑。

每一步都跑：

```bash
cd riscv-compiler
racket test/compiler-test.rkt
```

以及受影响的 `riscv-compiler-test` 文件。

---

## 10. 完成标准

- `inline-data` 在 code 段可用；
- 可包含 `value` / `bytes` / `fill`；
- `value` 可引用 label/地址表达式；
- 控制流不能 fallthrough 进入；
- inline 后的 label 可 place；
- inline 不能在 data/hole；
- inline 内不能有 label/align/reserve；
- flatten 不再把 bytes/fill 数字当 label；
- layout/check/bind/encode 全链路通过；
- 现有测试全部通过；
- 文档更新；
- `riscv-compiler` 中**没有** `rph`、`ret`、`%ret`、frame、`values_error` 等 ABI 词。

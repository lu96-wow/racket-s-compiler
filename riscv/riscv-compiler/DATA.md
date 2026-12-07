# 数据形状与解析入口

> 这份表回答两件事：每一层吃什么、吐什么；同一种 s-exp 形状只由谁解析。

## 1. 通用层

| 文件 | 负责 | 不负责 |
| --- | --- | --- |
| `sexp.rkt` | `form?` / `name?` / `path?` / `normalize-path`；数据 item（含 `inline-data` 外壳）；地址表达式 | label、指令 |
| `meta.rkt` | 带标签元数据的读取：`(tag (key value) …)` 的 `tagged-form?` / `tag-ref` / `tag-ref*` / `tag-values` / `row-ref*` / `row-values*` | 某个具体元数据的语义 |
| `target.rkt` | XLEN、扩展、端序、整数 → 字节 | 名字解析 |

## 2. stage 输入 / 输出

| stage | 输入（在途值） | 输出（在途值） |
| --- | --- | --- |
| `expand-data` | `rich-data` | `data-items` |
| `flatten` | `program-items` `data-items` | `program-items` `data-items` `names` |
| `lower-code` | 可选 `program-items` / `code` | `code` |
| `validate` | `code` | `code` |
| `emit-unit` | `code` `data-items` | `unit` |
| `layout` | `code` `data-items` `layout-spec`；可选 `externs` | `measured-layout` |
| `check` | `measured-layout` | `measured-layout`（追加 problems） |
| `bind-labels` | `measured-layout` | `bound-layout` |
| `encode` | `bound-layout`；可选 `unit` | `build`（布局镜像） |
| `emit-program` | `build` `code` `data-items`；可选 `unit` `extern-units` `externs` | `program`（最终 s-exp） |

`inline-data` 是 code item，不是 `data-items` 里的数据：它在 `program-items`
（code）里出现，内部只包 `value` / `bytes` / `fill`，由 `layout` 度量、`check`
检查地址、`bind-labels` 检查宽度、`encode` 落字节。

## 3. 名字 / 可见性

### 3.1 label

```scheme
(label 链 …)                    ; 一个位置可以有多个名字
```

- 身份：完整链，例如 `(a f)`。
- 可见性：所有 label 都导出。
- 类型：`function` / `data` / `unknown`。

## 4. unit：布局前接口

```scheme
(unit
  (format 1)
  (target rv64)
  (declarations
    (label (a f) function)))
```

不包含：

- 绝对地址
- `offset` / `size`
- segment 字节

`unit.rkt` 的输入是已经 flatten 的程序 / 数据和 `code`；它只收集 label 声明，不重新做布局。

## 5. 布局与镜像

### 5.1 layout-spec

```scheme
((origin #x80000000)
 (segments (segment (name c) (kind code) (start #x80001000) (end #x80002000) (align 4)))
 (place c (a f) (a g)))
```

- `layout/layout.rkt` 解析。

### 5.2 measured / bound

```scheme
((phase measured)
 (segments …)
 (anchors (anchor 链 段名 偏移) …)
 (problems …))

((phase bound)
 (segments …)
 (anchors …)
 (symbols (symbol 链 段名 偏移 地址) …)
 (link (base B) (symbol 链 地址) …)
 (provides 链 …)
 (problems …))
```

- `layout` / `check` / `bind-labels` 各自读取自己需要的部分。
- segment 字段统一通过 `meta.rkt` 的 `tag-ref` / `tag-ref*` 读取。

## 5.3 program：最终对外形状

```scheme
(program
  (internal
    (declarations (label (main f) function) ...)
    (rich-data ...)
    (functions ...)
    (offsets
      (offset (main f) #x1000)
      (offset (main table) #x2000)))
  (external
    (rich-data ...)
    (functions ...)
    (offsets
      (offset (lib g) #x100))))
```

- `internal.declarations` 只在跑了 `emit-unit` 时出现。
- `external` 的 label 声明来自 `extern-units`。
- **offsets 里是相对 link 表 base 的偏移**。
- 数据对象是 `(data (链 ...) item ...)`；函数是 `(function (链 ...) (body item ...))`。
- 同一位置的多个数据 label 依次写在 body 前：`(data (d a) (d b) item ...)`。
- 没有 label head 的 code block 是**匿名块**，写成 `(function () (body item ...))`。
  它通常承载 `inline-data`；因为没有名字，不进 `declarations`，也没有对应 offset。
  保留在 `functions` 里是为了不丢 code 段的 block/item 顺序。

### 5.4 build（布局镜像）

```scheme
(build
  (link (base B) (symbol 链 地址) …)
  (provides 链 …)
  [(unit …)]                          ; 可选
  (segment (name …) (kind …) (start …) (size …) (bytes #vu8…)) …)
```

- `link` / `provides` / `segment` 是最终镜像。
- `unit` 是可选接口元数据；没跑 `emit-unit` 时整行不出现。
- `provides` 是本镜像全部 label 链的投影。

## 6. 已合并的重复逻辑

| 以前分散在 | 现在 |
| --- | --- |
| `bind-labels` / `check` / `encode` / `layout` 各写一遍 segment 字段读取 | `meta.rkt` 的 `tag-ref` / `tag-ref*` |
| 多层各写 `(assoc tag (cdr form))` + 长度检查 | `meta.rkt` |

## 7. 刻意不合并的部分

| 形状 | 原因 |
| --- | --- |
| `riscv-asm` 的 instruction-info | 编码事实只应有一个来源；不跟本目录的数据形状耦合 |
| rich 数据（`b8` / `utf-string` / `bN-array`） | 属于 `expand-data` 的输入语言 |
| layout spec（`segment` / `place`） | 属于布局策略，不是名字元数据 |
| `build` 的 segment 字节 | 属于最终镜像，不是接口 |

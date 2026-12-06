# bind-labels（`bind.rkt`）

## 作用

把 measured-layout 的 `anchors` 落到绝对地址，产出 bound-layout。

核心公式：

```racket
绝对地址 = segment.start + anchor.offset
```

## 相关 s-exp

输入 measured-layout：

```racket
((phase measured)
 (origin 镜像基址)              ; spec 的 (origin …)，缺省 0
 (segments …)
 (anchors (anchor 链 段名 偏移) …)
 (problems …))
```

输出 bound-layout：

```racket
((phase bound)
 (origin 镜像基址)
 (segments …)
 (anchors …)
 (symbols (symbol 链 段名 偏移 绝对地址) …)
 (link (base 镜像基址) (symbol 链 绝对地址) …)   ; 对外投影，见下节
 (provides 链 …)                                 ; 对外承诺哪些名字，见下节
 (problems …))
```

新增检查：

- `(value 宽度 值)` 的值是否放得进宽度（包括 `inline-data` 内部的 value）
- `segment-overflow`

## 设计思路

- `layout` / `check` 只该管“位置/检查”；`offset → address` 是一个独立的收尾。
- 绝对地址只在 bound-layout 出现，`encode` 就不可能误用中间布局值。
- `value` 宽度和段容量只有最终地址/最终尺寸才知道，所以放在这里。
- 幂等；不改 item / offset / size；不解决 check 报出的 problems。

## link 表：对外的“名字 → 绝对地址”

`symbols` 行是 `(symbol 链 段名 偏移 绝对地址)`，其中**段名 / 偏移是我自己的账**；
对外能承诺的只有“这个名字在哪个地址”。所以 `bind-labels` 同时产出一张投影表：

```racket
(link (base 镜像基址)          ; = spec 的 (origin …)，缺省 0
      (symbol 链 绝对地址) …)
```

三条性质，都是刻意的：

1. **两列**。段名/偏移不进 link 表：它们是我的内部结构，外部只关心“名字在哪”。
   需要段名/偏移的地方去读 `symbols`。
2. **只有已解析的行**。行只来自 `anchors`，所以输出里不可能出现 `#f` / 未解析项；
   输出可以直接当另一个镜像的输入用（缺口不随表传播）。
   未解析的外部符号是**输入侧**的概念，等做输入时再引入。
3. **按地址升序，同址按链的写法排序**。这样两份产物的 link 表可以逐字节比较
   （diff 稳定），也便于做重叠 / 漂移检查。

`base` 是这次布局用的镜像基址。绝对地址是“相对谁”的数：整体搬到别的地址时
所有地址加 `(新 base − base)`，所以没有 `base` 的地址只是一个裸数。
它取 spec 的 `(origin …)` 而不是 `min(段 start)` —— 后者在有 hole 段时会给出
没有意义的数（例如 bss 在 `0x80000000`、代码在 `0x1000`）。

`encode` 把它**原样搬进产物**（`(build (link …) (provides …) (segment …) …)`），不重算地址。

## provides 表：本镜像的 label 链

跟 link 表是一对：link 说“所有名字在哪”，provides 说“这个镜像里有哪些 label 链”。

```racket
(provides 链 …)        ; 只有链，地址在 link 表里，不存两份
```

- 没有 module / provide：全部 label 都导出；
- 顺序跟 link 表一致（按地址升序），所以“按 provides 过滤 link”是取子序列；
- `link-file.rkt` 把这两张表合成**单独一个文件**。

## 未来（现在没做，先记着）

- **输入侧**（外部符号）：形状已经锁定成同一份 `(link (base …) (symbol 链 地址) …)`，
  输入额外允许 `(symbol 链 #f)` 表示未解析。两处 `base` 不一致必须报错。
- **漂移校验**：外部符号参与了距离决策（短跳）时，对方改了地址就会静默错。
  届时需要 `(extent …)` 或摘要来复查。

## 边界

不松弛、不填 scratch、不补跳、不重定位/链接。
`check` 产生的 problems 原样保留，`encode` 要求 problems 为空。

凡会改尺寸的 pass 都必须在 `layout` 之前完成；`layout` / `check` / `bind-labels` 只做尺寸不变的收尾。

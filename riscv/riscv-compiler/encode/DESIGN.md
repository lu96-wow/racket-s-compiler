# encode（`insn.rkt` `encode.rkt` `syntax/*`）

## 作用

把 bound-layout 变成每个段一坨字节。负责端序、填充、`li` / `la-pcrel` / 显式形式展开，
以及把指令交给 `riscv-asm` 编码。

## 相关 s-exp

输入 bound-layout：

```racket
((phase bound)
 (segments (segment (name …) (kind …) (start …) (size …)
                    (items (offset k item) …)) …)
 (anchors …)
 (symbols (symbol 链 段名 偏移 绝对地址) …)
 (problems …))
```

输出：

```racket
(build (link (base B) (symbol 链 地址) …)
       (provides 链 …)
       [(unit …)]                                   ; 可选
       (segment (name …) (kind …) (start …) (size …) (bytes #vu8…)) …)
```

核心产物只有 `link` / `provides` / `segment`；方括号行只在对应层运行时搬运，
没有就整行省略（不写空壳）。

本层处理的 item：`label` / `pad` / `bytes` / `fill` / `value` / `reserve` / `inline-data` /
真指令 / `li` / `la-pcrel` / `la-pcrel-li-add` / `branch-jal` / `branch-auipc-jalr` / `jump-auipc-jalr`。

`inline-data` 是 code item，但编码时按内部 `value` / `bytes` / `fill` 写字节，
不交给 `encode-code`；`value` 的地址表达式用同一张符号表求值。

`layout` 对未知 code item 的 4 字节只是尺寸兜底。本层仍要求 code item 是 form，
并且指令能查到编码；未知指令和非 form item 都会在这里报错，不会原样写 4 字节。

`la-pcrel-li-add` 用固定的 `auipc + li + add` 展开（不管 delta 多大都不缩回近形式），
然后按 `item-size` 给的固定上界（rv64 40B）**补 nop**：li 的实际长度取决于 delta，
而 layout 记的是上界 —— 两边必须一致，否则后面的 offset 全错。

## 设计思路

- 端序、填充策略、指令编码都属于“变二进制”，集中在这里。
- `(offset k item)` 是断言：实际写出的字节数必须正好到达 `k`。
- 有 problem 或 `phase` 不是 `bound` 就拒绝出产物。
- 编码层只认 native 顺序：`syntax/native.rkt` 直接用 `instruction-info-operands`。
- `li` / `la-pcrel` / 显式形式先由 `riscv-help` 展开成真指令；分支序列在
  `encode/native-help.rkt` 转成 native 顺序后再编码。

## 两种段，两条路径

本层只分两种：材料化的（`code` / `data`）逐条落字节；`hole` 只推进位置。
“洞从哪儿开始”不作为状态存在，它由段声明，不需要两个游标。

`hole` 段（kind = `hole`）：

- items 只可能是 `label` / `reserve`（`align` 已被 layout 归一化成 `reserve`）；
- 产出 `(segment … (size n) (bytes #""))`：**`size` 保留，字节为空**；
- 本层**不解释洞的内容**（加载器 / 程序 / 硬件决定），只做防御性断言：
  items 全部是位置类、`offset` 连续、`size` 等于 `reserve` 之和；
- 出现 `pad` / `bytes` / 指令等要写字节的 item 就报错：
  说明 layout 和 encode 对“这段是不是洞”的理解不一致。

## 边界

不选指令、不布局、不松弛、不绑地址、不填 scratch、不做加载器格式。

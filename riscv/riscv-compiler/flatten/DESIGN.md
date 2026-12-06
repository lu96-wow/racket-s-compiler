# flatten（`flatten.rkt`）

## 作用

label 链整理。没有 module / provide / require；label 链本身就是最终名字。
本层只检查形状、拒绝已删除的 module 形式，并收集“链 -> 位置槽”的名字表。

## 相关 s-exp

| 输入 | 输出 |
| --- | --- |
| `(label 链)` | 原样保留 |
| 其它 item | 原样保留 |
| `(module …)` / `(provide …)` / `(require …)` | 报错（已删除） |

## 设计思路

- 链是身份：`(label a f)` 是一整个链；一个位置可以写多条 label。
- 相邻 label 属于同一个位置槽；同一链出现在两个位置直接报错。
- 同一位置重复写同一个名字只保留一次。
- `flatten-inputs` 返回 `(values item 列表 名字表)`，名字表是“链 -> 槽”。
- 不做引用重写：链已经是最终身份；链 -> 偏移是 layout 的事。

## 边界

不处理 module、伪指令、数据展开、段、偏移、尺寸。

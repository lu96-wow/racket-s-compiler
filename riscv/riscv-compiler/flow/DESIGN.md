# flow（`flow.rkt`）

## 作用

用一张 stage 表 + 选择器串起各层。选择器可以写单层、层组或任意片段；
`run-stage` 只跑一层。

## 相关 s-exp / 在途值

| 名字 | 形状 | 谁产 | 类别 |
| --- | --- | --- | --- |
| `rich-data` | rich 数据 | seed | 可选 |
| `extern-units` | 上一份 build 的 unit（布局前接口） | seed | 可选 |
| `extern-label-provides` | 上一份 build 的 label-provides | seed | 可选 |
| `label-provides` | 按模块的 label provide 表 | `flatten` | 可选 |
| `data-items` | 核心数据 item | `expand-data` / `flatten` / seed | 核心 |
| `program-items` | 扁平程序 item（native） | seed / `flatten` | 可选 |
| `names` | 完整链 → 位置 | `flatten` | 可选 |
| `code` | `(code (blocks …) (falls …))` | `lower-code` / seed | 核心 |
| `unit` | 布局前接口：模块 provide + label kind | `emit-unit` | 可选 |
| `measured-layout` | segments + anchors + problems | `layout` / `check` | 核心 |
| `bound-layout` | measured + symbols | `bind-labels` | 核心 |
| `build` | link + provides + 可选的 label-provides / unit + 每段字节 | `encode` | 核心 |
| `program` | `(program (internal …) (external …))`；根 module 带 base，offsets 是相对地址 | `emit-program` | 可选 |

## stage 表

| stage | requires | provides | 类别 |
| --- | --- | --- | --- |
| `load-units` | (`optional extern-units`) (`optional extern-label-provides`) | `extern-label-provides` | 可选 |
| `expand-data` | `rich-data` | `data-items` | 可选 |
| `flatten` | `program-items` `data-items` (`optional externs`) (`optional extern-label-provides`) | `program-items` `data-items` `names` `exports` `label-provides` `module-requires` | 可选 |
| `lower-code` | (`optional program-items`) (`optional code`) | `code` | 可选 |
| `validate` | `code` | `code` | 核心 |
| `emit-unit` | `code` `data-items` (`optional label-provides` / `module-requires`) | `unit` | 可选 |
| `layout` | `code` `data-items` `layout-spec` (`optional externs`) | `measured-layout` | 核心 |
| `check` | `measured-layout` | `measured-layout` | 核心 |
| `bind-labels` | `measured-layout` (`optional exports`) | `bound-layout` | 核心 |
| `encode` | `bound-layout` (`optional label-provides` / `unit`) | `build` | 核心 |
| `emit-program` | `build` `code` `data-items` (`optional unit` / `extern-units` / `externs`) | `program`（最终 s-exp） | 可选 |

## 层组

| 组名 | 展开 |
| --- | --- |
| `core` | `validate layout check bind-labels encode` |
| `data` | `expand-data` |
| `lower` | `lower-code` |
| `module` | `flatten` |
| `frontend` | `load-units expand-data flatten lower-code` |
| `backend` | `core` |
| `all` / `full` | `default-flow` |

默认流（全部可选功能都打开）：

```racket
'(load-units expand-data flatten lower-code validate emit-unit layout check bind-labels encode emit-program)
```

纯后端流：

```racket
core-flow = '(validate layout check bind-labels encode)
```

`core-flow` 只吃 `code` + `data-items` + `layout-spec`；不跑可选层时，
`encode` 不会往 `build` 里写空的 `label-provides` / `unit` 字段。

## 硬边界

1. **`layout` / `check` 只产 measured-layout**：只有 `anchors`，没有绝对地址。
2. **绝对地址只由 `bind-labels` 产生**：`symbols` 只出现在 bound-layout。
3. **`encode` 只吃 bound-layout**：`phase` 不是 `bound`、或 `problems` 非空，一律拒绝。
4. **没有 requests**：短形式超范围、scratch/base/tmp 非法、近 la 够不着都是 `problems`。
   前端必须显式选择 `branch-jal` / `branch-auipc-jalr` / `jump-auipc-jalr` / `la-pcrel-li-add`。
5. **`check` 不改变尺寸**：只追加 problems，`segments` / `anchors` 原样传下去。
6. **`bind-labels` 是尺寸不变的收尾**：不松弛、不填 scratch、不补跳。
7. **寄存器策略**：会改尺寸的 regalloc/spill 必须在 `layout` 之前完成；
   `layout` 之后只能做尺寸不变的收尾。详见 [`../CONSTRAINTS.md`](../CONSTRAINTS.md)。
8. **层间只传 plain list 或 `code` / `program` 等 s-exp**；不认识的 item 原样透传。
9. **target 是显式参数**：`layout` / `check` / `encode` 使用；`bind-labels` 不需要。
10. **谁产生 item，谁负责尺寸**；中间层不替 encode 做指令合法性检查。
11. **native 是唯一编码方言**：`encode` 只认 `instruction-info-operands` 顺序。
12. **形式选择也在前端**：后端不根据距离挑短/长形式。
13. **可选功能不反向依赖核心**：`core-flow` 只要求 `code` / `data-items` / `layout-spec`；
    module / unit / program 只在对应层被选进流时参与，缺失时核心层不得报错。

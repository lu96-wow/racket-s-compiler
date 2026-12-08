#lang racket
;;; api.rkt -- riscv-compiler 的统一对外接口。
;;;
;;; 外部调用方只 require 这个文件：
;;;
;;;   (require "riscv-compiler/api.rkt")
;;;
;;; 本文件只 re-provide，不实现任何逻辑。内部各层、encode/insn.rkt、
;;; target.rkt、../riscv-help 仍然可以在包内直接 require；包外不应依赖
;;; 这些内部模块的路径。
;;;
;;; 分区：
;;;   1. 主流程       compile / run-flow / stage 表
;;;   2. 指令编码     encode-instruction / arity / size / 伪形式展开
;;;   3. target       XLEN / 扩展 / 端序 / padding
;;;   4. 层入口       需要逐层调用时使用（advanced）
;;;   5. 数据模型     s-exp / code / layout / bound-layout 读取
;;;   6. 接口文件     unit / program / link-file / externs
;;;
;;; 详细说明见 API.md。

;; ---------------------------------------------------------------------------
;; 1. 主流程
;; ---------------------------------------------------------------------------

(require (only-in "flow/flow.rkt"
                  stage?
                  stage-name
                  stage-requires
                  stage-provides
                  stage-doc
                  stage-table
                  stage-names
                  providers-of
                  stage-groups
                  group-names
                  select-stages
                  run-flow
                  run-stage
                  compile
                  flow-value
                  core-flow
                  default-flow)

         ;; -----------------------------------------------------------------
         ;; 2. 指令编码 / 尺寸 / 展开
         ;; -----------------------------------------------------------------

         (only-in "encode/insn.rkt"
                  encode-instruction
                  instruction-arity
                  known-instruction?)
         (only-in "../riscv-help/main.rkt"
                  li
                  li-size
                  instruction-size
                  instructions-size
                  la-pcrel-li-add-size
                  load-pcrel
                  load-pcrel-size
                  load-pcrel-far
                  load-pcrel-far-size
                  la-gp
                  la-frame
                  la-frame-size
                  jump-cj
                  jump-cjal
                  jump-jal
                  jump-auipc-jalr
                  jump-jalr
                  jump-pcrel-far
                  jump-abs
                  branch-c
                  branch-b
                  branch-long
                  fits-s12?
                  fits-cjump?
                  fits-branch?
                  fits-cbranch?
                  fits-jal?
                  fits-jalr12?
                  fits-auipc-pair?
                  register?
                  register->number
                  same-register?
                  zero-register?
                  compressed-branch-register?)

         ;; -----------------------------------------------------------------
         ;; 3. target
         ;; -----------------------------------------------------------------

         (only-in "target.rkt"
                  target
                  target?
                  target-xlen
                  target-extensions
                  target-rv64-base
                  target-rv64-all
                  target-rv32-all
                  integer->bytes
                  padding-bytes)

         ;; -----------------------------------------------------------------
         ;; 4. 层入口（advanced）
         ;; -----------------------------------------------------------------

         (only-in "expand-data/expand.rkt"
                  expand-data
                  expand-item
                  width-form?
                  width-of)
         (only-in "flatten/flatten.rkt"
                  flatten-program
                  flatten-inputs
                  flatten-items)
         (only-in "frontend/blockify.rkt"
                  blockify
                  code-of)
         (only-in "code/validate.rkt"
                  validate-code)
         (only-in "layout/layout.rkt"
                  layout-program)
         (only-in "check/check.rkt"
                  check-layout)
         (only-in "bind-labels/bind.rkt"
                  bind-labels)
         (only-in "encode/encode.rkt"
                  encode-layout)
         (only-in "unit.rkt"
                  make-unit)
         (only-in "program.rkt"
                  make-program)

         ;; -----------------------------------------------------------------
         ;; 5. 数据模型 / s-exp 读取
         ;; -----------------------------------------------------------------

         (only-in "sexp.rkt"
                  form?
                  name?
                  path?
                  normalize-path
                  byte?
                  label-form?
                  bytes-form?
                  align-form?
                  pad-form?
                  fill-form?
                  value-form?
                  inline-data-form?
                  inline-data-items
                  as-items
                  arith-head?
                  arith-form?
                  address-expr?
                  address-expr-chains
                  eval-address)
         (only-in "code.rkt"
                  code?
                  code-blocks
                  code-falls
                  make-code
                  block-head
                  block-items
                  make-block
                  fall-from
                  fall-to
                  make-fall
                  code->sexp
                  sexp->code)
         (only-in "code/insn.rkt"
                  label-path
                  branch-instruction?
                  jump-instruction?
                  indirect-instruction?
                  trap-instruction?
                  ends-block?
                  falls-through?
                  unconditional-jump?
                  jump-target
                  jump-target-position
                  jump-register
                  check-transfer-arity!)
         (only-in "layout/forms.rkt"
                  compressed-form?
                  reserve-form?
                  reserve-size
                  value-width
                  value-payload
                  la-pcrel-form?
                  la-pcrel-li-add-form?
                  la-pcrel-li-add-tmp
                  branch-auipc-jalr-scratch
                  jump-auipc-jalr-link
                  jump-auipc-jalr-base
                  item-kind
                  item-size
                  item-kind-allowed-in?
                  branch-form?
                  jump-form?
                  control-form?
                  control-target
                  control-target-position
                  form-range
                  segment-form?
                  segment-kind?
                  segment-field
                  segment-field*
                  segment-items)
         (only-in "layout/layout.rkt"
                  layout-phase
                  layout-origin
                  layout-externs
                  layout-problems
                  layout-segments
                  layout-anchors)
         (only-in "bind-labels/bind.rkt"
                  bound-layout?
                  layout-symbols
                  layout-link
                  layout-provides
                  symbol-row
                  symbol-address
                  eval-symbol-address)

         ;; -----------------------------------------------------------------
         ;; 6. 接口文件 / 外部符号
         ;; -----------------------------------------------------------------

         (only-in "unit.rkt"
                  unit-form?
                  parse-units
                  unit-target
                  unit->label-kinds
                  unit->label-decls
                  unit-label-declarations)
         (only-in "program.rkt"
                  program-internal
                  program-external)
         (only-in "link-file.rkt"
                  link-file
                  link-file->string
                  write-link-file)
         (only-in "externs.rkt"
                  parse-externs
                  extern-rows
                  extern-names
                  extern-link-tables))

;; ---------------------------------------------------------------------------
;; 1. 主流程
;; ---------------------------------------------------------------------------

(provide
 compile
 run-flow
 run-stage
 flow-value
 core-flow
 default-flow
 stage?
 stage-name
 stage-requires
 stage-provides
 stage-doc
 stage-table
 stage-names
 providers-of
 stage-groups
 group-names
 select-stages

;; ---------------------------------------------------------------------------
;; 2. 指令编码 / 尺寸 / 展开
;; ---------------------------------------------------------------------------

 encode-instruction
 instruction-arity
 known-instruction?

 li
 li-size
 instruction-size
 instructions-size
 la-pcrel-li-add-size
 load-pcrel
 load-pcrel-size
 load-pcrel-far
 load-pcrel-far-size
 la-gp
 la-frame
 la-frame-size
 jump-cj
 jump-cjal
 jump-jal
 jump-auipc-jalr
 jump-jalr
 jump-pcrel-far
 jump-abs
 branch-c
 branch-b
 branch-long
 fits-s12?
 fits-cjump?
 fits-branch?
 fits-cbranch?
 fits-jal?
 fits-jalr12?
 fits-auipc-pair?
 register?
 register->number
 same-register?
 zero-register?
 compressed-branch-register?

;; ---------------------------------------------------------------------------
;; 3. target
;; ---------------------------------------------------------------------------

 target
 target?
 target-xlen
 target-extensions
 target-rv64-base
 target-rv64-all
 target-rv32-all
 integer->bytes
 padding-bytes

;; ---------------------------------------------------------------------------
;; 4. 层入口（advanced）
;; ---------------------------------------------------------------------------

 expand-data
 expand-item
 width-form?
 width-of
 flatten-program
 flatten-inputs
 flatten-items
 blockify
 code-of
 validate-code
 layout-program
 check-layout
 bind-labels
 encode-layout
 make-unit
 make-program

;; ---------------------------------------------------------------------------
;; 5. 数据模型 / s-exp 读取
;; ---------------------------------------------------------------------------

 form?
 name?
 path?
 normalize-path
 byte?
 label-form?
 bytes-form?
 align-form?
 pad-form?
 fill-form?
 value-form?
 inline-data-form?
 inline-data-items
 as-items
 arith-head?
 arith-form?
 address-expr?
 address-expr-chains
 eval-address

 code?
 code-blocks
 code-falls
 make-code
 block-head
 block-items
 make-block
 fall-from
 fall-to
 make-fall
 code->sexp
 sexp->code

 label-path
 branch-instruction?
 jump-instruction?
 indirect-instruction?
 trap-instruction?
 ends-block?
 falls-through?
 unconditional-jump?
 jump-target
 jump-target-position
 jump-register
 check-transfer-arity!

 compressed-form?
 reserve-form?
 reserve-size
 value-width
 value-payload
 la-pcrel-form?
 la-pcrel-li-add-form?
 la-pcrel-li-add-tmp
 branch-auipc-jalr-scratch
 jump-auipc-jalr-link
 jump-auipc-jalr-base
 item-kind
 item-size
 item-kind-allowed-in?
 branch-form?
 jump-form?
 control-form?
 control-target
 control-target-position
 form-range
 segment-form?
 segment-kind?
 segment-field
 segment-field*
 segment-items

 layout-phase
 layout-origin
 layout-externs
 layout-problems
 layout-segments
 layout-anchors
 bound-layout?
 layout-symbols
 layout-link
 layout-provides
 symbol-row
 symbol-address
 eval-symbol-address

;; ---------------------------------------------------------------------------
;; 6. 接口文件 / 外部符号
;; ---------------------------------------------------------------------------

 unit-form?
 parse-units
 unit-target
 unit->label-kinds
 unit->label-decls
 unit-label-declarations
 program-internal
 program-external
 link-file
 link-file->string
 write-link-file
 parse-externs
 extern-rows
 extern-names
 extern-link-tables)

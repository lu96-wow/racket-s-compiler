#lang racket
;;; encode/syntax/operand-kind.rkt
;;;
;;; 操作数种类 -> 值。
;;;
;;; native.rkt 的位置表里, 整数还是默认的 "GPR 或整数";
;;; 需要不同解释时写成 (kind position):
;;;
;;;   (csr 2)     第二个 s-exp 操作数是 CSR 名/编号
;;;   (zimm5 2)   第二个 s-exp 操作数是 5 位无符号立即数
;;;   (fpr 0)     第一个 s-exp 操作数是 FPR 名（fa0 / f10 / ...）
;;;   (rm 3)      第三个 s-exp 操作数是舍入模式（rne / dyn / 0..7）
;;;
;;; 更细的种类 (vreg / vm / nf / ...) 都从这里长, 不散到 insn.rkt。

(require "operand.rkt"
         "csr.rkt"
         "../../../riscv-asm/base/register.rkt")

(provide operand-kind-value)

;; RISC-V rm 字段：0 RNE, 1 RTZ, 2 RDN, 3 RUP, 4 RMM, 7 DYN。
(define rm-value-table
  (hash 'rne 0 'rtz 1 'rdn 2 'rup 3 'rmm 4 'dyn 7))

(define (rm-value v)
  (cond
    [(symbol? v)
     (or (hash-ref rm-value-table v #f)
         (error 'encode-instruction
                "未知舍入模式：~e（可用 rne rtz rdn rup rmm dyn）" v))]
    [(exact-integer? v)
     (if (<= 0 v 7)
         v
         (error 'encode-instruction "rm 必须是 0..7：~e" v))]
    [else (error 'encode-instruction "rm 必须是符号或 0..7：~e" v)]))

(define (operand-kind-value target kind v)
  (case kind
    [(plain gpr) (operand-value v)]
    [(fpr)
     (or (fregister->number v)
         (error 'encode-instruction "not an FPR (f0..f31 / fa0 / ft0 / fs0): ~e" v))]
    [(rm) (rm-value v)]
    [(csr) (csr-value target v)]
    [(zimm5)
     (unless (exact-integer? v)
       (error 'encode-instruction "zimm5 must be an integer: ~e" v))
     v]
    [else (error 'encode-instruction "unknown operand kind: ~a" kind)]))

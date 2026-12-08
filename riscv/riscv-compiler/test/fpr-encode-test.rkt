#lang racket
;;; test/fpr-encode-test.rkt
;;;
;;; F/D 扩展的编码契约:
;;;   - target-rv64-fd 认识 FPR 指令
;;;   - FPR / GPR / rm 三类操作数分别校验，不静默混用
;;;   - rm 可以省略（默认 dyn）
;;;
;;; 期望值来自 GNU as (-march=rv64gc -mabi=lp64d, .option norvc)。

(require rackunit
         (only-in "../encode/insn.rkt"
                  encode-instruction known-instruction? instruction-arity)
         (only-in "../target.rkt" target-rv64-base target-rv64-fd))

(define target target-rv64-fd)

(define (word name . ops)
  (let-values ([(w _n) (encode-instruction target name ops)])
    w))

(define (encoded? name . ops)
  (with-handlers ([exn:fail? (lambda (_e) #f)])
    (apply word name ops)
    #t))

;; ---------------------------------------------------------------------------
;; 基本编码
;; ---------------------------------------------------------------------------

(check-equal? (word 'fld 'fa0 'a1 0) #x0005b507)
(check-equal? (word 'fld 'f10 'a1 0) #x0005b507)          ; f10 = fa0
(check-equal? (word 'fsd 8 'a1 'fa0) #x00a5b427)

(check-equal? (word 'fadd.d 'fa0 'fa0 'fa0) #x02a57553)   ; 默认 dyn
(check-equal? (word 'fadd.d 'fa0 'fa0 'fa0 'rne) #x02a50553)
(check-equal? (word 'fadd.s 'fa0 'fa0 'fa0) #x00a57553)

(check-equal? (word 'fsub.d 'fa1 'fa2 'fa3) #x0ad675d3)
(check-equal? (word 'fmul.d 'fa1 'fa2 'fa3 'rtz) #x12d615d3)
(check-equal? (word 'fmin.d 'fa0 'fa1 'fa2) #x2ac58553)
(check-equal? (word 'fmadd.d 'fa0 'fa1 'fa2 'fa3 'rne) #x6ac58543)

;; 比较 / 分类：rd 是 GPR，源是 FPR
(check-equal? (word 'feq.d 'a0 'fa1 'fa2) #xa2c5a553)
(check-equal? (word 'fclass.d 'a0 'fa1) #xe2059553)

;; 跨类 move / 转换
(check-equal? (word 'fmv.x.w 'a0 'fa0) #xe0050553)
(check-equal? (word 'fmv.w.x 'fa0 'a0) #xf0050553)
(check-equal? (word 'fcvt.w.d 'a0 'fa0 'rtz) #xc2051553)
(check-equal? (word 'fcvt.d.w 'fa0 'a0 'rne) #xd2050553)

;; ABI 别名全覆盖
(check-equal? (word 'fmv.d 'ft0 'fa1) (word 'fmv.d 'f0 'f11))
(check-equal? (word 'fmv.d 'fs11 'fa0) (word 'fmv.d 'f27 'f10))

;; ---------------------------------------------------------------------------
;; 元数 / rm
;; ---------------------------------------------------------------------------

(check-equal? (instruction-arity target 'fadd.d) 4)
(check-equal? (instruction-arity target 'fld) 3)

;; rm 不可省略以外，其它操作数不可省略
(check-false (encoded? 'fadd.d 'fa0 'fa0))
(check-true (encoded? 'fadd.d 'fa0 'fa0 'fa0))
(check-true (encoded? 'fadd.d 'fa0 'fa0 'fa0 'rup))

;; 非法 rm
(check-false (encoded? 'fadd.d 'fa0 'fa0 'fa0 'foo))
(check-false (encoded? 'fadd.d 'fa0 'fa0 'fa0 9))

;; ---------------------------------------------------------------------------
;; 寄存器类不能混
;; ---------------------------------------------------------------------------

;; FPR 位置写 GPR
(check-false (encoded? 'fld 'a0 'a1 0))
(check-false (encoded? 'fadd.d 'a0 'fa0 'fa0 'rne))
(check-false (encoded? 'fsd 8 'a1 'a0))
;; GPR 位置写 FPR
(check-false (encoded? 'fmv.x.w 'fa0 'fa0))
(check-false (encoded? 'fcvt.w.d 'fa0 'fa0 'rtz))
;; 立即数位置写未知符号
(check-false (encoded? 'fld 'fa0 'a1 'nope))

;; ---------------------------------------------------------------------------
;; 目标 gating
;; ---------------------------------------------------------------------------

(check-false (known-instruction? target-rv64-base 'fadd.d))
(check-false (known-instruction? target-rv64-base 'fld))
(check-true (known-instruction? target-rv64-base 'add))
(check-true (known-instruction? target 'fadd.d))

#lang racket
;;; api-test.rkt -- 统一对外入口 api.rkt
;;;
;;; 锁住：
;;;   - 主流程 compile / run-flow / run-stage 可用
;;;   - 指令编码 / 尺寸 / target 可用
;;;   - code / 地址表达式 / link-file 等辅助 API 可用
;;;   - 外部不需要 require 内部模块

(require rackunit
         (only-in "../riscv-compiler/api.rkt"
                  address-expr?
                  blockify
                  code?
                  code-blocks
                  compile
                  core-flow
                  encode-instruction
                  eval-address
                  flow-value
                  instruction-size
                  layout-phase
                  link-file
                  run-flow
                  run-stage
                  target-rv64-base
                  target-xlen))

(define target target-rv64-base)

;; ---------------------------------------------------------------------------
;; 指令尺寸 / 编码 / target
;; ---------------------------------------------------------------------------

(check-equal? (target-xlen target) 'rv64)
(check-equal? (instruction-size '(add a0 a1 a2)) 4)
(check-equal? (instruction-size '(c.addi a0 1)) 2)
(check-equal? (instruction-size '(li a0 2048)) 8)
(check-equal? (instruction-size '(la-pcrel-li-add a0 t0 (x))) 40)

(define-values (_word width)
  (encode-instruction target 'add '(a0 a1 a2)))
(check-equal? width 4)

;; ---------------------------------------------------------------------------
;; 主流程
;; ---------------------------------------------------------------------------

(define src '((label main) (jalr x0 ra 0)))
(define code (blockify src))

(define seeds
  (list (cons 'code code)
        (cons 'data-items '())
        (cons 'layout-spec
              '((segments
                 (segment (name c) (kind code)
                          (start #x1000) (end #x1100) (align 4)))
                (place c (main))))))

(define build (compile target seeds core-flow))
(check-equal? (car build) 'build)
(check-equal? (link-file build) '(link (base 0) (symbol (main) #x1000)))

(define ctx (run-flow target 'core seeds))
(check-equal? (layout-phase (flow-value ctx 'bound-layout)) 'bound)
(check-equal? (layout-phase
               (flow-value (run-stage target 'layout seeds) 'measured-layout))
              'measured)

;; ---------------------------------------------------------------------------
;; 辅助读取器
;; ---------------------------------------------------------------------------

(check-true (code? code))
(check-equal? (code-blocks code) '((block ((main)) (jalr x0 ra 0))))
(check-true (address-expr? '(+ (main) 8)))
(check-equal? (eval-address '(+ 1 2) (lambda (_chain) #f)) 3)

(displayln "api tests: ok")

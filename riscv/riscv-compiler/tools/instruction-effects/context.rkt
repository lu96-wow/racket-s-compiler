#lang racket
;;; tools/instruction-effects/context.rkt
;;;
;;; 工具只接受两种扩展选择：
;;;
;;;   'all
;;;   '(rv_i rv_m rv_a ...)
;;;
;;; 不再使用 target-rv64-base / target-rv64-all 这种 profile 映射。
;;; xlen 只用于：
;;;   - 'all 时过滤掉另一边的 rv32_* / rv64_*；
;;;   - CSR 名/编号解析；
;;;   - 检查显式扩展列表是否混用 rv32/rv64。

(require racket/list
         racket/string
         "../../target.rkt"
         "../../../riscv-asm/generated/lib/info/lookup.rkt")

(provide context?
         (struct-out context)
         make-context
         context->target
         normalize-extensions
         known-extensions
         extension-list->xlen)

(struct context (extensions xlen) #:transparent)

(define (known-extensions)
  (instruction-info-extensions))

(define (rv32-extension? e)
  (string-prefix? (symbol->string e) "rv32_"))

(define (rv64-extension? e)
  (string-prefix? (symbol->string e) "rv64_"))

(define (extensions-for-xlen xlen)
  (case xlen
    [(rv32) (filter (lambda (e) (not (rv64-extension? e))) (known-extensions))]
    [(rv64) (filter (lambda (e) (not (rv32-extension? e))) (known-extensions))]
    [else (error 'make-context "xlen must be 'rv32 or 'rv64, got ~e" xlen)]))

(define (extension-list->xlen exts)
  (define has32? (ormap rv32-extension? exts))
  (define has64? (ormap rv64-extension? exts))
  (cond
    [(and has32? has64?)
     (error 'make-context
            "extensions mix rv32_* and rv64_*: ~a" exts)]
    [has32? 'rv32]
    [has64? 'rv64]
    [else #f]))

(define (normalize-extensions extensions xlen)
  (cond
    [(eq? extensions 'all)
     (define x (or xlen 'rv64))
     (values (extensions-for-xlen x) x)]

    [(and (list? extensions) (andmap symbol? extensions) (pair? extensions))
     (define inferred (extension-list->xlen extensions))
     (cond
       [(and xlen inferred (not (eq? xlen inferred)))
        (error 'make-context
               "xlen ~a conflicts with extensions ~a (inferred ~a)"
               xlen extensions inferred)]
       [else
        (values extensions (or xlen inferred 'rv64))])]

    [(list? extensions)
     (error 'make-context "extensions list must be non-empty: ~e" extensions)]

    [else
     (error 'make-context
            "extensions must be 'all or a non-empty list of symbols, got ~e"
            extensions)]))

(define (make-context #:extensions [extensions 'all] #:xlen [xlen #f])
  (define-values (exts x) (normalize-extensions extensions xlen))
  (context exts x))

(define (context->target c)
  ;; target 只是 xlen + extensions 的载体；这里不引入任何 profile。
  (target (context-xlen c) (context-extensions c)))

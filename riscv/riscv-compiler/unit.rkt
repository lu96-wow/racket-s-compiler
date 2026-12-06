#lang racket/base

;;; unit.rkt
;;;
;;; 布局前接口（unit）。
;;;
;;; unit 只描述 label 声明和 label 类型，不包含：
;;;   * 绝对地址
;;;   * offset / size
;;;   * segment 字节
;;;
;;; 这些属于 image（build 的布局结果）。

(require racket/list
         "sexp.rkt"
         "meta.rkt"
         "target.rkt"
         (only-in "code.rkt" code-blocks block-items block-head))

(provide make-unit
         unit-form?
         parse-units
         unit-target
         unit->label-kinds
         unit->label-decls
         unit-label-declarations)

;; ---------------------------------------------------------------------------
;; 小工具
;; ---------------------------------------------------------------------------

(define (chain<? a b)
  (string<? (format "~a" a) (format "~a" b)))

;; ---------------------------------------------------------------------------
;; label 类型
;;
;; 这里不需要 layout：code 的块是 code，data-items 的 label 是 data。
;; ---------------------------------------------------------------------------

(define (collect-label-kinds code data-items)
  (define h (make-hash))
  (for ([b (in-list (code-blocks code))])
    (for ([l (in-list (block-head b))])
      (hash-set! h l 'function))
    (for ([it (in-list (block-items b))]
          #:when (label-form? it))
      (hash-set! h (cdr it) 'function)))
  (for ([it (in-list data-items)]
        #:when (label-form? it))
    (hash-set! h (cdr it) 'data))
  h)

(define (unit-label-declarations code data-items)
  (define kinds (collect-label-kinds code data-items))
  (for/list ([chain (in-list (sort (hash-keys kinds) chain<?))])
    (list 'label chain (hash-ref kinds chain))))

;; ---------------------------------------------------------------------------
;; 从 unit 取跨项目绑定所需的东西
;; ---------------------------------------------------------------------------

(define (unit-form? x)
  (and (form? x) (eq? (car x) 'unit)))

(define (parse-units datum)
  (cond
    [(null? datum) '()]
    [(unit-form? datum) (list datum)]
    [(and (form? datum) (eq? (car datum) 'build))
     (define row (assq 'unit (cdr datum)))
     (if row (parse-units (list (cons 'unit (cdr row)))) '())]
    [(and (list? datum) (andmap unit-form? datum)) datum]
    [else (error 'unit "extern-units 只接受 (unit ...) / (build ...) / unit 列表: ~e" datum)]))

(define (unit-target unit)
  (tag-ref 'unit unit 'target))

(define (unit-declaration-rows unit)
  (define row (assq 'declarations (cdr unit)))
  (if row (cdr row) '()))

(define (unit->label-decls units)
  (append*
   (for/list ([unit (in-list units)])
     (for/list ([d (in-list (unit-declaration-rows unit))]
                #:when (and (form? d) (eq? (car d) 'label) (>= (length d) 3)))
       d))))

(define (unit->label-kinds units)
  (define h (make-hash))
  (for ([unit (in-list units)])
    (for ([d (in-list (unit-declaration-rows unit))]
          #:when (and (form? d) (eq? (car d) 'label) (>= (length d) 3)))
      (hash-set! h (cadr d) (caddr d))))
  h)

;; ---------------------------------------------------------------------------
;; 入口
;; ---------------------------------------------------------------------------

(define (make-unit target code data-items)
  (list 'unit
        (list 'format 1)
        (list 'target (target-xlen target))
        (cons 'declarations (unit-label-declarations code data-items))))

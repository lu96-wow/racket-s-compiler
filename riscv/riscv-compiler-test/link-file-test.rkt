#lang racket
;;; link-file-test.rkt -- build -> 单独一个 link 文件
;;;
;;; 锁住：
;;;   - 没有 module 后所有 label 都导出
;;;   - 内容形状 = 输入侧同一份 (link (base B) (symbol 链 地址) …)
;;;   - 写出去的文件 read 得回来，且能直接当下一份的输入

(require rackunit
         racket/list
         "helpers.rkt"
         (only-in "../riscv-compiler/flow/flow.rkt"
                  run-flow flow-value default-flow)
         (only-in "../riscv-compiler/target.rkt" target-rv64-base)
         (only-in "../riscv-compiler/link-file.rkt"
                  link-file link-file->string write-link-file))

(define target target-rv64-base)

(define (build-of src spec)
  (flow-value
   (run-flow target default-flow
             (list (cons 'rich-data '())
                   (cons 'program-items src)
                   (cons 'layout-spec spec)))
   'build))

(define spec
  '((origin #x1000)
    (segments (segment (name c) (kind code) (start #x1000) (end #x2000) (align 4)))
    (place c (main))))

;; ---------------------------------------------------------------------------
;; 单个 label: 全导出
;; ---------------------------------------------------------------------------

(define bare (build-of '((label main) (jalr x0 ra 0)) spec))

(check-equal? (build-provides bare) '(provides (main)))
(check-equal? (link-file bare) '(link (base #x1000) (symbol (main) #x1000)))

;; ---------------------------------------------------------------------------
;; 多个 label: 全部导出
;; ---------------------------------------------------------------------------

(define multi-src
  '((label f) (beq (g) a0 a1)
    (label g) (jalr x0 ra 0)))

(define multi-spec
  '((origin #x1000)
    (segments (segment (name c) (kind code) (start #x1000) (end #x2000) (align 4)))
    (place c (f) (g))))

(define multi (build-of multi-src multi-spec))

(check-equal? (map cadr (cddr (findf (lambda (x) (eq? (car x) 'link)) (cdr multi))))
              '((f) (g)))
(check-equal? (build-provides multi) '(provides (f) (g)))
(check-equal? (link-file multi) '(link (base #x1000) (symbol (f) #x1000) (symbol (g) #x1004)))

;; ---------------------------------------------------------------------------
;; 写文件: read 得回来, 形状和输入侧一致
;; ---------------------------------------------------------------------------

(define out (build-path (find-system-path 'temp-dir) "riscv-link-file-test.link"))
(dynamic-wind
  void
  (lambda ()
    (write-link-file multi out)
    (check-equal? (with-input-from-file out read) (link-file multi))
    (check-equal? (file->string out) (link-file->string multi))
    ;; 形状可直接当输入: 第一项是 link, 第二项是 (base …)
    (define datum (with-input-from-file out read))
    (check-equal? (car datum) 'link)
    (check-equal? (car (cadr datum)) 'base))
  (lambda () (when (file-exists? out) (delete-file out))))

;; ---------------------------------------------------------------------------
;; 入口检查
;; ---------------------------------------------------------------------------

(check-error "缺 link" (lambda () (link-file '(build (provides)))))
(check-error "缺 provides" (lambda () (link-file '(build (link (base 0))))))

(displayln "link-file tests: ok")

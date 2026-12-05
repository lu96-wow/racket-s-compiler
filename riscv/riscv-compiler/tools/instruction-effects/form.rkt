#lang racket
;;; tools/instruction-effects/form.rkt
;;;
;;; 第 0 层：输入 s-exp -> 归一化 form。
;;;
;;; 只做形状分类，不查 instruction-info，不做寄存器分类：
;;;
;;;   (native  add (a0 a1 a2))
;;;   (pseudo  li  (a0 42))
;;;   (non-code label (main))
;;;
;;; 这样后面的层不需要重复判断“这是真指令、编译器伪形式，还是数据/label”。

(require racket/list)

(provide normalize-insn
         form-kind
         form-name
         form-operands
         pseudo-form?
         non-code-form?
         native-form?)

;; 编译器显式伪形式：不在 riscv-opcodes 的 instruction-info 里。
(define pseudo-names
  '(li la-pcrel la-pcrel-li-add
    branch-jal branch-auipc-jalr jump-auipc-jalr))

;; 非指令 item：只占位置，不产生写集。
(define non-code-names
  '(label inline-data align pad))

(define (normalize-insn insn)
  (unless (and (list? insn) (pair? insn) (symbol? (car insn)))
    (error 'normalize-insn "expected an instruction s-expression, got ~e" insn))
  (define name (car insn))
  (define operands (cdr insn))
  (cond
    [(memq name non-code-names) (list 'non-code name operands)]
    [(memq name pseudo-names)   (list 'pseudo name operands)]
    [else                       (list 'native name operands)]))

(define (form-kind form) (car form))
(define (form-name form) (cadr form))
(define (form-operands form) (caddr form))

(define (native-form? form) (eq? (form-kind form) 'native))
(define (pseudo-form? form) (eq? (form-kind form) 'pseudo))
(define (non-code-form? form) (eq? (form-kind form) 'non-code))

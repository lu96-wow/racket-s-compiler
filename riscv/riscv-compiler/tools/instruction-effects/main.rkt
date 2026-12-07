#lang racket
;;; tools/instruction-effects/main.rkt
;;;
;;; 公开入口。流水线只有四步：
;;;
;;;   form      : s-exp -> (native|pseudo|non-code ...)
;;;   resolve   : form  -> resolved (查 instruction-info，绑定操作数)
;;;   roles     : resolved -> roles (GPR/FPR/vector/pair/CSR/隐式)
;;;   lower     : roles -> effect (展开组、条件、丢 x0)
;;;
;;; 对外输出一律是纯数据（列表/点对），不返回 struct：
;;;
;;;   (instruction-effect '(csrrw a0 a1 mstatus))
;;;   => ((reads  (gpr x11) (fpr) (vector) (csr (mstatus . 768)))
;;;       (writes (gpr x10) (fpr) (vector) (csr (mstatus . 768))))
;;;
;;; 每层只做一件事；手写规则集中在 tables.rkt 和 roles.rkt。

(require "context.rkt"
         "form.rkt"
         "resolve.rkt"
         "roles.rkt"
         "lower.rkt"
         "output.rkt"
         "tables.rkt"
         "registers.rkt"
         "types.rkt")

(provide instruction-effect
         instruction-write-registers
         instruction-read-registers
         instruction-csr-writes
         instruction-csr-reads
         physical-register?
         opaque-register?
         effect->data
         recognized-destination-token?
         recognized-source-token?
         make-context
         context?
         context-extensions
         context-xlen
         known-extensions

         ;; 分层入口：给测试和调试用。这一层仍然返回 struct。
         (struct-out effect)
         (struct-out vector-group)
         (struct-out csr-access)
         effect-write-register-list
         effect-csr-write-list
         effect-read-register-list
         effect-csr-read-list
         insn->form
         form->resolved
         resolved->roles
         roles->effect
         lookup-instruction-info
         form-kind form-name form-operands
         resolved-kind resolved-name resolved-extension
         resolved-tokens resolved-operands resolved-operands-bound?
         roles-instruction-name roles-items)

;; ---------------------------------------------------------------------------
;; 内部：流水线到 effect struct
;; ---------------------------------------------------------------------------

(define (effect/struct insn #:extensions [extensions 'all]
                             #:xlen [xlen #f]
                             #:lmul [lmul 1])
  (define ctx (make-context #:extensions extensions #:xlen xlen))
  (define lmul* (check-lmul lmul))
  (define form (insn->form insn))
  (define resolved (form->resolved ctx form))
  (define roles (resolved->roles ctx resolved))
  (roles->effect roles lmul*))

;; ---------------------------------------------------------------------------
;; 公开：纯数据
;; ---------------------------------------------------------------------------

;; ((reads  (gpr ...) (fpr ...) (vector (base count source) ...) (csr (name . number) ...))
;;  (writes ...))
(define (instruction-effect insn
                            #:extensions [extensions 'all]
                            #:xlen [xlen #f]
                            #:lmul [lmul 1])
  (effect->data
   (effect/struct insn #:extensions extensions #:xlen xlen #:lmul lmul)))

(define (instruction-write-registers insn
                                     #:extensions [extensions 'all]
                                     #:xlen [xlen #f]
                                     #:lmul [lmul 1])
  (effect-write-register-list
   (effect/struct insn #:extensions extensions #:xlen xlen #:lmul lmul)))

(define (instruction-read-registers insn
                                    #:extensions [extensions 'all]
                                    #:xlen [xlen #f]
                                    #:lmul [lmul 1])
  (effect-read-register-list
   (effect/struct insn #:extensions extensions #:xlen xlen #:lmul lmul)))

(define (instruction-csr-writes insn
                                #:extensions [extensions 'all]
                                #:xlen [xlen #f]
                                #:lmul [lmul 1])
  (effect-csr-write-list
   (effect/struct insn #:extensions extensions #:xlen xlen #:lmul lmul)))

(define (instruction-csr-reads insn
                               #:extensions [extensions 'all]
                               #:xlen [xlen #f]
                               #:lmul [lmul 1])
  (effect-csr-read-list
   (effect/struct insn #:extensions extensions #:xlen xlen #:lmul lmul)))

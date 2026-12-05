#lang racket
;;; tools/instruction-effects/main.rkt
;;;
;;; 公开入口。流水线只有四步：
;;;
;;;   form      : s-exp -> (native|pseudo|non-code ...)
;;;   resolve   : form  -> resolved (查 instruction-info，绑定操作数)
;;;   roles     : resolved -> roles (GPR/FPR/vector/pair/CSR/隐式)
;;;   writes    : roles -> effect (展开组、条件、丢 x0)
;;;
;;; 每层只做一件事；手写规则集中在 tables.rkt 和 roles.rkt。

(require "../../target.rkt"
         "form.rkt"
         "resolve.rkt"
         "roles.rkt"
         "writes.rkt"
         "output.rkt"
         "tables.rkt"
         "registers.rkt"
         "types.rkt")

(provide (struct-out effect)
         (struct-out vector-write)
         (struct-out csr-write)
         instruction-effect
         instruction-write-registers
         effect-register-list
         effect-csr-list
         effect->sexp
         default-effect-target
         all-effect-targets
         recognized-destination-token?

         ;; 分层入口：给测试和调试用
         normalize-insn
         resolve-form
         roles-of
         roles->effect
         lookup-info
         form-kind form-name form-operands
         resolved-kind resolved-name resolved-extension
         resolved-tokens resolved-operands resolved-no-write?
         roles-name roles-list)

(define default-effect-target target-rv64-base)
(define all-effect-targets (list target-rv64-all target-rv32-all))

(define (instruction-effect target insn #:lmul [lmul 1])
  (define lmul* (check-lmul lmul))
  (define form (normalize-insn insn))
  (define resolved (resolve-form target form))
  (define roles (roles-of target resolved))
  (roles->effect roles lmul*))

(define (instruction-write-registers target insn #:lmul [lmul 1])
  (effect-register-list (instruction-effect target insn #:lmul lmul)))

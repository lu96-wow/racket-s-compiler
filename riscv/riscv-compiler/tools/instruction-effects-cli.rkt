#lang racket
;;; tools/instruction-effects-cli.rkt
;;;
;;; 用法:
;;;   racket tools/instruction-effects-cli.rkt '(<insn> ...)'
;;;   racket tools/instruction-effects-cli.rkt --target rv64-all --lmul 4 '(vadd.vv 1 v2 v3 v4)'
;;;   racket tools/instruction-effects-cli.rkt --target rv32-all '(c.jal 8)'
;;;
;;; 输入是 native s-expression (mnemonic operand ...)，不是 GAS 文本。

(require racket/cmdline
         racket/pretty
         "instruction-effects/main.rkt"
         "../target.rkt")

(define target-name (make-parameter "rv64-base"))
(define lmul (make-parameter 1))

(define (target-of name)
  (case name
    [("rv64-base") target-rv64-base]
    [("rv64-all") target-rv64-all]
    [("rv32-all") target-rv32-all]
    [else (error 'instruction-effects-cli
                 "unknown target ~a (expected rv64-base, rv64-all, rv32-all)"
                 name)]))

(define args
  (command-line
   #:program "instruction-effects"
   #:once-each
   [("--target") name "target: rv64-base | rv64-all | rv32-all"
    (target-name name)]
   [("--lmul") n "LMUL used for vector groups (1/8, 1/4, 1/2, 1, 2, 4, 8)"
    (lmul (string->number n))]
   #:args rest rest))

(define (read-insn text)
  (with-input-from-string text read))

(define target (target-of (target-name)))

(cond
  [(null? args)
   (eprintf "usage: racket instruction-effects-cli.rkt [--target T] [--lmul N] '(<insn> ...)'\n")
   (exit 1)]
  [else
   (define text (string-join args " "))
   (define insn
     (with-handlers ([exn:fail? (lambda (e)
                                  (eprintf "read error: ~a\n" (exn-message e))
                                  (exit 1))])
       (read-insn text)))
   (with-handlers ([exn:fail? (lambda (e)
                                (eprintf "error: ~a\n" (exn-message e))
                                (exit 1))])
     (define effect (instruction-effect target insn #:lmul (lmul)))
     (printf "target: ~a\n" (target-name))
     (printf "instruction: ~s\n" insn)
     (printf "writes: ~s\n" (effect-register-list effect))
     (printf "csr-writes: ~s\n" (effect-csr-list effect))
     (pretty-write (effect->sexp effect)))])

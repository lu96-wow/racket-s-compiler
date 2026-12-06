#lang racket
;;; tools/instruction-effects-cli.rkt
;;;
;;; 用法:
;;;   racket tools/instruction-effects-cli.rkt '(<insn> ...)'
;;;   racket tools/instruction-effects-cli.rkt --ext rv_i,rv_m,rv_a,rv_c '(add a0 a1 a2)'
;;;   racket tools/instruction-effects-cli.rkt --all --xlen rv32 '(c.jal 8)'
;;;   racket tools/instruction-effects-cli.rkt --all --lmul 4 '(vadd.vv 1 v2 v3 v4)'
;;;
;;; 输入是 native s-expression (mnemonic operand ...)，不是 GAS 文本。
;;; 扩展选择只有两种：
;;;   --all
;;;   --ext rv_i,rv_m,...        (逗号分隔)
;;; 默认是 --all，xlen 默认 rv64。

(require racket/cmdline
         racket/list
         racket/pretty
         racket/string
         "instruction-effects/main.rkt")

(define ext-arg (make-parameter #f))
(define all? (make-parameter #f))
(define xlen-arg (make-parameter #f))
(define lmul (make-parameter 1))

(define args
  (command-line
   #:program "instruction-effects"
   #:once-each
   [("--all") "use all extensions compatible with --xlen (default)"
    (all? #t)]
   [("--ext") list "comma-separated extension list: rv_i,rv_m,..."
    (ext-arg list)]
   [("--xlen") xlen "rv64 | rv32 (default: rv64; inferred for --ext when possible)"
    (xlen-arg xlen)]
   [("--lmul") n "LMUL used for vector groups (1/8, 1/4, 1/2, 1, 2, 4, 8)"
    (lmul (string->number n))]
   #:args rest rest))

(define (read-insn text)
  (with-input-from-string text read))

(define (parse-ext-list text)
  (map string->symbol
       (filter (lambda (s) (not (string=? s "")))
               (map string-trim (string-split text ",")))))

(define extensions
  (cond
    [(and (all? ) (ext-arg))
     (eprintf "error: --all and --ext are mutually exclusive\n")
     (exit 1)]
    [(ext-arg) => parse-ext-list]
    [else 'all]))

(define xlen (and (xlen-arg) (string->symbol (xlen-arg))))

(define ctx
  (with-handlers ([exn:fail? (lambda (e)
                               (eprintf "error: ~a\n" (exn-message e))
                               (exit 1))])
    (make-context #:extensions extensions #:xlen xlen)))

(cond
  [(null? args)
   (eprintf "usage: racket instruction-effects-cli.rkt [--all | --ext rv_i,rv_m,...] [--xlen rv64|rv32] [--lmul N] '(<insn> ...)'\n")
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
     (define effect
       (instruction-effect insn
                           #:extensions extensions
                           #:xlen xlen
                           #:lmul (lmul)))
     (printf "xlen: ~a\n" (context-xlen ctx))
     (printf "extensions: ~a\n"
             (if (eq? extensions 'all)
                 (format "all (~a)" (length (context-extensions ctx)))
                 (context-extensions ctx)))
     (printf "instruction: ~s\n" insn)
     (printf "reads: ~s\n" (effect-read-register-list effect))
     (printf "csr-reads: ~s\n" (effect-csr-read-list effect))
     (printf "writes: ~s\n" (effect-write-register-list effect))
     (printf "csr-writes: ~s\n" (effect-csr-write-list effect))
     (pretty-write (effect->sexp effect)))])

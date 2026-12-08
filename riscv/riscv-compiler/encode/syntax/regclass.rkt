#lang racket
;;; encode/syntax/regclass.rkt
;;;
;;; operand token -> 寄存器类。
;;;
;;; 生成的 instruction-info 只有 token 名字（rd / rs1 / rs2 / rs3 /
;;; imm12 / rm），没有寄存器类。F/D/Q/H 扩展里同一个 token 可能是
;;; GPR 也可能是 FPR：
;;;
;;;   fadd.d    rd rs1 rs2 rm   -> rd/rs1/rs2 都是 FPR
;;;   fld       rd rs1 imm12    -> rd=FPR, rs1=GPR
;;;   fsd       simm12 rs1 rs2  -> rs2=FPR, rs1=GPR
;;;   fcvt.w.d  rd rs1 rm       -> rd=GPR, rs1=FPR
;;;   fcvt.d.w  rd rs1 rm       -> rd=FPR, rs1=GPR
;;;   fcvt.d.s  rd rs1 rm       -> 两边都是 FPR
;;;   fmv.x.w   rd rs1          -> rd=GPR, rs1=FPR
;;;   fmv.w.x   rd rs1          -> rd=FPR, rs1=GPR
;;;
;;; 所以按助记符族给出唯一表；表里没有的 FP 指令直接报错，
;;; 绝不把 FPR 静默当 GPR 编码。

(require racket/list
         racket/string
         (only-in "../../../riscv-asm/generated/lib/info/struct.rkt"
                  instruction-info-name
                  instruction-info-extension))

(provide operand-token-class
         fpr-tokens-for)

;; 这些扩展里的寄存器操作数需要 FPR 规则。
(define fp-extensions
  '(rv_f rv_d rv_q rv_h
    rv_f_zfa rv_d_zfa rv_q_zfa rv_zfh_zfa))

;; rv_f 里只读写 CSR、操作数是 GPR 的指令。
(define fp-gpr-only
  '(frcsr frrm frflags fscsr fsrm fsflags fsrmi fsflagsi))

;; FP 助记符全部以 f 开头；fence / fence.i / fence.tso 是例外。
(define (fp-mnemonic? s)
  (and (string-prefix? s "f")
       (not (string-prefix? s "fence"))))

;; 整数侧 token；fcvt.* 用它判断哪一边是 GPR。
(define fcvt-int-tokens '("w" "wu" "l" "lu"))

(define (any-prefix? s pres)
  (for/or ([p (in-list pres)]) (string-prefix? s p)))

(define (fcvt-fpr-tokens s)
  ;; s = "fcvt.<dst>.<src>"。dst 是整数 -> 只读 rs1；src 是整数 -> 只写 rd。
  (define parts (string-split s "."))
  (when (< (length parts) 3)
    (error 'encode-instruction "无法解析 fcvt 助记符：~a" s))
  (define dst (list-ref parts 1))
  (define src (list-ref parts 2))
  (cond
    [(member dst fcvt-int-tokens) '("rs1")]
    [(member src fcvt-int-tokens) '("rd")]
    [else '("rd" "rs1")]))

(define (fpr-tokens-for name ext)
  (define s (symbol->string name))
  (and (fp-mnemonic? s)
       (cond
         [(memq name fp-gpr-only) '()]
           ;; load：rd 是 FPR
           [(any-prefix? s '("flw" "fld" "flh" "flq")) '("rd")]
           ;; store：rs2 是 FPR
           [(any-prefix? s '("fsw" "fsd" "fsh" "fsq")) '("rs2")]
           ;; 融合乘加：四个操作数全 FPR
           [(any-prefix? s '("fmadd" "fmsub" "fnmadd" "fnmsub"))
            '("rd" "rs1" "rs2" "rs3")]
           ;; 三操作数全 FPR
           [(any-prefix? s '("fadd" "fsub" "fmul" "fdiv"
                             "fmin" "fmax" "fsgnj" "fsgnjn" "fsgnjx"))
            '("rd" "rs1" "rs2")]
           ;; 二操作数全 FPR
           [(any-prefix? s '("fsqrt" "fabs" "fneg" "fround"))
            '("rd" "rs1")]
           ;; 比较：rd 是 GPR，两个源是 FPR
           [(any-prefix? s '("feq" "flt" "fle")) '("rs1" "rs2")]
           ;; fclass：rd 是 GPR
           [(string-prefix? s "fclass") '("rs1")]
           ;; fcvtmod.w.d（Zfa）：rd 是 GPR
           [(string-prefix? s "fcvtmod") '("rs1")]
           [(string-prefix? s "fcvt") (fcvt-fpr-tokens s)]
           ;; Zfa 的 64 位跨寄存器对 move：
           ;;   fmvh.x.d rd(GPR), rs1(FPR)
           ;;   fmvp.d.x rd(FPR), rs1(GPR), rs2(GPR)
           [(string-prefix? s "fmvh.x.") '("rs1")]
           [(string-prefix? s "fmvp.") '("rd")]
           ;; fmv.x.*：rd 是 GPR；fmv.*.x：rd 是 FPR；fmv.s/fmv.d：两边 FPR
           [(string-prefix? s "fmv.x.") '("rs1")]
           [(string-suffix? s ".x") '("rd")]
           [(string-prefix? s "fmv.") '("rd" "rs1")]
           ;; Zfa 常量装载：rd 是 FPR
           [(string-prefix? s "fli.") '("rd")]
           [else
            (error 'encode-instruction
                   "没有 ~a 的 FPR 操作数规则（扩展 ~a）；请补 regclass.rkt"
                   name ext)])))

;; token -> 'plain | 'fpr | 'rm | 'csr | 'zimm5
(define (operand-token-class info token)
  (cond
    [(string=? token "rm") 'rm]
    [(string=? token "csr") 'csr]
    [(string=? token "zimm5") 'zimm5]
    [else
     (define fps (fpr-tokens-for (instruction-info-name info)
                                 (instruction-info-extension info)))
     (cond
       [(and fps (member token fps)) 'fpr]
       [else 'plain])]))

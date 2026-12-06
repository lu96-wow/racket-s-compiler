#lang racket
;;; tools/instruction-effects/tables.rkt
;;;
;;; 手写语义表：只放“操作数名/扩展/助记符 -> 角色”的事实。
;;; 这里不做遍历、不产生 effect；遍历在 resolve/roles/lower 层。
;;;
;;; 改规则优先改这个文件。每张表都尽量小，并且只回答一个问题。

(require racket/list
         racket/string)

(provide destination-tokens
         pair-tokens
         single-gpr-tokens
         source-gpr-tokens
         source-pair-tokens
         source-vector-tokens
         read-write-tokens
         recognized-destination-token?
         recognized-source-token?
         fli-rs1-immediate?
         fp-source-is-gpr?
         vector-source-is-fpr?
         vector-frm-read?
         fixed-vector-read-group-size
         unbound-form-names
         fp-extension?
         vector-extension?
         fp-gpr-destination?
         csr-always-names
         csr-rs1-nonzero-names
         csr-zimm-nonzero-names
         csr-zimm-always-names
         csr-fixed-table
         csr-vset-names
         csr-ssp-names
         fixed-vector-write-group-size)

;; ---------------------------------------------------------------------------
;; 目的 token
;; ---------------------------------------------------------------------------

(define destination-tokens
  '("rd" "rd_p" "rd_n0" "rd_n2" "rd_e" "rd_n0_e" "rd_p_e"
    "rd_rs1_n0" "rd_rs1_p" "vd"))

(define pair-tokens '("rd_e" "rd_n0_e" "rd_p_e"))

(define single-gpr-tokens
  '("rd" "rd_p" "rd_n0" "rd_n2" "rd_rs1_n0" "rd_rs1_p"))

(define (recognized-destination-token? token)
  (and (member token destination-tokens) #t))

(define (recognized-source-token? token)
  (and (or (member token source-gpr-tokens)
           (member token source-pair-tokens)
           (member token source-vector-tokens)
           (member token read-write-tokens))
       #t))

;; ---------------------------------------------------------------------------
;; 源 token
;; ---------------------------------------------------------------------------

;; 这些 token 都是 GPR 源；rs2_p / c_rs2 在 FP 压缩存储里是 FPR。
(define source-gpr-tokens
  '("rs1" "rs2" "rs3" "rs1_p" "rs2_p" "rs1_n0" "c_rs1_n0"
    "c_rs2" "c_rs2_n0"))

;; 这些 token 是 GPR 寄存器对源。
(define source-pair-tokens '("rs2_e" "rs2_p_e" "c_rs2_e"))

;; 向量源。
(define source-vector-tokens '("vs1" "vs2" "vs3"))

;; 读改写同一寄存器。
(define read-write-tokens '("rd_rs1_n0" "rd_rs1_p"))

;; ---------------------------------------------------------------------------
;; 表层操作数不按 instruction-info token 一一绑定的形态
;; ---------------------------------------------------------------------------

;; fence/fence.tso/fence.i 的 rd/rs1 是保留字段；c.nop 的 c_nzimm6 不是寄存器。
(define unbound-form-names
  '(fence fence.tso fence.i c.nop))

;; ---------------------------------------------------------------------------
;; 寄存器类
;; ---------------------------------------------------------------------------

(define (fp-extension? e)
  (define s (symbol->string e))
  (and (not (memq e '(rv_i rv_zifencei)))
       (or (memq e '(rv32_c_f rv_c_d rv32_d_zfa))
           (string-prefix? s "rv_f")
           (string-prefix? s "rv_d")
           (string-prefix? s "rv_q")
           (string-prefix? s "rv_zfh")
           (string-prefix? s "rv_zfbfmin")
           (string-prefix? s "rv64_f")
           (string-prefix? s "rv64_d")
           (string-prefix? s "rv64_q")
           (string-prefix? s "rv64_zfh"))))

(define (vector-extension? e)
  (or (memq e '(rv_v rv_v_aliases))
      (string-prefix? (symbol->string e) "rv_zv")))

;; FP 扩展里仍然写 GPR 的 rd 指令。
(define (fp-gpr-destination? name)
  (define s (symbol->string name))
  (or (string-prefix? s "fclass.")
      (string-prefix? s "fcvt.w.")
      (string-prefix? s "fcvt.wu.")
      (string-prefix? s "fcvt.l.")
      (string-prefix? s "fcvt.lu.")
      (string-prefix? s "fcvtmod.w.")
      (string-prefix? s "feq.")
      (string-prefix? s "fle.")
      (string-prefix? s "flt.")
      (string-prefix? s "fleq.")
      (string-prefix? s "fltq.")
      (string-prefix? s "fmv.x.")
      (string-prefix? s "fmvh.x.")
      (member s '("frcsr" "frflags" "frrm"
                  "fscsr" "fsflags" "fsflagsi" "fsrm" "fsrmi"))))

;; ---------------------------------------------------------------------------
;; 源寄存器类别例外
;; ---------------------------------------------------------------------------

;; fli.* 的 rs1 是浮点常量表索引，不是寄存器。
(define (fli-rs1-immediate? name)
  (string-prefix? (symbol->string name) "fli."))

;; FP 扩展里哪些 rs1/rs2 是 GPR。
(define (fp-source-is-gpr? name token)
  (define s (symbol->string name))
  (case token
    [("rs1")
     (or (member name '(flw fld flq flh
                        fsw fsd fsq fsh
                        fscsr fsrm fsflags))
         (regexp-match? #rx"^fcvt[.][sdqh][.](w|wu|l|lu)$" s)
         (regexp-match? #rx"^fmv[.][wsdqh][.][x]$" s)
         (string-prefix? s "fmvp."))]
    [("rs2")
     (string-prefix? s "fmvp.")]
    [else #f]))

;; 向量 FP 指令里 rs1 是 FPR（.vf / vfmv.s.f / vfmv.v.f / vfmerge.vfm）。
(define (vector-source-is-fpr? name token)
  (and (equal? token "rs1")
       (or (string-suffix? (symbol->string name) ".vf")
           (member name '(vfmv.s.f vfmv.v.f vfmerge.vfm)))))

;; 向量 FP 指令里读取 frm CSR 的名单。
;; 只列 LLVM 在 RISCVInstrInfoV.td / RISCVInstrInfoZvfbf.td 里
;; 标了 Uses = [FRM, VL, VTYPE] 的指令。
(define vector-frm-read-names
  '(;; single-width add/sub
    vfadd.vv vfadd.vf
    vfsub.vv vfsub.vf
    vfrsub.vf
    ;; widening add/sub
    vfwadd.vv vfwadd.vf vfwadd.wv vfwadd.wf
    vfwsub.vv vfwsub.vf vfwsub.wv vfwsub.wf
    ;; mul/div
    vfmul.vv vfmul.vf
    vfdiv.vv vfdiv.vf
    vfrdiv.vf
    vfwmul.vv vfwmul.vf
    ;; single-width FMA
    vfmacc.vv vfmacc.vf
    vfnmacc.vv vfnmacc.vf
    vfmsac.vv vfmsac.vf
    vfnmsac.vv vfnmsac.vf
    vfmadd.vv vfmadd.vf
    vfnmadd.vv vfnmadd.vf
    vfmsub.vv vfmsub.vf
    vfnmsub.vv vfnmsub.vf
    ;; widening FMA
    vfwmacc.vv vfwmacc.vf
    vfwnmacc.vv vfwnmacc.vf
    vfwmsac.vv vfwmsac.vf
    vfwnmsac.vv vfwnmsac.vf
    ;; sqrt / reciprocal estimate
    vfsqrt.v vfrec7.v
    ;; conversions: only the dynamic-rounding variants
    vfcvt.xu.f.v vfcvt.x.f.v
    vfcvt.f.xu.v vfcvt.f.x.v
    vfwcvt.xu.f.v vfwcvt.x.f.v
    vfwcvt.f.xu.v vfwcvt.f.x.v vfwcvt.f.f.v
    vfncvt.xu.f.w vfncvt.x.f.w
    vfncvt.f.xu.w vfncvt.f.x.w vfncvt.f.f.w
    vfncvtbf16.f.f.w
    ;; reductions: ordered/unordered sums
    vfredosum.vs vfredusum.vs
    vfwredosum.vs vfwredusum.vs
    ;; BF16 widening FMA
    vfwmaccbf16.vv vfwmaccbf16.vf))

(define (vector-frm-read? name)
  (and (memq name vector-frm-read-names) #t))

;; 向量源的固定组大小；#f 表示用 LMUL。
(define (fixed-vector-read-group-size name token)
  (define s (symbol->string name))
  (cond
    [(and (equal? token "vs3") (member name '(vsm.v vse1.v))) 1]
    [(and (equal? token "vs3")
          (regexp-match #rx"^vs([1248])r[.]v$" s))
     => (lambda (m) (string->number (cadr m)))]
    [(and (equal? token "vs2")
          (regexp-match #rx"^vmv([1248])r[.]v$" s))
     => (lambda (m) (string->number (cadr m)))]
    [(member name '(vfmv.f.s vmv.x.s vfirst.m vcpop.m vpopc.m)) 1]
    [else #f]))

;; ---------------------------------------------------------------------------
;; CSR 写规则
;; ---------------------------------------------------------------------------

(define csr-always-names '(csrrw csrw))
(define csr-rs1-nonzero-names '(csrrs csrrc csrs csrc))
(define csr-zimm-nonzero-names '(csrrsi csrrci csrsi csrci))
(define csr-zimm-always-names '(csrrwi csrwi))

;; 没有 csr 操作数、CSR 地址由助记符固定的指令。
(define csr-fixed-table
  (hash 'fscsr 'fcsr
        'fsrm 'frm
        'fsrmi 'frm
        'fsflags 'fflags
        'fsflagsi 'fflags))

(define csr-vset-names '(vsetvli vsetvl vsetivli))
(define csr-ssp-names
  '(sspush.x1 sspush.x5 sspopchk.x1 sspopchk.x5
    c.sspush.x1 c.sspopchk.x5
    ;; Zcmop aliases: c.mop.1 = c.sspush ra, c.mop.5 = c.sspopchk t0
    c.mop.1 c.mop.5))

;; ---------------------------------------------------------------------------
;; 向量组大小
;; ---------------------------------------------------------------------------

;; 整寄存器 load/store、vmvNr.v、mask load 的组大小由助记符固定。
;; 其他 vd 的组大小来自运行时 LMUL，由 #:lmul 参数给出。
(define (fixed-vector-write-group-size name)
  (define s (symbol->string name))
  (cond
    [(regexp-match #rx"^vl([1248])r" s) => (lambda (m) (string->number (cadr m)))]
    [(regexp-match #rx"^vmv([1248])r\\.v$" s) => (lambda (m) (string->number (cadr m)))]
    [(member name '(vlm.v vle1.v)) 1]
    [else #f]))

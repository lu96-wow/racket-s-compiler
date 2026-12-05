#lang racket
;;; tools/instruction-effects/tables.rkt
;;;
;;; 手写语义表：只放“操作数名/扩展/助记符 -> 角色”的事实。
;;; 这里不做遍历、不产生 effect；遍历在 resolve/roles/writes 层。
;;;
;;; 改规则优先改这个文件。每张表都尽量小，并且只回答一个问题。

(require racket/list
         racket/string)

(provide destination-tokens
         pair-tokens
         single-gpr-tokens
         recognized-destination-token?
         no-write-names
         implicit-no-gpr-names
         fp-extension?
         vector-extension?
         fp-rd-gpr?
         csr-always-names
         csr-rs1-nonzero-names
         csr-zimm-nonzero-names
         csr-zimm-always-names
         csr-fixed-table
         csr-vset-names
         csr-ssp-names
         fixed-vector-group-size)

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

;; ---------------------------------------------------------------------------
;; 完全不写 GPR 的形态
;; ---------------------------------------------------------------------------

;; fence/fence.tso/fence.i 的 rd/rs1 是保留字段；c.nop 的 c_nzimm6 不是寄存器。
(define no-write-names
  '(fence fence.tso fence.i c.nop))

;; 有寄存器语义，但不写 GPR 的指令。
(define implicit-no-gpr-names
  '(c.j c.jr j jr lpad
    c.mop.N c.mop.1 c.mop.3 c.mop.5 c.mop.7
    c.mop.9 c.mop.11 c.mop.13 c.mop.15
    c.sspush.x1 c.sspopchk.x5
    sspush.x1 sspush.x5 sspopchk.x1 sspopchk.x5))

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
(define (fp-rd-gpr? name)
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
    c.sspush.x1 c.sspopchk.x5))

;; ---------------------------------------------------------------------------
;; 向量组大小
;; ---------------------------------------------------------------------------

;; 整寄存器 load/store、vmvNr.v、mask load 的组大小由助记符固定。
;; 其他 vd 的组大小来自运行时 LMUL，由 #:lmul 参数给出。
(define (fixed-vector-group-size name)
  (define s (symbol->string name))
  (cond
    [(regexp-match #rx"^vl([1248])r" s) => (lambda (m) (string->number (cadr m)))]
    [(regexp-match #rx"^vmv([1248])r\\.v$" s) => (lambda (m) (string->number (cadr m)))]
    [(member name '(vlm.v vle1.v)) 1]
    [else #f]))

;;; ==================================================================
;;;  PLDY —— 源泉「批量打印」+ 导出后自动合并成一个 PDF
;;;
;;;  源泉原对话框、原选项、原行为 100% 不变（直接调用源泉的 BPT），
;;;  只是打印完自动把这次新出的 PDF 合并成一个多页 PDF。
;;;
;;;  命令：
;;;    PLDY   源泉批量打印 → 自动合并成一个 PDF（快捷键 pldy）
;;;    PLDYB  源泉批量打印（原样，不合并）
;;;    PLDYM  手动：选一个目录，把它里面的 PDF 合并成一个
;;; ==================================================================

(vl-load-com)

;; ------------------------------------------------------------------
;;  基础
;; ------------------------------------------------------------------
(defun pldy:msg (m) (princ (strcat "\n[PLDY] " m)))
(defun pldy:err (m) (princ (strcat "\n[PLDY] ! " m)))
(defun pldy:str (x) (if x (vl-princ-to-string x) ""))

(defun pldy:fso ()
  (if (or (null *pldy:fso*) (vl-catch-all-error-p *pldy:fso*))
    (setq *pldy:fso* (vl-catch-all-apply 'vlax-create-object (list "Scripting.FileSystemObject")))
  )
  (if (vl-catch-all-error-p *pldy:fso*) nil *pldy:fso*)
)

;; FSO 返回整数 -1 / 0，不是 :vlax-true
(defun pldy:vbtrue (r)
  (cond ((null r) nil)
        ((numberp r) (/= r 0))
        ((= r :vlax-true) T)
        (T nil)
  )
)

(defun pldy:dirp (d / f)
  (if (and d (= (type d) 'STR) (> (strlen d) 0) (setq f (pldy:fso)))
    (pldy:vbtrue (vl-catch-all-apply 'vlax-invoke-method (list f "FolderExists" d)))
    nil
  )
)

(defun pldy:filep (p / f)
  (if (and p (= (type p) 'STR) (> (strlen p) 0) (setq f (pldy:fso)))
    (pldy:vbtrue (vl-catch-all-apply 'vlax-invoke-method (list f "FileExists" p)))
    nil
  )
)

;; 文件大小（不存在返回 0）
(defun pldy:fsize (f / r)
  (if (pldy:filep f)
    (progn
      (setq r (vl-catch-all-apply 'vl-file-size (list f)))
      (if (or (vl-catch-all-error-p r) (null r)) 0 r)
    )
    0
  )
)

;; 忙等（毫秒级，够用就行）
(defun pldy:spin (n / i)
  (setq i 0)
  (while (< i n) (setq i (1+ i)))
)

;; 等文件落地：刚写完的 PDF 有时 Windows 还没来得及索引
(defun pldy:waitfile (f / i ok)
  (setq i 0 ok nil)
  (while (and (< i 15) (not ok))
    (if (> (pldy:fsize f) 0) (setq ok T) (progn (setq i (1+ i)) (pldy:spin 1200000)))
  )
  ok
)

(defun pldy:sep (d) (if (wcmatch d "*[\\/]") "" "\\"))
;; 去掉 "名字|大小|时间" 这类后缀，Windows 文件名本身不可能含 |
(defun pldy:strip (s / p)
  (setq p (if (= (type s) 'STR) (vl-string-search "|" s) nil))
  (if p (substr s 1 p) s)
)
;; 目录分隔符统一成反斜杠，去掉尾部多余斜杠（盘根保留）
(defun pldy:normdir (d / s)
  (setq s (if (= (type d) 'STR) d ""))
  (while (vl-string-search "/" s) (setq s (vl-string-subst "\\" "/" s)))
  (while (and (> (strlen s) 3) (wcmatch s "*[\\/]")) (setq s (substr s 1 (1- (strlen s)))))
  s
)
(defun pldy:full (d x / s)
  (setq s (pldy:normdir d))
  (if (wcmatch s "*[\\/]") (strcat s (pldy:strip x)) (strcat s "\\" (pldy:strip x)))
)

;; 时间戳 YYYYMMDD_HHMMSS（edtime 里 MO 才是月，MM 是分）
(defun pldy:stamp ( / s c)
  (setq s (vl-catch-all-apply 'menucmd (list "M=$(edtime,$(getvar,date),YYYYMODD_HHMMSS)")))
  (if (and (not (vl-catch-all-error-p s)) (= (type s) 'STR) (> (strlen s) 10))
    s
    (progn
      (setq c (rtos (getvar "CDATE") 2 6))
      (while (vl-string-search "." c) (setq c (vl-string-subst "" "." c)))
      (if (< (strlen c) 14) "00000000_000000" (strcat (substr c 1 8) "_" (substr c 9 6)))
    )
  )
)

;; vl-file-systime -> (年 月 日 星期 时 分 秒 毫秒)，转成可比较的数值
;; vl-file-systime 的字段顺序在不同版本里日/星期会互换，
;; 实测本机返回 (2026 11 0 29 11 27 45 618)：第3项是星期(0=周日)、第4项才是日。
;; 用"谁像日期(>7)谁当日"的规则判断，避免把当月任意文件都算成新增。
(defun pldy:tkey (l / y mo a b d h mi se)
  (if (and l (listp l) (>= (length l) 7))
    (progn
      (setq y (nth 0 l) mo (nth 1 l) a (nth 2 l) b (nth 3 l)
            h (nth 4 l) mi (nth 5 l) se (nth 6 l))
      (cond
        ((and (numberp b) (> b 7)) (setq d b))
        ((and (numberp a) (> a 7)) (setq d a))
        (T (setq d (max (if (numberp a) a 0) (if (numberp b) b 0))))
      )
      (+ (* (float y) 10000000000.0)
         (* (float mo) 100000000.0)
         (* (float d) 1000000.0)
         (* (float h) 10000.0)
         (* (float mi) 100.0)
         (float se)
      )
    )
    0.0
  )
)

(defun pldy:mtime (f / r)
  (setq r (vl-catch-all-apply 'vl-file-systime (list f)))
  (if (vl-catch-all-error-p r) 0.0 (pldy:tkey r))
)

;; 目录下的 PDF（排除本插件自己生成的 *_合并_*.pdf）
(defun pldy:listpdf (d / r out x)
  (setq out nil)
  (if (pldy:dirp d)
    (progn
      (setq r (vl-catch-all-apply 'vl-directory-files (list d "*.pdf" 1)))
      (if (not (vl-catch-all-error-p r))
        (foreach x r
          (if (not (wcmatch (strcase x) "*_合并_*.PDF"))
            (setq out (cons x out))
          )
        )
      )
    )
  )
  (reverse out)
)

;; 目录里修改时间 >= t0 的 PDF
(defun pldy:since (d t0 / out x)
  (setq out nil)
  (foreach x (pldy:listpdf d)
    (if (>= (pldy:mtime (pldy:full d x)) t0) (setq out (cons x out)))
  )
  (reverse out)
)

;; 目录快照：每个文件一条 "名字|大小|时间"，用来精确判断"这次真正新出/被覆盖的"
(defun pldy:snapdir (d / out x f)
  (setq out nil)
  (if (pldy:dirp d)
    (foreach x (pldy:listpdf d)
      (setq f (pldy:full d x))
      (setq out (cons (strcat x "|" (itoa (pldy:fsize f)) "|" (rtos (pldy:mtime f) 2 0)) out))
    )
  )
  (reverse out)
)

;; 快照差集：新快照里有、旧快照里没有的（同名但大小/时间变了也算）
(defun pldy:diff (old new / out x)
  (setq out nil)
  (foreach x new
    (if (not (member x old)) (setq out (cons x out)))
  )
  (reverse out)
)

;; 合并成功后清掉单页，只留合并好的那一个
;; 从 "名字|大小|时间" 里取出文件名
(defun pldy:entry-name (s / p)
  (setq p (if (= (type s) 'STR) (vl-string-search "|" s) nil))
  (if p (substr s 1 p) s)
)

;; 删单页：带重试，防止刚打印完的 PDF 还被句柄占用
(defun pldy:clean (dir names / n x f k)
  (setq n 0)
  (foreach x names
    (setq f (pldy:full dir x))
    (if (pldy:filep f)
      (progn
        (vl-catch-all-apply 'vl-file-delete (list f))
        (setq k 0)
        (while (and (pldy:filep f) (< k 25))
          (setq k (1+ k))
          (pldy:spin 1500000)
          (vl-catch-all-apply 'vl-file-delete (list f))
        )
        (if (not (pldy:filep f)) (setq n (1+ n)))
      )
    )
  )
  n
)

;; 兜底：传进来的哪怕是 "名字|大小|时间" 这种快照条目，也先还原成文件名
(defun pldy:sorted (names d / out)
  (setq out (vl-sort (mapcar 'pldy:entry-name names) '(lambda (a b) (< (strcase a) (strcase b)))))
  (mapcar '(lambda (x) (pldy:full d x)) out)
)

;; ------------------------------------------------------------------
;;  配置（记住上次的导出目录）
;; ------------------------------------------------------------------
(defun pldy:cfgfile ( / d)
  (setq d (strcat (getenv "APPDATA") "\\PLDY"))
  (if (not (pldy:dirp d)) (vl-catch-all-apply 'vl-mkdir (list d)))
  (strcat d "\\pldy.ini")
)

(defun pldy:cfgget (k / f ln out)
  (setq out nil)
  (setq f (open (pldy:cfgfile) "r"))
  (if f
    (progn
      (while (setq ln (read-line f))
        (if (and (> (strlen ln) (strlen k))
                 (= (strcase (substr ln 1 (strlen k))) (strcase k))
                 (= (substr ln (1+ (strlen k)) 1) "="))
          (setq out (substr ln (+ 2 (strlen k))))
        )
      )
      (close f)
    )
  )
  out
)

(defun pldy:cfgput (k v / f ln out line)
  (setq line (strcat k "=" v))
  (setq out nil)
  (setq f (open (pldy:cfgfile) "r"))
  (if f
    (progn
      (while (setq ln (read-line f))
        (if (not (and (> (strlen ln) (strlen k))
                      (= (strcase (substr ln 1 (strlen k))) (strcase k))
                      (= (substr ln (1+ (strlen k)) 1) "=")))
          (setq out (cons ln out))
        )
      )
      (close f)
    )
  )
  (setq out (reverse out))
  (setq out (append out (list line)))
  (setq f (open (pldy:cfgfile) "w"))
  (if f (progn (foreach ln out (write-line ln f)) (close f)))
  v
)

;; ------------------------------------------------------------------
;;  候选目录
;; ------------------------------------------------------------------
(defun pldy:candirs ( / out d)
  (setq out nil)
  (setq d (pldy:cfgget "EXPORTDIR"))
  (if (pldy:dirp d) (setq out (cons d out)))
  (setq d (getvar "DWGPREFIX"))
  (if (pldy:dirp d) (setq out (cons d out)))
  (setq d (strcat (getenv "USERPROFILE") "\\Desktop"))
  (if (pldy:dirp d) (setq out (cons d out)))
  (setq d (strcat (getenv "USERPROFILE") "\\Documents"))
  (if (pldy:dirp d) (setq out (cons d out)))
  (reverse out)
)

;; ------------------------------------------------------------------
;;  合并器
;; ------------------------------------------------------------------
(defun pldy:ps1 ( / f d)
  ;; 1) 上次记住的位置
  (setq f (pldy:cfgget "MERGEPATH"))
  (if (not (pldy:filep f)) (setq f nil))
  ;; 2) 支持路径里
  (if (null f) (setq f (findfile "pldy-merge.ps1")))
  ;; 3) 桌面的 PLDY批量打印 文件夹
  (if (null f)
    (progn
      (setq d (strcat (getenv "USERPROFILE") "\\Desktop\\PLDY批量打印"))
      (if (pldy:filep (strcat d "\\pldy-merge.ps1")) (setq f (strcat d "\\pldy-merge.ps1")))
    )
  )
  ;; 4) 图纸目录
  (if (null f)
    (progn
      (setq d (getvar "DWGPREFIX"))
      (if (pldy:filep (strcat d "pldy-merge.ps1")) (setq f (strcat d "pldy-merge.ps1")))
    )
  )
  ;; 5) 让用户指一次，然后记住
  (if (null f)
    (setq f (getfiled "找不到 pldy-merge.ps1，请指定它的位置（只问这一次）" "pldy-merge.ps1" "ps1" 0))
  )
  (if (and f (pldy:filep f)) (pldy:cfgput "MERGEPATH" f))
  f
)

(defun pldy:merge (files out / ps1 ps1sh lstf logf batf bf tl f x cmd sh rc)
  ;; 最后一道闸：任何进来的路径都先剥掉 | 后缀、统一反斜杠
  ;; AutoLISP 没有 vl-filename-filename，用 base + extension 拼回原名（含扩展名）
  (setq files (mapcar '(lambda (x) (pldy:full (vl-filename-directory x) (strcat (vl-filename-base x) (vl-filename-extension x)))) files))
  (setq out (pldy:full (vl-filename-directory out) (strcat (vl-filename-base out) (vl-filename-extension out))))
  (cond
    ((null files) (pldy:err "没有要合并的文件") nil)
    ((= (length files) 1)
     (vl-catch-all-apply 'vl-file-copy (list (car files) out))
     (pldy:filep out)
    )
    (T
     (setq ps1 (pldy:ps1))
        (setq ps1sh (strcat (getenv "SystemRoot") "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"))
        (if (not (pldy:filep ps1sh)) (setq ps1sh "powershell.exe"))
     (cond
       ((null ps1) (pldy:err "找不到合并器 pldy-merge.ps1") nil)
       (T
        (setq lstf (strcat (getenv "TEMP") "\\_pldy_list.txt"))
        (setq logf (strcat (getenv "TEMP") "\\_pldy_merge.log"))
        (setq tl logf)
        (setq f (open lstf "w"))
        (cond
          ((null f) (pldy:err "无法写临时清单文件") nil)
          (T
           (write-line (strcat "OUT=" out) f)
           (foreach x files (write-line x f))
           (close f)
           (setq sh (vl-catch-all-apply 'vlax-create-object (list "WScript.Shell")))
           (cond
             ((vl-catch-all-error-p sh) (pldy:err "无法创建 WScript.Shell") nil)
             (T
              ;; 走 .cmd 批处理，彻底避开 "cmd /c ""..." 的双引号陷阱
              (setq batf (strcat (getenv "TEMP") "\\_pldy_merge.cmd"))
              (setq bf (open batf "w"))
              (if (null bf)
                (progn (pldy:err "无法写临时批处理") nil)
                (progn
                  (write-line "@echo off" bf)
                  (write-line (strcat "\"" ps1sh "\" -NoProfile -ExecutionPolicy Bypass -File \"" ps1 "\" -List \"" lstf "\" > \"" logf "\" 2>&1") bf)
                  (close bf)
                  (setq rc (vl-catch-all-apply 'vlax-invoke (list sh 'Run batf 0 :vlax-true)))
                  (vl-catch-all-apply 'vlax-release-object (list sh))
                  (vl-file-delete lstf)
                  ;; 以"输出文件真的生成了且不是空壳"为准，不只看退出码
                  (if (and (pldy:waitfile out) (> (pldy:fsize out) 800))
                    T
                    (progn
                      (pldy:err (strcat "合并没成功（返回码 " (pldy:str rc) "），单页一个都没删。日志: " tl))
                      nil
                    )
                  )
                )
              )
             )
           )
          )
        )
       )
     )
    )
  )
)

;; 合并某个目录里"本次新增"的 PDF，成功返回输出路径
(defun pldy:merge-dir (dir names / files out base k)
  (setq files (pldy:sorted names dir))
  (setq base (vl-filename-base (getvar "DWGNAME")))
  (if (or (null base) (= base "")) (setq base "PLDY"))
  (setq sfx (pldy:o "SUFFIX"))
  (if (null sfx) (setq sfx ""))
  (setq out (pldy:full dir (strcat base "_合并_" (pldy:stamp) sfx ".pdf")))
  ;; 极少数情况 diesel 时间戳会滞后，撞名就加序号，绝不覆盖已有文件
  (setq k 1)
  (while (pldy:filep out)
    (setq k (1+ k))
    (setq out (pldy:full dir (strcat base "_合并_" (pldy:stamp) "_" (itoa k) ".pdf")))
  )
  (pldy:msg (strcat "发现 " (itoa (length files)) " 个 PDF，在 " dir))
  (if (pldy:merge files out) out nil)
)

;; ------------------------------------------------------------------
;;  合并后的收尾
;; ------------------------------------------------------------------
(defun pldy:done (out)
  (pldy:msg (strcat "√ 已合并成一个 PDF：" out))
  (pldy:msg "  完成，自己打开看即可")
)

;; ------------------------------------------------------------------
;;  主流程
;; ------------------------------------------------------------------
(defun pldy:run ( / mk t0 dirs d snap ch best bestn n out fb names f)
  (cond
    ((null c:BPT) (pldy:uirun))
    (T
     ;; 时间戳：给"用户手动指目录"那条兜底路用
     (setq mk (strcat (getenv "TEMP") "\\_pldy_mark.tmp"))
     (setq f (open mk "w"))
     (if (not f) (setq mk nil) (progn (write-line "mark" f) (close f)))
     (setq t0 (if mk (pldy:mtime mk) 0.0))
     (if (or (null t0) (< t0 10000000000.0)) (setq t0 1.0e30))

     ;; 打源泉对话框之前，先把候选目录的文件清单记下来
     (setq dirs (pldy:candirs))
     (setq snap nil)
     (foreach d dirs (setq snap (cons (cons d (pldy:snapdir d)) snap)))

     (pldy:msg "调出源泉批量打印（界面和源泉完全一样，选好图框点确定）...")
     (pldy:mute-pdf)
     (vl-catch-all-apply 'c:BPT nil)
     (pldy:unmute-pdf)

     ;; 打完再拍一次，只认"这次变了/新出现的"文件
     (setq best nil bestn 0)
     (foreach d dirs
       (setq ch (pldy:diff (cdr (assoc d snap)) (pldy:snapdir d)))
       (setq n (length ch))
       (if (> n bestn) (setq bestn n best d))
     )

     (cond
       ;; 正常情况：找到这次新出的，合并 + 清掉单页
       ((and best (>= bestn 2))
        (setq names (mapcar (quote pldy:entry-name) (pldy:diff (cdr (assoc best snap)) (pldy:snapdir best))))
        (pldy:cfgput "EXPORTDIR" best)
        (pldy:msg (strcat "本次新导出 " (itoa bestn) " 张，在 " best))
        (setq out (pldy:merge-dir best names))
        (cond
          (out
           (progn
             (setq n (pldy:clean best names))
             (pldy:msg (strcat "已删掉 " (itoa n) "/" (itoa (length names)) " 个单页 PDF，只留合并好的一个"))
             (if (< n (length names)) (pldy:msg "  有单页没删掉（可能被别的软件占用），关掉 PDF 阅读器再删一次即可"))
           )
           (pldy:done out)
          )
          (T (pldy:err "合并失败，单页 PDF 都还在，可用 PLDYM 再合"))
        )
       )
       ;; 只出了一张
       ((and best (= bestn 1))
        (pldy:msg (strcat "只出了 1 张 PDF（" (pldy:entry-name (car (pldy:diff (cdr (assoc best snap)) (pldy:snapdir best)))) "），没有合并的必要"))
       )
       ;; 一个都没认出来：让用户指一次导出目录
       (T
        (pldy:msg "没在图纸目录/桌面/文档里发现这次新出的 PDF（源泉可能导出在别的文件夹）")
        (setq fb (getfiled "请选刚才导出目录里的任意一个 PDF（只需指一次，以后会记住）" "" "pdf" 0))
        (cond
          ((null fb) (pldy:err "已取消合并"))
          (T
           (setq d (vl-filename-directory fb))
           (setq names (pldy:since d t0))
           (if (< (length names) 2)
             (pldy:err "这个目录里没找到本次新出的 PDF，可能是打到打印机了")
             (progn
               (pldy:cfgput "EXPORTDIR" d)
               (setq out (pldy:merge-dir d names))
               (cond
                 (out
                  (pldy:msg (strcat "已删掉 " (itoa (pldy:clean d names)) "/" (itoa (length names)) " 个单页 PDF"))
                  (pldy:done out)
                 )
                 (T (pldy:err "合并失败，单页 PDF 都还在，可用 PLDYM 再合"))
               )
             )
           )
          )
        )
       )
     )
     (if (and mk (pldy:filep mk)) (vl-file-delete mk))
    )
  )
  (princ)
)

;; ------------------------------------------------------------------
;;  命令
;; ------------------------------------------------------------------
;; ------------------------------------------------------------------
;;  静音 PDF 打开：源泉打完会 ShellExecute 每一张单页，用改 ProgId 命令的办法挡住
;;  只在 c:BPT 期间生效，回来立刻还原；崩溃残留靠 pdfassoc.bak 自愈
;; ------------------------------------------------------------------
(defun pldy:sh ( / sh)
  (setq sh (vl-catch-all-apply 'vlax-create-object (list "WScript.Shell")))
  (if (vl-catch-all-error-p sh) nil sh)
)
(defun pldy:regread (k / sh v)
  (setq sh (pldy:sh))
  (if (null sh) nil
    (progn
      (setq v (vl-catch-all-apply 'vlax-invoke (list sh 'RegRead k)))
      (vl-catch-all-apply 'vlax-release-object (list sh))
      (if (vl-catch-all-error-p v) nil v)))
)
(defun pldy:regwrite (k v / sh r)
  (setq sh (pldy:sh))
  (if (null sh) nil
    (progn
      (setq r (vl-catch-all-apply 'vlax-invoke (list sh 'RegWrite k v "REG_SZ")))
      (vl-catch-all-apply 'vlax-release-object (list sh))
      (not (vl-catch-all-error-p r))))
)
(defun pldy:bakfile () (strcat (getenv "APPDATA") "\\PLDY\\pdfassoc.bak"))
(defun pldy:pdf-progid ( / p)
  (setq p (pldy:regread "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\FileExts\\.pdf\\UserChoice\\ProgId"))
  (if (or (null p) (= p "")) (setq p (pldy:regread "HKCU\\Software\\Classes\\.pdf\\")))
  (if (or (null p) (= p "")) (setq p (pldy:regread "HKCR\\.pdf\\")))
  p
)
(defun pldy:mute-pdf ( / id key cmd bak f)
  (setq id (pldy:pdf-progid))
  (if (or (null id) (= id ""))
    nil
    (progn
      (setq key (strcat "HKCU\\Software\\Classes\\" id "\\shell\\open\\command\\"))
      (setq cmd (pldy:regread key))
      (if (or (null cmd) (= cmd "")) (setq cmd (pldy:regread (strcat "HKCR\\" id "\\shell\\open\\command\\"))))
      (if (or (null cmd) (= cmd ""))
        nil
        (progn
          (setq bak (pldy:bakfile))
          (setq f (open bak "w"))
          (if f (progn (write-line id f) (write-line cmd f) (close f)))
          (pldy:regwrite key "cmd.exe /c exit")
          T)))))
(defun pldy:unmute-pdf ( / bak f id cmd line n)
  (setq bak (pldy:bakfile))
  (if (pldy:filep bak)
    (progn
      (setq f (open bak "r") id nil cmd nil n 0)
      (if f
        (progn
          (while (setq line (read-line f))
            (setq n (1+ n))
            (cond ((= n 1) (setq id line))
                  ((= n 2) (setq cmd line))
                  (T (setq cmd (strcat cmd "\n" line)))))
          (close f)))
      (vl-file-delete bak)
      (if (and id cmd)
        (pldy:regwrite (strcat "HKCU\\Software\\Classes\\" id "\\shell\\open\\command\\") cmd))
      T)
    nil)
)
(defun pldy:pad (i / s)
  (setq s (itoa i))
  (while (< (strlen s) 3) (setq s (strcat "0" s)))
  s
)

;; ==================================================================
;;  内置批量打印引擎（不需要源泉也能用）
;;  用 AutoCAD 自带的 DWG To PDF.pc3 逐张出图，再合并成一个 PDF
;; ==================================================================

(defun pldy:trim (s / )
  (if (not (= (type s) 'STR)) (setq s ""))
  (while (and (> (strlen s) 0) (= (substr s 1 1) " ")) (setq s (substr s 2)))
  (while (and (> (strlen s) 0) (= (substr s (strlen s) 1) " ")) (setq s (substr s 1 (1- (strlen s)))))
  s
)

(defun pldy:okp (x) (and x (not (vl-catch-all-error-p x))))

(defun pldy:emsg (x) (if (vl-catch-all-error-p x) (vl-catch-all-error-message x) ""))

(defun pldy:getp (o p) (if o (vl-catch-all-apply 'vlax-get-property (list o p)) nil))
(defun pldy:putp (o p v) (if o (vl-catch-all-apply 'vlax-put-property (list o p v)) nil))
(defun pldy:inv (o m a) (if o (vl-catch-all-apply 'vlax-invoke-method (cons o (cons m a))) nil))

(defun pldy:salist (x / )
  (if (= (type x) 'VARIANT) (setq x (vlax-variant-value x)))
  (if (= (type x) 'SAFEARRAY) (setq x (vlax-safearray->list x)))
  x
)

(defun pldy:bb (obj / r mn mx)
  (setq mn nil mx nil)
  (setq r (vl-catch-all-apply 'vla-GetBoundingBox (list obj 'mn 'mx)))
  (if (vl-catch-all-error-p r)
    nil
    (if (and mn mx)
      (progn
        (setq mn (pldy:salist mn) mx (pldy:salist mx))
        (if (and (listp mn) (listp mx))
          (list (car mn) (cadr mn) (car mx) (cadr mx))
        )
      )
    )
  )
)

(defun pldy:rectp (obj / bb w h ar a)
  (setq bb (pldy:bb obj))
  (if bb
    (progn
      (setq w (abs (- (nth 2 bb) (nth 0 bb))))
      (setq h (abs (- (nth 3 bb) (nth 1 bb))))
      (setq ar (* w h))
      (setq a (vl-catch-all-apply 'vla-get-Area (list obj)))
      (if (and (numberp a) (> ar 0.0) (< (/ (abs (- a ar)) ar) 0.02)) T nil)
    )
  )
)

(defun pldy:frm (obj lab / bb)
  (setq bb (pldy:bb obj))
  (if bb (list (nth 0 bb) (nth 1 bb) (nth 2 bb) (nth 3 bb) lab))
)

(defun pldy:kwm (name kw / s hit k)
  (setq hit nil)
  (if (= (type name) 'STR)
    (progn
      (setq s (strcase name))
      (foreach k kw
        (if (and (null hit) (= (type k) 'STR) (> (strlen k) 0) (wcmatch s (strcase k)))
          (setq hit T)
        )
      )
    )
  )
  hit
)

(defun pldy:kwlist ( / s out k lst)
  (setq s (pldy:cfgget "KW"))
  (if (or (null s) (= s ""))
    (setq s "图框,框,TK*,FRAME*,BORDER*,TITLE*,A0,A1,A2,A3,A4")
  )
  (setq lst nil)
  (while (setq k (vl-string-search "," s))
    (setq lst (cons (pldy:trim (substr s 1 k)) lst))
    (setq s (substr s (+ k 2)))
  )
  (setq lst (cons (pldy:trim s) lst))
  (setq out nil)
  (foreach k lst (if (and (> (strlen k) 0) (not (member k out))) (setq out (cons k out))))
  (reverse out)
)

(defun pldy:stdp (fr / w h lst p a b tol ok)
  (setq w (abs (- (nth 2 fr) (nth 0 fr))))
  (setq h (abs (- (nth 3 fr) (nth 1 fr))))
  (setq lst '((1189.0 841.0) (841.0 594.0) (594.0 420.0) (420.0 297.0) (297.0 210.0)
              (841.0 1189.0) (594.0 841.0) (420.0 594.0) (297.0 420.0) (210.0 297.0)))
  (setq tol 0.03 ok nil)
  (foreach p lst
    (setq a (car p) b (cadr p))
    (if (and (null ok) (> a 0.0) (> b 0.0)
             (< (/ (abs (- w a)) a) tol) (< (/ (abs (- h b)) b) tol))
      (setq ok T)
    )
  )
  ok
)

(defun pldy:samesz (a b / w1 h1 w2 h2)
  (setq w1 (abs (- (nth 2 a) (nth 0 a))) h1 (abs (- (nth 3 a) (nth 1 a))))
  (setq w2 (abs (- (nth 2 b) (nth 0 b))) h2 (abs (- (nth 3 b) (nth 1 b))))
  (and (> w1 0.0) (> h1 0.0)
       (< (/ (abs (- w1 w2)) (max w1 w2)) 0.02)
       (< (/ (abs (- h1 h2)) (max h1 h2)) 0.02))
)

;; 同尺寸成对的图框才算一组（家具图例、设备块会被滤掉）
(defun pldy:clust (frames / rest out g f x keep)
  (setq rest frames out nil)
  (while rest
    (setq f (car rest) g (list f) rest (cdr rest) keep nil)
    (foreach x rest
      (if (pldy:samesz f x)
        (setq g (cons x g))
        (setq keep (cons x keep))
      )
    )
    (setq rest (reverse keep))
    (if (>= (length g) 2) (setq out (append g out)))
  )
  (if out out nil)
)

(defun pldy:collect (ss kw uselayer raw / i n e d obj typ lay bn fr hits all frames std cl)
  (setq i 0 n (sslength ss) hits nil all nil)
  (while (< i n)
    (setq e (ssname ss i) d (entget e))
    (setq typ (cdr (assoc 0 d)) lay (cdr (assoc 8 d)) bn nil fr nil)
    (cond
      ((= typ "LWPOLYLINE")
       (setq obj (vlax-ename->vla-object e))
       (if (pldy:rectp obj) (setq fr (pldy:frm obj "多段线")))
      )
      ((= typ "INSERT")
       (setq obj (vlax-ename->vla-object e))
       (setq bn (cdr (assoc 2 d)))
       ;; 块参照全部收进 all，是否算"命中关键词"另算，交给后面的标准图幅筛选判断
       (setq fr (pldy:frm obj "块"))
        ;; 勾了「限定块名」就只收块名匹配 BLK / BLK2 的块
        (if (and fr (pldy:o "LIMBLOCK")
                 (not (pldy:kwm bn (list (pldy:o "BLK") (pldy:o "BLK2")))))
          (setq fr nil))
      )
    )
    ;; 勾了「限定图层」就只收图层名匹配 LAY / LAY2 的对象
    (if (and fr (pldy:o "LIMLAYER")
             (not (pldy:kwm lay (list (pldy:o "LAY") (pldy:o "LAY2")))))
      (setq fr nil))
    (if fr
      (progn
        (setq all (cons fr all))
        (if (or (pldy:kwm lay kw) (and bn (pldy:kwm bn kw))) (setq hits (cons fr hits)))
      )
    )
    (setq i (1+ i))
  )
  (cond
    ((null all) nil)
    (raw (if hits (append hits (vl-remove-if '(lambda (x) (member x hits)) all)) all))
    (T
     ;; 优先按标准图幅（A0~A4）从"全部"里挑，真正的图框块/矩形就是标准幅面；
     ;; 关键词命中只作兜底，避免把标题栏小块（如 217x134）误当图框
     (setq std (vl-remove-if-not 'pldy:stdp all))
     (cond
       (std (setq frames std))
       (hits (setq frames hits))
       (T (setq frames all))
     )
     (setq cl (pldy:clust frames))
     (if cl (setq frames cl))
     frames
    )
  )
)

;; 上到下、左到右
(defun pldy:sortf (lst / out x y)
  (vl-sort lst
    (function
      (lambda (a b)
        (setq y (abs (- (nth 1 a) (nth 1 b))))
        (if (> y 1.0)
          (> (nth 1 a) (nth 1 b))
          (< (nth 0 a) (nth 0 b))
        )
      )
    )
  )
)

(defun pldy:mdims (nm / i q s e w h)
  (if (setq i (vl-string-search "_x_" nm))
    (progn
      (setq q (1- i))
      (while (and (>= q 0)
                  (or (and (>= (- (ascii (substr nm (1+ q) 1)) 48) 0)
                          (<= (- (ascii (substr nm (1+ q) 1)) 48) 9))
                      (= (substr nm (1+ q) 1) ".")))
        (setq q (1- q))
      )
      (setq s (1+ q))
      (setq w (atof (substr nm (1+ s) (- i s))))
      (setq q (+ i 3) e q)
      (while (and (<= e (1- (strlen nm)))
                  (or (and (>= (- (ascii (substr nm (1+ e) 1)) 48) 0)
                          (<= (- (ascii (substr nm (1+ e) 1)) 48) 9))
                      (= (substr nm (1+ e) 1) ".")))
        (setq e (1+ e))
      )
      (setq h (atof (substr nm (1+ q) (- e q))))
      (if (and (> w 0.0) (> h 0.0)) (list w h))
    )
  )
)

(defun pldy:mnames (lay / r)
  (setq r (pldy:inv lay "GetCanonicalMediaNames" nil))
  (if (pldy:okp r) (pldy:salist r))
)

(defun pldy:bestmedia (lay w h / nms best bd nm d dims pw ph)
  (setq nms (pldy:mnames lay))
  (if (listp nms)
    (progn
      (setq best nil bd 1.0e30)
      (foreach nm nms
        (if (and (= (type nm) 'STR) (wcmatch (strcase nm) "*_MM*") (setq dims (pldy:mdims nm)))
          (progn
            (setq pw (car dims) ph (cadr dims))
            (setq d (+ (abs (- (max pw ph) (max w h)))
                       (abs (- (min pw ph) (min w h)))))
            (if (wcmatch (strcase nm) "*FULL_BLEED*") (setq d (+ d 10.0)))
            (if (< d bd) (setq bd d best nm))
          )
        )
      )
      (if best (cons best bd))
    )
  )
)

(defun pldy:needrot (nm w h / d pw ph)
  (setq d (pldy:mdims nm))
  (if d
    (progn
      (setq pw (car d) ph (cadr d))
      (if (> w h) (not (> pw ph)) (not (< pw ph)))
    )
    nil
  )
)

(defun pldy:pstate (lay / out k)
  (setq out nil)
  (foreach k '("ConfigName" "CanonicalMediaName" "PlotType" "PlotRotation"
               "CenterPlot" "PlotWithPlotStyles" "UseStandardScale"
               "CustomScaleNumerator" "CustomScaleDenominator" "PlotToFile"
               "StandardScale" "PaperUnits" "StyleSheet")
    (setq out (cons (cons k (pldy:getp lay k)) out))
  )
  out
)

(defun pldy:prestore (lay st / it v n d)
  (foreach it st
    (setq v (cdr it))
    (if (pldy:okp v) (pldy:putp lay (car it) v))
  )
  (setq n (cdr (assoc "CustomScaleNumerator" st)))
  (setq d (cdr (assoc "CustomScaleDenominator" st)))
  (if (not (numberp n)) (setq n 1.0))
  (if (not (numberp d)) (setq d 1.0))
  (if (<= d 0.0) (setq d 1.0))
  (pldy:inv lay "SetCustomScale" (list n d))
  T
)

(defun pldy:pc3try (lay nm / r)
  (if (pldy:putp lay "ConfigName" nm)
    (progn
      (setq r (pldy:getp lay "ConfigName"))
      (and (= (type r) 'STR) (= (strcase r) (strcase nm)))
    )
  )
)

(defun pldy:pc3name (lay / c cands got)
  (setq c (pldy:cfgget "PC3"))
  (if (and (= (type c) 'STR) (> (strlen c) 0) (pldy:pc3try lay c))
    c
    (progn
      (setq cands '("DWG To PDF.pc3"
                    "AutoCAD PDF (General Documentation).pc3"
                    "AutoCAD PDF (High Quality Print).pc3"
                    "AutoCAD PDF (Smallest File).pc3"
                    "AutoCAD PDF (Web and Mobile).pc3"))
      (setq got nil)
      (foreach c cands (if (and (null got) (pldy:pc3try lay c)) (setq got c)))
      got
    )
  )
)

(defun pldy:plotfile (pdf / doc plt r)
  (setq doc (vla-get-ActiveDocument (vlax-get-acad-object)))
  (setq plt (pldy:getp doc "Plot"))
  (if (not (pldy:okp plt))
    (progn (pldy:err "取不到 AutoCAD 的 Plot 对象，没法输出 PDF") nil)
    (progn
      (setq r (pldy:inv plt "PlotToFile" (list pdf)))
      (if (pldy:okp r)
        T
        (progn (pldy:err (strcat "输出 PDF 失败: " (pldy:emsg r))) nil)
      )
    )
  )
)

(defun pldy:modellay (doc / lays i n l found)
  (setq lays (pldy:getp doc "Layouts") found nil)
  (if (pldy:okp lays)
    (progn
      (setq n (pldy:getp lays "Count") i 0)
      (while (and (< i n) (null found))
        (setq l (pldy:inv lays "Item" (list i)))
        (if (and (pldy:okp l) (= (strcase (pldy:getp l "Name")) "MODEL"))
          (setq found l)
        )
        (setq i (1+ i))
      )
    )
  )
  found
)

(defun pldy:plotone (lay fr pdf / x1 y1 x2 y2 w h t1 m nm bd st ok)
  (setq x1 (nth 0 fr) y1 (nth 1 fr) x2 (nth 2 fr) y2 (nth 3 fr))
  (if (> x1 x2) (setq t1 x1 x1 x2 x2 t1))
  (if (> y1 y2) (setq t1 y1 y1 y2 y2 t1))
  (setq w (- x2 x1) h (- y2 y1))
  (if (or (<= w 0.0) (<= h 0.0))
    nil
    (progn
      (setq st (pldy:pstate lay))
      (if (null (pldy:pc3name lay)) (pldy:putp lay "ConfigName" "DWG To PDF.pc3"))
      (pldy:putp lay "PaperUnits" 1)
      (pldy:putp lay "PlotType" 4)
      (setq m (pldy:bestmedia lay w h))
      (cond
        (m
         (setq nm (car m) bd (cdr m))
         (pldy:putp lay "CanonicalMediaName" nm)
         (pldy:putp lay "PlotRotation" (if (pldy:needrot nm w h) 1 0))
        )
        (T (setq bd 1.0e30) (pldy:putp lay "PlotRotation" 0))
      )
      (pldy:inv lay "SetWindowToPlot" (list (pldy:pt2 x1 y1) (pldy:pt2 x2 y2)))
      (pldy:putp lay "CenterPlot" :vlax-true)
      (if (< bd 3.0)
        (progn
          (pldy:putp lay "UseStandardScale" :vlax-false)
          (pldy:inv lay "SetCustomScale" (list 1.0 1.0))
        )
        (progn
          (pldy:putp lay "UseStandardScale" :vlax-true)
          (pldy:putp lay "StandardScale" 0)
        )
      )
      (setq ok (pldy:plotfile pdf))
      (pldy:prestore lay st)
      (if ok (pldy:waitfile pdf) nil)
    )
  )
)

(defun pldy:stdrun ( / doc ml olay ss kw frames tmp dir base out n i fr pdf pdfs f k r)
  (pldy:msg "没检测到源泉，用内置批量打印（图框要是闭合矩形多段线或图框块）")
  (setq doc (vla-get-ActiveDocument (vlax-get-acad-object)))
  (setq dir (pldy:cfgget "OUTDIR"))
  (if (or (null dir) (= dir "") (not (pldy:dirp dir)))
    (setq dir (getvar "DWGPREFIX"))
  )
  (if (not (pldy:dirp dir)) (setq dir (getvar "DWGPREFIX")))
  (pldy:cfgput "OUTDIR" dir)

  (setq tmp (strcat (getenv "TEMP") "\\pldy_std"))
  (if (not (pldy:dirp tmp))
    (vl-catch-all-apply 'vl-mkdir (list tmp))
  )
  (if (not (pldy:dirp tmp)) (setq tmp dir))
  ;; 清掉上次没删掉的临时单页
  (foreach f (vl-directory-files tmp "*.pdf" 1)
    (vl-catch-all-apply 'vl-file-delete (list (pldy:full tmp f)))
  )

  (setq kw (pldy:kwlist))
  (setq ss (ssget "_X" (list (cons 410 (getvar "CTAB")))))
  (setq frames (if ss (pldy:collect ss kw T nil) nil))
  (if frames (pldy:oset "TAB" (getvar "CTAB")))
  (if (null frames)
    (progn
      (pldy:msg "自动没认到图框，请手动框选要打印的图框：")
      (setq ss (ssget))
      (if ss (setq frames (pldy:collect ss kw nil T)))
    )
  )
  (if (null frames)
    (pldy:err "没找到图框。图框需要是闭合矩形多段线，或是图框块（图层含 图框/TK/FRAME 等）")
    (progn
      (setq frames (pldy:order-frames frames))
      (setq n (length frames))
      (pldy:msg (strcat "识别到 " (itoa n) " 个图框，开始出图到 " dir))
      (setq ml (or (pldy:layoutby doc (pldy:o "TAB")) (pldy:getp doc "ActiveLayout") (pldy:modellay doc)))
      (setq olay (pldy:getp doc "ActiveLayout"))
      (if ml (pldy:putp doc "ActiveLayout" ml))
      (setq i 0 pdfs nil)
      (foreach fr frames
        (setq i (1+ i))
        (setq pdf (pldy:full tmp (strcat "s" (pldy:pad i) ".pdf")))
        ;; 勾了「先预览，后打印」就把视图缩到这张图框
        (if (pldy:o "PREVIEW")
          (vl-catch-all-apply 'command
            (list "_.ZOOM" "_W" (list (nth 0 fr) (nth 1 fr)) (list (nth 2 fr) (nth 3 fr)))))
        (setq r (vl-catch-all-apply 'pldy:plotone (list (pldy:getp doc "ActiveLayout") fr pdf)))
        (if (and (pldy:okp r) r)
          (setq pdfs (append pdfs (list pdf)))
          (pldy:msg (strcat "第 " (itoa i) " 张出图失败: " (if (pldy:okp r) "返回 nil" (pldy:emsg r))))
        )
        (pldy:msg (strcat "  " (itoa i) "/" (itoa n)))
      )
      (pldy:backlay doc olay)
      (cond
        ((null pdfs) (pldy:err "一张都没出成。请确认打印设备里有 DWG To PDF.pc3"))
        (T
         (setq base (vl-filename-base (getvar "DWGNAME")))
         (setq out (pldy:full dir (strcat base "_合并_" (pldy:stamp) ".pdf")))
         (pldy:msg (strcat "合并 " (itoa (length pdfs)) " 张单页 → " out))
         (if (pldy:merge pdfs out)
           (progn
             (foreach f pdfs
               (if (pldy:filep f)
                 (progn
                   (setq k 0)
                   (while (and (< k 12) (pldy:filep f))
                     (vl-catch-all-apply 'vl-file-delete (list f))
                     (if (pldy:filep f) (progn (pldy:spin 1500000) (setq k (1+ k))))
                   )
                 )
               )
             )
             ;; 临时单页可能还被出图引擎占着，交给一个后台 cmd 稍后再删
             (vl-catch-all-apply 'vlax-invoke
               (list (pldy:sh) 'Run
                 (strcat "cmd.exe /c ping -n 4 127.0.0.1 >nul & del /f /q \"" tmp "\\*.pdf\" >nul 2>&1")
                 0 :vlax-false))
             (pldy:msg "完成：目录里只留一个合并好的 PDF")
             (pldy:done out)
           )
           (pldy:err (strcat "合并没成功，单页在: " tmp))
         )
        )
      )
    )
  )
  (princ)
)

;; ==================================================================
;;  没有源泉时用的对话框（照源泉批量打印的界面做）+ 内置出图
;; ==================================================================

(setq *pldy:dcl*
  (strcat
    "pldydlg : dialog { label = \"批量打印\";\n  : row {\n    : radio_row {\n      : radio_button { label = \"打印配置1\"; key = \"cfg1\"; }\n      : radio_button { label = \"打印配置2\"; key = \"cfg2\"; }\n      : radio_button { label = \"打印配置3\"; key = \"cfg3\"; }\n      : radio_button { label = \"打印配置4\"; key = \"cfg4\"; }\n      : radio_button { label = \"打印配置5\"; key = \"cfg5\"; }\n    }\n    spacer;"
    "  }\n  : row {\n    : boxed_column { label = \"打印设置\";\n      : popup_list { label = \"选择打印机:\"; key = \"dev\"; width = 51; }\n      : popup_list { label = \"选择纸张类型:\"; key = \"paper\"; width = 50; }\n      : row {\n        : popup_list { label = \"选择打印样式:\"; key = \"style\"; width = 43; }\n        : button { label = \"   编辑   \"; key = \"editstyle\"; fixed_width = true; }\n      }\n      : row {"
    "        : toggle { label = \"布满图纸打印\"; key = \"fit\"; }\n        spacer;\n        : edit_box { label = \"打印比例:\"; key = \"scalen\"; edit_width = 4; }\n        : text { label = \":\"; }\n        : edit_box { label = \"\"; key = \"scaleden\"; edit_width = 4; }\n      }\n      : row {\n        : toggle { label = \"打印到.plt文件\"; key = \"toplt\"; }\n        : toggle { label = \"纸张反向打印(尾部先打)\"; key = \"land\"; }\n        : edit_box { label = \"打印份数(0-100):\"; key = \"copies\"; edit_width = 4; }"
    "      }\n      : row {\n        : edit_box { label = \"导出路径:\"; key = \"outdir\"; edit_width = 34; }\n        : button { label = \"  浏览  \"; key = \"browse\"; fixed_width = true; }\n      }\n      : list_box { key = \"files\"; width = 60; height = 3; multiple_select = true; }\n      : row {\n        : edit_box { label = \"导出文件名前缀:\"; key = \"prefix\"; edit_width = 11; }\n        : edit_box { label = \"中段序数:\"; key = \"mid\"; edit_width = 6; }\n        : toggle { label = \"打后递增\"; key = \"inc\"; }"
    "        : edit_box { label = \"后缀:\"; key = \"suffix\"; edit_width = 8; }\n      }\n      : row {\n        : toggle { label = \"文件名中段取自属性字段(需要限定含属性的线框图块)\"; key = \"useprop\"; }\n        : toggle { label = \"属性字段前加上序号\"; key = \"propno\"; }\n      }\n      : row {\n        : edit_box { label = \"属性标签1:\"; key = \"t1\"; edit_width = 11; }\n        : button { label = \"拾取标签\"; key = \"p1\"; }\n        : edit_box { label = \"属性标签2:\"; key = \"t2\"; edit_width = 11; }"
    "        : button { label = \"拾取标签\"; key = \"p2\"; }\n      }\n      : row {\n        : edit_box { label = \"属性标签3:\"; key = \"t3\"; edit_width = 11; }\n        : button { label = \"拾取标签\"; key = \"p3\"; }\n        : edit_box { label = \"属性标签4:\"; key = \"t4\"; edit_width = 11; }\n        : button { label = \"拾取标签\"; key = \"p4\"; }\n      }\n      : toggle { label = \"先预览，后打印\"; key = \"preview\"; }\n      : text { label = \"注: 1) 起始序数可填入 1、01、001...等;\"; }"
    "      : text { label = \"    2) 图框可以是图块或闭合多段线,属性字段仅用于纯图块;\"; }\n      : text { label = \"    3) 图框宽高方向会自动旋转;\"; }\n      : text { label = \"    4) DWG To PDF.pc3 不能输出到c:盘;\"; }\n      : text { label = \"    5) 图框需要平行世界坐标系。\"; }\n    }\n    : boxed_column { label = \"图框选取设置\";\n      : row {\n        : toggle { label = \"限定块名\"; key = \"limblock\"; }\n        : toggle { label = \"限定图层\"; key = \"limlayer\"; }\n      }"
    "      : button { label = \"拾取图块名或图层名\"; key = \"pickname\"; height = 3; }\n      : edit_box { label = \"块名:\"; key = \"blk\"; edit_width = 12; }\n      : edit_box { label = \"其他块名:\"; key = \"blk2\"; edit_width = 12; }\n      : edit_box { label = \"层名:\"; key = \"lay\"; edit_width = 12; }\n      : edit_box { label = \"其他层名:\"; key = \"lay2\"; edit_width = 12; }\n      : text { label = \"打印排序:\"; }\n      : list_box { key = \"order\"; width = 19; height = 13; }\n    }\n  }\n  : button { label = \"参数重设为缺省值\"; key = \"reset\"; width = 80; }"
    "  : row {\n    spacer;\n    : button { label = \"  确定  \"; key = \"accept\"; is_default = true; fixed_width = true; }\n    : button { label = \"取消\"; key = \"cancel\"; is_cancel = true; fixed_width = true; }\n    spacer;\n  }\n}\n"
  )
)

(setq *pldy:orders* '("从小到大" "从大到小" "从左到右" "从上到下" "左右蛇形(行优先)" "上下蛇形(列优先)" "从左到右(列优先)" "上下从左到右(行优先)" "左右交错" "上下交错" "反序打印" "随机打乱"))
(setq *pldy:o* nil *pldy:frames* nil *pldy:sel* nil)
(setq *pldy:dclid* nil *pldy:dclfile* nil)
(setq *pldy:devs* nil *pldy:paps* nil *pldy:stys* nil)

(defun pldy:o (k / v)
  (setq v (assoc k *pldy:o*))
  (if v (cdr v))
)

(defun pldy:oset (k v / old)
  (setq old (assoc k *pldy:o*))
  (if old
    (setq *pldy:o* (subst (cons k v) old *pldy:o*))
    (setq *pldy:o* (append *pldy:o* (list (cons k v))))
  )
  v
)

(defun pldy:cfgdir ( / )
  (strcat (getenv "APPDATA") "\\PLDY")
)

(defun pldy:uidefaults ( / od)
  (setq od (pldy:cfgget "OUTDIR"))
  (if (or (null od) (= od "")) (setq od (getvar "DWGPREFIX")))
  (setq *pldy:o* nil)
  (pldy:oset "CFG" 1)
  (pldy:oset "DEV" (if (pldy:cfgget "DEV") (pldy:cfgget "DEV") "DWG To PDF.pc3"))
  (pldy:oset "PAPER" (if (pldy:cfgget "PAPER") (pldy:cfgget "PAPER") ""))
  (pldy:oset "STYLE" (if (pldy:cfgget "STYLE") (pldy:cfgget "STYLE") ""))
  (pldy:oset "FIT" T)
  (pldy:oset "SCALEN" "1")
  (pldy:oset "SCALEDEN" "100")
  (pldy:oset "COPIES" "1")
  (pldy:oset "TOPLT" nil)
  (pldy:oset "LAND" nil)
  (pldy:oset "OUTDIR" od)
  (pldy:oset "PREFIX" "")
  (pldy:oset "MID" "10")
  (pldy:oset "INC" T)
  (pldy:oset "SUFFIX" "")
  (pldy:oset "PREVIEW" T)
  (pldy:oset "LIMBLOCK" nil)
  (pldy:oset "LIMLAYER" nil)
  (pldy:oset "BLK" (if (pldy:cfgget "BLK") (pldy:cfgget "BLK") ""))
  (pldy:oset "BLK2" (if (pldy:cfgget "BLK2") (pldy:cfgget "BLK2") "YQFRAME*"))
  (pldy:oset "LAY" (if (pldy:cfgget "LAY") (pldy:cfgget "LAY") ""))
  (pldy:oset "LAY2" (if (pldy:cfgget "LAY2") (pldy:cfgget "LAY2") "TK*"))
  (pldy:oset "ORDER" 3)
  (pldy:oset "SEL" nil)
  *pldy:o*
)

(defun pldy:uimemo ( / )
  (foreach k '("DEV" "PAPER" "STYLE" "OUTDIR" "BLK" "BLK2" "LAY" "LAY2")
    (if (pldy:oset k (pldy:o k)) (pldy:cfgput k (pldy:o k)))
  )
  T
)

;; ---------------- 各种列表 ----------------

(defun pldy:subdirs (d / fso f out s)
  (setq out nil)
  (if (and d (= (type d) 'STR) (pldy:dirp d))
    (progn
      (setq fso (vl-catch-all-apply 'vlax-create-object (list "Scripting.FileSystemObject")))
      (if (pldy:okp fso)
        (progn
          (setq f (vl-catch-all-apply 'vlax-invoke (list fso "GetFolder" d)))
          (if (pldy:okp f)
            (vl-catch-all-apply (function (lambda ()
              (vlax-for s (vlax-get f "SubFolders")
                (setq out (append out (list (vlax-get s "Path"))))
              ))) nil)
          )
          (vl-catch-all-apply 'vlax-release-object (list fso))
        )
      )
    )
  )
  out
)

(defun pldy:findsub (d name dep / out x base)
  (setq out nil)
  (if (> dep 0)
    (foreach x (pldy:subdirs d)
      (setq base (vl-filename-base x))
      (if (and (= (type base) 'STR) (= (strcase base) (strcase name)))
        (setq out (append out (list x)))
        (setq out (append out (pldy:findsub x name (1- dep))))
      )
    )
  )
  out
)

(defun pldy:plotterdirs ( / base out d)
  (setq out nil)
  (setq base (strcat (getenv "APPDATA") "\\Autodesk"))
  (if (pldy:dirp base) (setq out (pldy:findsub base "Plotters" 4)))
  (setq d (getvar "PrinterStyleSheetDir"))
  (if (and d (= (type d) 'STR) (> (strlen d) 0))
    (progn
      (setq d (strcat (vl-filename-directory (vl-filename-directory d)) "\\Plotters"))
      (if (and (pldy:dirp d) (not (member d out))) (setq out (append out (list d))))
    )
  )
  out
)

(defun pldy:devlist ( / doc lst r x dirs cur)
  (setq lst nil)
  (setq doc (vla-get-ActiveDocument (vlax-get-acad-object)))
  (setq cur (pldy:o "DEV"))
  (setq r (vl-catch-all-apply (function (lambda () (vlax-invoke-method doc "GetPlotDeviceNames")))))
  (if (pldy:okp r)
    (progn
      (setq r (pldy:salist r))
      (if (listp r)
        (foreach x r
          (if (and (= (type x) 'STR) (> (strlen x) 0) (not (member x lst)))
            (setq lst (append lst (list x)))
          )
        )
      )
    )
  )
  (foreach d (pldy:plotterdirs)
    (foreach x (vl-directory-files d "*.pc3" 1)
      (if (not (member x lst)) (setq lst (append lst (list x))))
    )
  )
  (if (member "DWG To PDF.pc3" lst)
    (setq lst (cons "DWG To PDF.pc3" (vl-remove "DWG To PDF.pc3" lst))))
  (if (and cur (= (type cur) 'STR) (> (strlen cur) 0) (not (member cur lst)))
    (setq lst (append lst (list cur))))
  (if (null lst) (setq lst (list "DWG To PDF.pc3")))
  lst
)

(defun pldy:papers ( / lay r out dv)
  (setq lay (pldy:modellay (vla-get-ActiveDocument (vlax-get-acad-object))))
  (setq out '("(按图框自动选)"))
  (setq dv (pldy:o "DEV"))
  (if (or (null dv) (not (= (type dv) 'STR)) (= dv ""))
    (setq dv (nth 0 (pldy:devlist)))
  )
  (if (and dv (= (type dv) 'STR) (not (member dv (pldy:devlist))))
    (setq dv (nth 0 (pldy:devlist)))
  )
  (if lay
    (progn
      (if dv (pldy:pc3try lay dv))
      (setq r (pldy:mnames lay))
      (if (listp r)
        (foreach x r
          (if (and (= (type x) 'STR) (wcmatch (strcase x) "*_MM*")) (setq out (append out (list x))))
        )
      )
    )
  )
  out
)

(defun pldy:styles ( / d lst x dirs)
  (setq lst '("(不指定)"))
  (setq dirs nil)
  (foreach d (pldy:plotterdirs)
    (setq dirs (append dirs (list (strcat d "\\Plot Styles"))))
  )
  (setq d (getvar "PrinterStyleSheetDir"))
  (if (and d (= (type d) 'STR) (> (strlen d) 0)) (setq dirs (append dirs (list d))))
  (foreach d dirs
    (if (pldy:dirp d)
      (foreach x (vl-directory-files d "*.ctb" 1)
        (if (not (member (strcase x) lst)) (setq lst (append lst (list (strcase x)))))
      )
    )
  )
  lst
)

(defun pldy:modellay (doc / lays i n l found)
  (setq lays (pldy:getp doc "Layouts") found nil)
  (if (pldy:okp lays)
    (progn
      (setq n (pldy:getp lays "Count") i 0)
      (while (and (< i n) (null found))
        (setq l (pldy:inv lays "Item" (list i)))
        (if (and (pldy:okp l) (= (strcase (pldy:getp l "Name")) "MODEL"))
          (setq found l)
        )
        (setq i (1+ i))
      )
    )
  )
  found
)

(defun pldy:plotone (lay fr pdf / x1 y1 x2 y2 w h t1 m nm bd st ok)
  (setq x1 (nth 0 fr) y1 (nth 1 fr) x2 (nth 2 fr) y2 (nth 3 fr))
  (if (> x1 x2) (setq t1 x1 x1 x2 x2 t1))
  (if (> y1 y2) (setq t1 y1 y1 y2 y2 t1))
  (setq w (- x2 x1) h (- y2 y1))
  (if (or (<= w 0.0) (<= h 0.0))
    nil
    (progn
      (setq st (pldy:pstate lay))
      (if (null (pldy:pc3name lay)) (pldy:putp lay "ConfigName" "DWG To PDF.pc3"))
      (pldy:putp lay "PaperUnits" 1)
      (pldy:putp lay "PlotType" 4)
      (setq m (pldy:bestmedia lay w h))
      (cond
        (m
         (setq nm (car m) bd (cdr m))
         (pldy:putp lay "CanonicalMediaName" nm)
         (pldy:putp lay "PlotRotation" (if (pldy:needrot nm w h) 1 0))
        )
        (T (setq bd 1.0e30) (pldy:putp lay "PlotRotation" 0))
      )
      (pldy:inv lay "SetWindowToPlot" (list (pldy:pt2 x1 y1) (pldy:pt2 x2 y2)))
      (pldy:putp lay "CenterPlot" :vlax-true)
      (if (< bd 3.0)
        (progn
          (pldy:putp lay "UseStandardScale" :vlax-false)
          (pldy:inv lay "SetCustomScale" (list 1.0 1.0))
        )
        (progn
          (pldy:putp lay "UseStandardScale" :vlax-true)
          (pldy:putp lay "StandardScale" 0)
        )
      )
      (setq ok (pldy:plotfile pdf))
      (pldy:prestore lay st)
      (if ok (pldy:waitfile pdf) nil)
    )
  )
)

(defun pldy:stdrun ( / doc ml olay ss kw frames tmp dir base out n i fr pdf pdfs f k r)
  (pldy:msg "没检测到源泉，用内置批量打印（图框要是闭合矩形多段线或图框块）")
  (setq doc (vla-get-ActiveDocument (vlax-get-acad-object)))
  (setq dir (pldy:cfgget "OUTDIR"))
  (if (or (null dir) (= dir "") (not (pldy:dirp dir)))
    (setq dir (getvar "DWGPREFIX"))
  )
  (if (not (pldy:dirp dir)) (setq dir (getvar "DWGPREFIX")))
  (pldy:cfgput "OUTDIR" dir)

  (setq tmp (strcat (getenv "TEMP") "\\pldy_std"))
  (if (not (pldy:dirp tmp))
    (vl-catch-all-apply 'vl-mkdir (list tmp))
  )
  (if (not (pldy:dirp tmp)) (setq tmp dir))
  ;; 清掉上次没删掉的临时单页
  (foreach f (vl-directory-files tmp "*.pdf" 1)
    (vl-catch-all-apply 'vl-file-delete (list (pldy:full tmp f)))
  )

  (setq kw (pldy:kwlist))
  (setq ss (ssget "_X" (list (cons 410 (getvar "CTAB")))))
  (setq frames (if ss (pldy:collect ss kw T nil) nil))
  (if frames (pldy:oset "TAB" (getvar "CTAB")))
  (if (null frames)
    (progn
      (pldy:msg "自动没认到图框，请手动框选要打印的图框：")
      (setq ss (ssget))
      (if ss (setq frames (pldy:collect ss kw nil T)))
    )
  )
  (if (null frames)
    (pldy:err "没找到图框。图框需要是闭合矩形多段线，或是图框块（图层含 图框/TK/FRAME 等）")
    (progn
      (setq frames (pldy:order-frames frames))
      (setq n (length frames))
      (pldy:msg (strcat "识别到 " (itoa n) " 个图框，开始出图到 " dir))
      (setq ml (or (pldy:layoutby doc (pldy:o "TAB")) (pldy:getp doc "ActiveLayout") (pldy:modellay doc)))
      (setq olay (pldy:getp doc "ActiveLayout"))
      (if ml (pldy:putp doc "ActiveLayout" ml))
      (setq i 0 pdfs nil)
      (foreach fr frames
        (setq i (1+ i))
        (setq pdf (pldy:full tmp (strcat "s" (pldy:pad i) ".pdf")))
        (setq r (vl-catch-all-apply 'pldy:plotone (list (pldy:getp doc "ActiveLayout") fr pdf)))
        (if (and (pldy:okp r) r)
          (setq pdfs (append pdfs (list pdf)))
          (pldy:msg (strcat "第 " (itoa i) " 张出图失败: " (if (pldy:okp r) "返回 nil" (pldy:emsg r))))
        )
        (pldy:msg (strcat "  " (itoa i) "/" (itoa n)))
      )
      (pldy:backlay doc olay)
      (cond
        ((null pdfs) (pldy:err "一张都没出成。请确认打印设备里有 DWG To PDF.pc3"))
        (T
         (setq base (vl-filename-base (getvar "DWGNAME")))
         (setq out (pldy:full dir (strcat base "_合并_" (pldy:stamp) ".pdf")))
         (pldy:msg (strcat "合并 " (itoa (length pdfs)) " 张单页 → " out))
         (if (pldy:merge pdfs out)
           (progn
             (foreach f pdfs
               (if (pldy:filep f)
                 (progn
                   (setq k 0)
                   (while (and (< k 12) (pldy:filep f))
                     (vl-catch-all-apply 'vl-file-delete (list f))
                     (if (pldy:filep f) (progn (pldy:spin 1500000) (setq k (1+ k))))
                   )
                 )
               )
             )
             ;; 临时单页可能还被出图引擎占着，交给一个后台 cmd 稍后再删
             (vl-catch-all-apply 'vlax-invoke
               (list (pldy:sh) 'Run
                 (strcat "cmd.exe /c ping -n 4 127.0.0.1 >nul & del /f /q \"" tmp "\\*.pdf\" >nul 2>&1")
                 0 :vlax-false))
             (pldy:msg "完成：目录里只留一个合并好的 PDF")
             (pldy:done out)
           )
           (pldy:err (strcat "合并没成功，单页在: " tmp))
         )
        )
      )
    )
  )
  (princ)
)

;; ==================================================================
;;  没有源泉时用的对话框（照源泉批量打印的界面做）+ 内置出图
;; ==================================================================

(setq *pldy:dcl*
  (strcat
    "pldydlg : dialog { label = \"批量打印\";\n  : row {\n    : radio_row {\n      : radio_button { label = \"打印配置1\"; key = \"cfg1\"; }\n      : radio_button { label = \"打印配置2\"; key = \"cfg2\"; }\n      : radio_button { label = \"打印配置3\"; key = \"cfg3\"; }\n      : radio_button { label = \"打印配置4\"; key = \"cfg4\"; }\n      : radio_button { label = \"打印配置5\"; key = \"cfg5\"; }\n    }\n    spacer;"
    "  }\n  : row {\n    : boxed_column { label = \"打印设置\";\n      : popup_list { label = \"选择打印机:\"; key = \"dev\"; width = 51; }\n      : popup_list { label = \"选择纸张类型:\"; key = \"paper\"; width = 50; }\n      : row {\n        : popup_list { label = \"选择打印样式:\"; key = \"style\"; width = 43; }\n        : button { label = \"   编辑   \"; key = \"editstyle\"; fixed_width = true; }\n      }\n      : row {"
    "        : toggle { label = \"布满图纸打印\"; key = \"fit\"; }\n        spacer;\n        : edit_box { label = \"打印比例:\"; key = \"scalen\"; edit_width = 4; }\n        : text { label = \":\"; }\n        : edit_box { label = \"\"; key = \"scaleden\"; edit_width = 4; }\n      }\n      : row {\n        : toggle { label = \"打印到.plt文件\"; key = \"toplt\"; }\n        : toggle { label = \"纸张反向打印(尾部先打)\"; key = \"land\"; }\n        : edit_box { label = \"打印份数(0-100):\"; key = \"copies\"; edit_width = 4; }"
    "      }\n      : row {\n        : edit_box { label = \"导出路径:\"; key = \"outdir\"; edit_width = 34; }\n        : button { label = \"  浏览  \"; key = \"browse\"; fixed_width = true; }\n      }\n      : list_box { key = \"files\"; width = 60; height = 3; multiple_select = true; }\n      : row {\n        : edit_box { label = \"导出文件名前缀:\"; key = \"prefix\"; edit_width = 11; }\n        : edit_box { label = \"中段序数:\"; key = \"mid\"; edit_width = 6; }\n        : toggle { label = \"打后递增\"; key = \"inc\"; }"
    "        : edit_box { label = \"后缀:\"; key = \"suffix\"; edit_width = 8; }\n      }\n      : row {\n        : toggle { label = \"文件名中段取自属性字段(需要限定含属性的线框图块)\"; key = \"useprop\"; }\n        : toggle { label = \"属性字段前加上序号\"; key = \"propno\"; }\n      }\n      : row {\n        : edit_box { label = \"属性标签1:\"; key = \"t1\"; edit_width = 11; }\n        : button { label = \"拾取标签\"; key = \"p1\"; }\n        : edit_box { label = \"属性标签2:\"; key = \"t2\"; edit_width = 11; }"
    "        : button { label = \"拾取标签\"; key = \"p2\"; }\n      }\n      : row {\n        : edit_box { label = \"属性标签3:\"; key = \"t3\"; edit_width = 11; }\n        : button { label = \"拾取标签\"; key = \"p3\"; }\n        : edit_box { label = \"属性标签4:\"; key = \"t4\"; edit_width = 11; }\n        : button { label = \"拾取标签\"; key = \"p4\"; }\n      }\n      : toggle { label = \"先预览，后打印\"; key = \"preview\"; }\n      : text { label = \"注: 1) 起始序数可填入 1、01、001...等;\"; }"
    "      : text { label = \"    2) 图框可以是图块或闭合多段线,属性字段仅用于纯图块;\"; }\n      : text { label = \"    3) 图框宽高方向会自动旋转;\"; }\n      : text { label = \"    4) DWG To PDF.pc3 不能输出到c:盘;\"; }\n      : text { label = \"    5) 图框需要平行世界坐标系。\"; }\n    }\n    : boxed_column { label = \"图框选取设置\";\n      : row {\n        : toggle { label = \"限定块名\"; key = \"limblock\"; }\n        : toggle { label = \"限定图层\"; key = \"limlayer\"; }\n      }"
    "      : button { label = \"拾取图块名或图层名\"; key = \"pickname\"; height = 3; }\n      : edit_box { label = \"块名:\"; key = \"blk\"; edit_width = 12; }\n      : edit_box { label = \"其他块名:\"; key = \"blk2\"; edit_width = 12; }\n      : edit_box { label = \"层名:\"; key = \"lay\"; edit_width = 12; }\n      : edit_box { label = \"其他层名:\"; key = \"lay2\"; edit_width = 12; }\n      : text { label = \"打印排序:\"; }\n      : list_box { key = \"order\"; width = 19; height = 13; }\n    }\n  }\n  : button { label = \"参数重设为缺省值\"; key = \"reset\"; width = 80; }"
    "  : row {\n    spacer;\n    : button { label = \"  确定  \"; key = \"accept\"; is_default = true; fixed_width = true; }\n    : button { label = \"取消\"; key = \"cancel\"; is_cancel = true; fixed_width = true; }\n    spacer;\n  }\n}\n"
  )
)

(setq *pldy:orders* '("从小到大" "从大到小" "从左到右" "从上到下" "左右蛇形(行优先)" "上下蛇形(列优先)" "从左到右(列优先)" "上下从左到右(行优先)" "左右交错" "上下交错" "反序打印" "随机打乱"))
(setq *pldy:o* nil *pldy:frames* nil *pldy:sel* nil)
(setq *pldy:dclid* nil *pldy:dclfile* nil)
(setq *pldy:devs* nil *pldy:paps* nil *pldy:stys* nil)

(defun pldy:o (k / v)
  (setq v (assoc k *pldy:o*))
  (if v (cdr v))
)

(defun pldy:oset (k v / old)
  (setq old (assoc k *pldy:o*))
  (if old
    (setq *pldy:o* (subst (cons k v) old *pldy:o*))
    (setq *pldy:o* (append *pldy:o* (list (cons k v))))
  )
  v
)

(defun pldy:cfgdir ( / )
  (strcat (getenv "APPDATA") "\\PLDY")
)

(defun pldy:uidefaults ( / od)
  (setq od (pldy:cfgget "OUTDIR"))
  (if (or (null od) (= od "")) (setq od (getvar "DWGPREFIX")))
  (setq *pldy:o* nil)
  (pldy:oset "CFG" 1)
  (pldy:oset "DEV" (if (pldy:cfgget "DEV") (pldy:cfgget "DEV") "DWG To PDF.pc3"))
  (pldy:oset "PAPER" (if (pldy:cfgget "PAPER") (pldy:cfgget "PAPER") ""))
  (pldy:oset "STYLE" (if (pldy:cfgget "STYLE") (pldy:cfgget "STYLE") ""))
  (pldy:oset "FIT" T)
  (pldy:oset "SCALEN" "1")
  (pldy:oset "SCALEDEN" "100")
  (pldy:oset "COPIES" "1")
  (pldy:oset "TOPLT" nil)
  (pldy:oset "LAND" nil)
  (pldy:oset "OUTDIR" od)
  (pldy:oset "PREFIX" "")
  (pldy:oset "MID" "10")
  (pldy:oset "INC" T)
  (pldy:oset "SUFFIX" "")
  (pldy:oset "PREVIEW" T)
  (pldy:oset "LIMBLOCK" nil)
  (pldy:oset "LIMLAYER" nil)
  (pldy:oset "BLK" (if (pldy:cfgget "BLK") (pldy:cfgget "BLK") ""))
  (pldy:oset "BLK2" (if (pldy:cfgget "BLK2") (pldy:cfgget "BLK2") "YQFRAME*"))
  (pldy:oset "LAY" (if (pldy:cfgget "LAY") (pldy:cfgget "LAY") ""))
  (pldy:oset "LAY2" (if (pldy:cfgget "LAY2") (pldy:cfgget "LAY2") "TK*"))
  (pldy:oset "ORDER" 3)
  (pldy:oset "SEL" nil)
  *pldy:o*
)

(defun pldy:uimemo ( / )
  (foreach k '("DEV" "PAPER" "STYLE" "OUTDIR" "BLK" "BLK2" "LAY" "LAY2")
    (if (pldy:oset k (pldy:o k)) (pldy:cfgput k (pldy:o k)))
  )
  T
)

;; ---------------- 各种列表 ----------------

(defun pldy:idx (lst s / i hit)
  (setq i 0 hit 0)
  (foreach x lst
    (if (and (= hit 0) (= (type x) 'STR) (= (type s) 'STR) (= (strcase x) (strcase s))) (setq hit i))
    (setq i (1+ i))
  )
  hit
)

(defun pldy:nth (lst n / i v)
  (setq i 0 v nil)
  (foreach x lst (if (= i n) (setq v x)) (setq i (1+ i)))
  v
)

;; ---------------- 图框 ----------------

(defun pldy:frdesc (fr / w h)
  (setq w (abs (- (nth 2 fr) (nth 0 fr))))
  (setq h (abs (- (nth 3 fr) (nth 1 fr))))
  (strcat (rtos w 2 0) " x " (rtos h 2 0) "  " (nth 4 fr))
)

(defun pldy:uikw ( / lst s)
  (setq lst nil)
  (foreach s (list (pldy:o "BLK") (pldy:o "BLK2") (pldy:o "LAY") (pldy:o "LAY2"))
    (if (and (= (type s) 'STR) (> (strlen s) 0) (not (member s lst))) (setq lst (append lst (list s))))
  )
  (append lst '("图框" "框" "TK*" "FRAME*" "BORDER*" "TITLE*"))
)

(defun pldy:layoutby (doc nm / lays i lo hit n)
  (setq hit nil)
  (if (and doc nm (= (type nm) 'STR))
    (progn
      (setq lays (pldy:getp doc "Layouts"))
      (setq i 0 n (vla-get-Count lays))
      (while (and (< i n) (null hit))
        (setq lo (vla-item lays i))
        (if (= (strcase (vla-get-Name lo)) (strcase nm)) (setq hit lo))
        (setq i (1+ i))
      )
    )
  )
  hit
)

(defun pldy:scanframes ( / doc ss tab frames)
  (setq doc (vla-get-ActiveDocument (vlax-get-acad-object)))
  (setq tab (getvar "CTAB"))
  (setq frames nil)
  (if (and tab (= (type tab) 'STR))
    (progn
      (setq ss (ssget "_X" (list (cons 410 tab))))
      (if ss (setq frames (pldy:collect ss (pldy:uikw) T nil)))
    )
  )
  (if (null frames)
    (progn
      (setq ss (ssget "_X" (list (cons 410 "Model"))))
      (if ss (setq frames (pldy:collect ss (pldy:uikw) T nil)))
      (if frames (setq tab "Model"))
    )
  )
  (if tab (pldy:oset "TAB" tab))
  frames
)

(defun pldy:cx (fr) (/ (+ (nth 0 fr) (nth 2 fr)) 2.0))
(defun pldy:cy (fr) (/ (+ (nth 1 fr) (nth 3 fr)) 2.0))

(defun pldy:maxh (lst / m f)
  (setq m 0.0)
  (foreach f lst (setq m (max m (abs (- (nth 3 f) (nth 1 f))))))
  m
)

(defun pldy:maxw (lst / m f)
  (setq m 0.0)
  (foreach f lst (setq m (max m (abs (- (nth 2 f) (nth 0 f))))))
  m
)

(defun pldy:splitrows (lst tol / srt out cur cury f)
  (setq srt (vl-sort lst (function (lambda (a b) (> (pldy:cy a) (pldy:cy b))))))
  (setq out nil cur nil cury nil)
  (foreach f srt
    (if (or (null cury) (> (abs (- (pldy:cy f) cury)) tol))
      (progn
        (if cur (setq out (cons (reverse cur) out)))
        (setq cur (list f) cury (pldy:cy f))
      )
      (setq cur (cons f cur))
    )
  )
  (if cur (setq out (cons (reverse cur) out)))
  (reverse out)
)

(defun pldy:splitcols (lst tol / srt out cur curx f)
  (setq srt (vl-sort lst (function (lambda (a b) (< (pldy:cx a) (pldy:cx b))))))
  (setq out nil cur nil curx nil)
  (foreach f srt
    (if (or (null curx) (> (abs (- (pldy:cx f) curx)) tol))
      (progn
        (if cur (setq out (cons (reverse cur) out)))
        (setq cur (list f) curx (pldy:cx f))
      )
      (setq cur (cons f cur))
    )
  )
  (if cur (setq out (cons (reverse cur) out)))
  (reverse out)
)

(defun pldy:sortx (a b)
  (if (equal (pldy:cx a) (pldy:cx b) 1.0)
    (> (pldy:cy a) (pldy:cy b))
    (< (pldy:cx a) (pldy:cx b))
  )
)

(defun pldy:area (fr / x1 y1 x2 y2)
  (setq x1 (nth 0 fr) y1 (nth 1 fr) x2 (nth 2 fr) y2 (nth 3 fr))
  (abs (* (- x2 x1) (- y2 y1)))
)

(defun pldy:sortarea (lst up)
  (vl-sort lst
    (function (lambda (a b)
      (if up (< (pldy:area a) (pldy:area b)) (> (pldy:area a) (pldy:area b)))
    ))
  )
)

(defun pldy:shuffle (lst / i out)
  (setq i 0 out nil)
  (foreach x lst
    (setq out (append out (list (cons (rem (* (+ i 1) 37.0 (rem (* (getvar "DATE") 100000.0) 991.0)) 997.0) x))))
    (setq i (1+ i))
  )
  (mapcar (function cdr) (vl-sort out (function (lambda (a b) (< (car a) (car b))))))
)

(defun pldy:ensure ( / dv)
  (if (or (null (pldy:o "DEV")) (= (pldy:o "DEV") ""))
    (progn (setq dv (pldy:devlist)) (pldy:oset "DEV" (if dv (nth 0 dv) "DWG To PDF.pc3")))
  )
  (if (null (pldy:o "PAPER")) (pldy:oset "PAPER" "(按图框自动选)"))
  (if (null (pldy:o "FIT")) (pldy:oset "FIT" T))
  (if (null (pldy:o "SCALEN")) (pldy:oset "SCALEN" "1"))
  (if (null (pldy:o "SCALEDEN")) (pldy:oset "SCALEDEN" "100"))
  (if (null (pldy:o "ORDER")) (pldy:oset "ORDER" 3))
  (princ)
)

(defun pldy:layname (x / r)
  (setq r (if (and x (pldy:okp x)) (vl-catch-all-apply 'vla-get-Name (list x)) nil))
  (if (and r (pldy:okp r) (= (type r) 'STR)) r "?")
)

(defun pldy:backlay (doc ol / nm)
  (if (and doc (pldy:okp ol) ol)
    (progn
      (setq nm (strcase (pldy:getp ol "Name")))
      (if (or (= nm "MODEL") (= nm "模型"))
        (progn
          (vl-catch-all-apply (function (lambda () (setvar "TILEMODE" 1))))
          (pldy:putp doc "ActiveLayout" ol)
        )
        (progn
          (vl-catch-all-apply (function (lambda () (setvar "TILEMODE" 0))))
          (vl-catch-all-apply (function (lambda () (setvar "CVPORT" 1))))
          (pldy:putp doc "ActiveLayout" ol)
        )
      )
    )
  )
  T
)

(defun pldy:order-frames (frames / m)
  (setq m (pldy:o "ORDER"))
  (cond
    ((= m 1) (pldy:sortarea frames T))
    ((= m 2) (pldy:sortarea frames nil))
    ((= m 3) (pldy:sortm frames 1))
    ((= m 4) (pldy:sortm frames 2))
    ((= m 5) (pldy:sortm frames 3))
    ((= m 6) (pldy:sortm frames 4))
    ((= m 7) (pldy:sortm frames 1))
    ((= m 8) (pldy:sortm frames 2))
    ((= m 9) (pldy:sortm frames 3))
    ((= m 10) (pldy:sortm frames 4))
    ((= m 11) (reverse (pldy:sortm frames 2)))
    ((= m 12) (pldy:shuffle (pldy:sortm frames 2)))
    (T (pldy:sortm frames 2))
  )
)

(defun pldy:sortm (lst mode / tol rows cols out i g r)
  (cond
    ((= mode 1)
     (vl-sort lst 'pldy:sortx))
    ((= mode 3)
     (setq tol (* 0.55 (pldy:maxh lst)))
     (setq rows (pldy:splitrows lst tol))
     (setq out nil i 0)
     (foreach r rows
       (setq g (vl-sort r (function (lambda (a b) (< (pldy:cx a) (pldy:cx b))))))
       (if (= (rem i 2) 1) (setq g (reverse g)))
       (setq out (append out g))
       (setq i (1+ i))
     )
     out)
    ((= mode 4)
     (setq tol (* 0.55 (pldy:maxw lst)))
     (setq cols (pldy:splitcols lst tol))
     (setq out nil i 0)
     (foreach g cols
       (setq r (vl-sort g (function (lambda (a b) (> (pldy:cy a) (pldy:cy b))))))
       (if (= (rem i 2) 1) (setq r (reverse r)))
       (setq out (append out r))
       (setq i (1+ i))
     )
     out)
    (T (pldy:sortf lst))
  )
)

;; ---------------- DCL 装载 ----------------

(defun pldy:uiwrite ( / p f)
  (setq p (strcat (getenv "TEMP") "\\_pldy_ui.dcl"))
  (setq f (open p "w"))
  (if f (progn (princ *pldy:dcl* f) (close f) p) nil)
)

(defun pldy:uidef ( / )
  (if (or (null *pldy:dclid*) (not (numberp *pldy:dclid*)) (<= *pldy:dclid* 0))
    (progn
      (setq *pldy:dclfile* (pldy:uiwrite))
      (if *pldy:dclfile* (setq *pldy:dclid* (load_dialog *pldy:dclfile*)))
    )
  )
  (and *pldy:dclid* (> *pldy:dclid* 0))
)

(defun pldy:setrails ( / i)
  (setq i 1)
  (while (<= i 5)
    (set_tile (strcat "cfg" (itoa i)) (if (= i (pldy:o "CFG")) "1" "0"))
    (setq i (1+ i))
  )
)

(defun pldy:fill ( / )
  (setq *pldy:devs* (pldy:devlist))
  (start_list "dev") (foreach x *pldy:devs* (add_list x)) (end_list)
  (set_tile "dev" (itoa (pldy:idx *pldy:devs* (pldy:o "DEV"))))
  (setq *pldy:paps* (pldy:papers))
  (start_list "paper") (foreach x *pldy:paps* (add_list x)) (end_list)
  (set_tile "paper" (itoa (pldy:idx *pldy:paps* (pldy:o "PAPER"))))
  (setq *pldy:stys* (pldy:styles))
  (start_list "style") (foreach x *pldy:stys* (add_list x)) (end_list)
  (set_tile "style" (itoa (pldy:idx *pldy:stys* (pldy:o "STYLE"))))
  (start_list "files")
  (foreach x *pldy:frames* (add_list (strcat (pldy:frdesc x))))
  (end_list)
  (start_list "order") (foreach x *pldy:orders* (add_list x)) (end_list)
  (set_tile "order" (itoa (1- (pldy:o "ORDER"))))
  (pldy:setrails)
  (set_tile "fit" (if (pldy:o "FIT") "1" "0"))
  (set_tile "scalen" (pldy:o "SCALEN"))
  (set_tile "scaleden" (pldy:o "SCALEDEN"))
  (set_tile "copies" (pldy:o "COPIES"))
  (set_tile "toplt" (if (pldy:o "TOPLT") "1" "0"))
  (set_tile "land" (if (pldy:o "LAND") "1" "0"))
  (set_tile "outdir" (pldy:o "OUTDIR"))
  (set_tile "prefix" (pldy:o "PREFIX"))
  (set_tile "mid" (pldy:o "MID"))
  (set_tile "inc" (if (pldy:o "INC") "1" "0"))
  (set_tile "suffix" (pldy:o "SUFFIX"))
  (set_tile "preview" (if (pldy:o "PREVIEW") "1" "0"))
  (set_tile "limblock" (if (pldy:o "LIMBLOCK") "1" "0"))
  (set_tile "limlayer" (if (pldy:o "LIMLAYER") "1" "0"))
  (set_tile "blk" (pldy:o "BLK"))
  (set_tile "blk2" (pldy:o "BLK2"))
  (set_tile "lay" (pldy:o "LAY"))
  (set_tile "lay2" (pldy:o "LAY2"))
  T
)

(defun pldy:uiparse (s / out k rest)
  (setq out nil rest (pldy:trim s))
  (while (> (strlen rest) 0)
    (setq k (vl-string-search " " rest))
    (if k
      (progn (setq out (append out (list (atoi (substr rest 1 k))))) (setq rest (pldy:trim (substr rest (+ k 2)))))
      (progn (setq out (append out (list (atoi rest)))) (setq rest ""))
    )
  )
  out
)

(defun pldy:sync ( / v)
  (setq v (get_tile "dev")) (if v (pldy:oset "DEV" (pldy:nth *pldy:devs* (atoi v))))
  (setq v (get_tile "paper")) (if v (pldy:oset "PAPER" (pldy:nth *pldy:paps* (atoi v))))
  (setq v (get_tile "style")) (if v (pldy:oset "STYLE" (pldy:nth *pldy:stys* (atoi v))))
  (setq v (get_tile "order")) (if v (pldy:oset "ORDER" (1+ (atoi v))))
  (pldy:oset "FIT" (= (get_tile "fit") "1"))
  (pldy:oset "TOPLT" (= (get_tile "toplt") "1"))
  (pldy:oset "LAND" (= (get_tile "land") "1"))
  (pldy:oset "INC" (= (get_tile "inc") "1"))
  (pldy:oset "PREVIEW" (= (get_tile "preview") "1"))
  (pldy:oset "LIMBLOCK" (= (get_tile "limblock") "1"))
  (pldy:oset "LIMLAYER" (= (get_tile "limlayer") "1"))
  (pldy:oset "SCALEN" (get_tile "scalen"))
  (pldy:oset "SCALEDEN" (get_tile "scaleden"))
  (pldy:oset "COPIES" (get_tile "copies"))
  (pldy:oset "OUTDIR" (get_tile "outdir"))
  (pldy:oset "PREFIX" (get_tile "prefix"))
  (pldy:oset "MID" (get_tile "mid"))
  (pldy:oset "SUFFIX" (get_tile "suffix"))
  (pldy:oset "BLK" (get_tile "blk"))
  (pldy:oset "BLK2" (get_tile "blk2"))
  (pldy:oset "LAY" (get_tile "lay"))
  (pldy:oset "LAY2" (get_tile "lay2"))
  (pldy:oset "SEL" (pldy:uiparse (get_tile "files")))
  T
)

;; ---------------- 回调 ----------------

(defun pldy:ui-cfg1 () (pldy:oset "CFG" 1) (pldy:setrails))
(defun pldy:ui-cfg2 () (pldy:oset "CFG" 2) (pldy:setrails))
(defun pldy:ui-cfg3 () (pldy:oset "CFG" 3) (pldy:setrails))
(defun pldy:ui-cfg4 () (pldy:oset "CFG" 4) (pldy:setrails))
(defun pldy:ui-cfg5 () (pldy:oset "CFG" 5) (pldy:setrails))

(defun pldy:ui-chgdev ( / v)
  (pldy:sync)
  (setq v (get_tile "dev"))
  (if v (pldy:oset "DEV" (pldy:nth *pldy:devs* (atoi v))))
  (setq *pldy:paps* (pldy:papers))
  (start_list "paper") (foreach x *pldy:paps* (add_list x)) (end_list)
  (set_tile "paper" "0")
  (pldy:oset "PAPER" "")
  T
)

(defun pldy:ui-browse ( / sh f d)
  (pldy:sync)
  (setq d nil)
  (setq sh (vl-catch-all-apply 'vlax-create-object (list "Shell.Application")))
  (if (pldy:okp sh)
    (progn
      (setq f (vl-catch-all-apply 'vlax-invoke (list sh 'BrowseForFolder 0 "选择导出目录" 1 (get_tile "outdir"))))
      (if (pldy:okp f)
        (progn
          (setq d (pldy:getp (pldy:getp f "Self") "Path"))
          (if (not (= (type d) 'STR)) (setq d nil))
        )
      )
      (vl-catch-all-apply 'vlax-release-object (list sh))
    )
  )
  (if (and d (> (strlen d) 0))
    (progn (set_tile "outdir" d) (pldy:oset "OUTDIR" d))
  )
  T
)

(defun pldy:ui-sync-only ( / ) (pldy:sync))

(defun pldy:ui-pick ( / doc ol e d lay bn)
  (setq doc (vla-get-ActiveDocument (vlax-get-acad-object)))
  (setq ol (pldy:getp doc "ActiveLayout"))
  ;; 和源泉一样：只在视口里才跳出来，绝不把你切到模型空间
  (if (and (= (getvar "TILEMODE") 0) (/= (getvar "CVPORT") 1))
    (progn
      (vl-catch-all-apply (function (lambda () (setvar "CVPORT" 1))))
      (pldy:msg "已自动在布局中跳出现口!")
    )
  )
  (setq e (entsel "\n点一下图框（块或图层都行）: "))
  (if e
    (progn
      (setq d (entget (car e)))
      (setq lay (cdr (assoc 8 d)))
      (setq bn (if (= (cdr (assoc 0 d)) "INSERT") (cdr (assoc 2 d)) nil))
      (if bn (progn (pldy:oset "BLK" bn) (pldy:oset "LIMBLOCK" T)))
      (if lay (progn (pldy:oset "LAY" lay) (pldy:oset "LIMLAYER" T)))
    )
  )
  ;; 不管点没点，都回到原来的布局，别把用户丢在模型空间
  (pldy:backlay doc ol)
  T
)

;; ---------------- 对话框 ----------------

(defun pldy:uidlg ( / code)
  (setq code 0)
  (if (pldy:uidef)
    (progn
      (if (new_dialog "pldydlg" *pldy:dclid*)
        (progn
          (pldy:fill)
          (action_tile "cfg1" "(pldy:ui-cfg1)")
          (action_tile "cfg2" "(pldy:ui-cfg2)")
          (action_tile "cfg3" "(pldy:ui-cfg3)")
          (action_tile "cfg4" "(pldy:ui-cfg4)")
          (action_tile "cfg5" "(pldy:ui-cfg5)")
          (action_tile "dev" "(pldy:ui-chgdev)")
          (action_tile "browse" "(pldy:ui-browse)")
          (action_tile "pickname" "(done_dialog 2)")
          ; 该版界面与源泉一致，没有独立"重新识别"按钮；改关键词后会自动重扫
          (action_tile "reset" "(done_dialog 4)")
          (action_tile "accept" "(pldy:sync)(done_dialog 1)")
          (action_tile "cancel" "(done_dialog 0)")
          (setq code (start_dialog))
        )
      )
    )
    (pldy:err "对话框定义加载失败（DCL 写不进临时目录）")
  )
  code
)

;; ---------------- 出图（按对话框设置） ----------------

(defun pldy:pt2 (x y / sa)
  (setq sa (vlax-make-safearray vlax-vbDouble (cons 0 1)))
  (vlax-safearray-put-element sa 0 x)
  (vlax-safearray-put-element sa 1 y)
  (vlax-make-variant sa)
)

(defun pldy:plotopt (lay fr pdf / x1 y1 x2 y2 w h t1 m nm bd st ok pv rn rd cp)
  (pldy:ensure)
  (setq x1 (nth 0 fr) y1 (nth 1 fr) x2 (nth 2 fr) y2 (nth 3 fr))
  (if (> x1 x2) (setq t1 x1 x1 x2 x2 t1))
  (if (> y1 y2) (setq t1 y1 y1 y2 y2 t1))
  (setq w (- x2 x1) h (- y2 y1))
  (if (or (<= w 0.0) (<= h 0.0))
    nil
    (progn
      (setq st (pldy:pstate lay))
      (pldy:putp lay "ConfigName" (pldy:o "DEV"))
      (pldy:putp lay "PaperUnits" 1)
      (pldy:putp lay "PlotType" 4)
      ;; 打印份数（界面上的「打印份数(0-100)」）
      (setq cp (if (pldy:o "COPIES") (atoi (pldy:o "COPIES")) 1))
      (if (or (null cp) (< cp 1)) (setq cp 1))
      (if (> cp 100) (setq cp 100))
      (vl-catch-all-apply 'pldy:putp (list lay "PlotCopies" cp))
      (setq pv (pldy:o "PAPER"))
      (cond
        ((and (= (type pv) 'STR) (> (strlen pv) 0) (not (wcmatch pv "(*")))
         (pldy:putp lay "CanonicalMediaName" pv)
         (pldy:putp lay "PlotRotation" (if (pldy:needrot pv w h) 1 0)))
        (T
         (setq m (pldy:bestmedia lay w h))
         (cond
           (m (setq nm (car m) bd (cdr m))
              (pldy:putp lay "CanonicalMediaName" nm)
              (pldy:putp lay "PlotRotation" (if (pldy:needrot nm w h) 1 0)))
           (T (pldy:putp lay "PlotRotation" 0))
         )
        )
      )
      (if (pldy:o "LAND") (pldy:putp lay "PlotRotation" 1))
      (pldy:inv lay "SetWindowToPlot" (list (pldy:pt2 x1 y1) (pldy:pt2 x2 y2)))
      (pldy:putp lay "CenterPlot" :vlax-true)
      (if (pldy:o "FIT")
        (progn
          (pldy:putp lay "UseStandardScale" :vlax-true)
          (pldy:putp lay "StandardScale" 0)
        )
        (progn
          (pldy:putp lay "UseStandardScale" :vlax-false)
          (setq rn (if (pldy:o "SCALEN") (atof (pldy:o "SCALEN")) 1.0)
                rd (if (pldy:o "SCALEDEN") (atof (pldy:o "SCALEDEN")) 100.0))
        (if (or (null rn) (<= rn 0.0)) (setq rn 1.0))
        (if (or (null rd) (<= rd 0.0)) (setq rd 100.0))
        (pldy:inv lay "SetCustomScale" (list rn rd))
        )
      )
      ;; 打印样式表：选「不指定」时必须关掉「按打印样式打印」，
      ;; 否则图里自带的 白图打印样式.ctb 会把线条全画成白色 → 出白页
      (if (and (= (type (pldy:o "STYLE")) 'STR) (> (strlen (pldy:o "STYLE")) 0) (not (wcmatch (pldy:o "STYLE") "(*")))
        (progn
          (pldy:putp lay "StyleSheet" (pldy:o "STYLE"))
          (pldy:putp lay "PlotWithPlotStyles" :vlax-true)
        )
        (progn
          (pldy:putp lay "PlotWithPlotStyles" :vlax-false)
          (pldy:putp lay "StyleSheet" "")
        )
      )
      (setq ok (pldy:plotfile pdf))
      (pldy:prestore lay st)
      (if ok (pldy:waitfile pdf) nil)
    )
  )
)

;; 布局里的图框：缩放到图框再按"显示"出图（布局窗口出图会是白页）
(defun pldy:plotdisp (lay fr pdf / x1 y1 x2 y2 t1 w h vc vs st m nm ok)
  (setq x1 (nth 0 fr) y1 (nth 1 fr) x2 (nth 2 fr) y2 (nth 3 fr))
  (if (> x1 x2) (setq t1 x1 x1 x2 x2 t1))
  (if (> y1 y2) (setq t1 y1 y1 y2 y2 t1))
  (setq w (- x2 x1) h (- y2 y1))
  (if (or (<= w 0.0) (<= h 0.0))
    nil
    (progn
      (setq vc (getvar "VIEWCTR") vs (getvar "VIEWSIZE"))
      (setq st (pldy:pstate lay))
      (pldy:putp lay "ConfigName" (pldy:o "DEV"))
      (pldy:putp lay "PaperUnits" 1)
      (pldy:putp lay "PlotType" 0)
      (pldy:putp lay "CenterPlot" :vlax-true)
      (pldy:putp lay "UseStandardScale" :vlax-true)
      (pldy:putp lay "StandardScale" 0)
      (setq m (pldy:bestmedia lay w h))
      (if m
        (progn
          (setq nm (car m))
          (pldy:putp lay "CanonicalMediaName" nm)
          (pldy:putp lay "PlotRotation" (if (pldy:needrot nm w h) 1 0))
        )
        (pldy:putp lay "PlotRotation" 0)
      )
      ;; 打印样式表：选「不指定」时必须关掉，否则 白图打印样式.ctb 会把线条画白 → 白页
      (if (and (= (type (pldy:o "STYLE")) 'STR) (> (strlen (pldy:o "STYLE")) 0) (not (wcmatch (pldy:o "STYLE") "(*")))
        (progn
          (pldy:putp lay "StyleSheet" (pldy:o "STYLE"))
          (pldy:putp lay "PlotWithPlotStyles" :vlax-true)
        )
        (progn
          (pldy:putp lay "PlotWithPlotStyles" :vlax-false)
          (pldy:putp lay "StyleSheet" "")
        )
      )
      ;; 关键：先把焦点退出视口，否则 ZOOM 改的是视口里的模型视图，纸面上啥也看不到
      (vl-catch-all-apply (function (lambda () (if (= (getvar "TILEMODE") 0) (setvar "CVPORT" 1)))))
      (vl-catch-all-apply (function (lambda () (command "_.ZOOM" "_W" (list x1 y1) (list x2 y2)))))
      (setq ok (pldy:plotfile pdf))
      (vl-catch-all-apply (function (lambda () (if (= (getvar "TILEMODE") 0) (setvar "CVPORT" 1)))))
      (vl-catch-all-apply (function (lambda () (command "_.ZOOM" "_C" vc vs))))
      (pldy:prestore lay st)
      (if ok (pldy:waitfile pdf) nil)
    )
  )
)

;; 找与图框重合的视口，换算成模型空间窗口（布局里出图是白的，就改打模型窗口）
(defun pldy:paperwin (lay fr / ss i obj cen pw ph fw fh vh vc asp vw out tol)
  (setq out nil)
  (setq fw (- (nth 2 fr) (nth 0 fr)) fh (- (nth 3 fr) (nth 1 fr)))
  (setq tol 3.0)
  (setq ss (ssget "_X" (list (cons 0 "VIEWPORT") (cons 410 (pldy:layname lay)))))
  (if (and ss (> fw 0.0) (> fh 0.0))
    (progn
      (setq i 0)
      (while (and (< i (sslength ss)) (null out))
        (setq obj (vlax-ename->vla-object (ssname ss i)))
        (setq cen (pldy:salist (pldy:getp obj "Center")))
        (setq pw (pldy:getp obj "Width") ph (pldy:getp obj "Height"))
        (if (and cen pw ph
                 (< (abs (- (+ (car cen) (/ pw 2.0)) (nth 2 fr))) tol)
                 (< (abs (- (+ (cadr cen) (/ ph 2.0)) (nth 3 fr))) tol)
                 (< (abs (- pw fw)) tol)
                 (< (abs (- ph fh)) tol))
          (progn
            (setq vh (pldy:getp obj "ViewHeight"))
            (setq vc (pldy:salist (pldy:getp obj "ViewCenter")))
            (if (and vh (> vh 0.0) vc)
              (progn
                (setq asp (/ fw fh))
                (setq vw (* vh asp))
                (setq out (list (- (car vc) (/ vw 2.0)) (- (cadr vc) (/ vh 2.0))
                                (+ (car vc) (/ vw 2.0)) (+ (cadr vc) (/ vh 2.0))))
              )
            )
          )
        )
        (setq i (1+ i))
      )
    )
  )
  out
)

;; 打一张：布局里的图框走"模型窗口"，模型里的图框直接打窗口
(defun pldy:plotframe (fr pdf / doc olay ptl mw r)
  (setq doc (vla-get-ActiveDocument (vlax-get-acad-object)))
  (setq olay (pldy:getp doc "ActiveLayout"))
  (setq mw nil)
  (if mw
    (progn
      (setq ptl (pldy:modellay doc))
      (if ptl (pldy:putp doc "ActiveLayout" ptl))
      (setq r (pldy:plotopt (pldy:getp doc "ActiveLayout")
                            (list (nth 0 mw) (nth 1 mw) (nth 2 mw) (nth 3 mw) "M")
                            pdf))
      (pldy:backlay doc olay)
      r
    )
    (if (and olay (/= (strcase (pldy:layname olay)) "MODEL"))
      (pldy:plotdisp olay fr pdf)
      (pldy:plotopt olay fr pdf))
  )
)

;; 框选要打印的图框：返回索引表；空选=全部
(defun pldy:pickrange (frames / ss i e bb out n cx cy)
  (pldy:msg "框选要打印的图框（回车 = 全部）...")
  (setq ss (vl-catch-all-apply 'ssget (list)))
  (if (or (vl-catch-all-error-p ss) (null ss))
    nil
    (progn
      (setq i 0)
      (while (< i (sslength ss))
        (setq e (ssname ss i))
        (setq bb (pldy:bb (vlax-ename->vla-object e)))
        (if bb (setq out (append out (list bb))))
        (setq i (1+ i))
      )
      (setq n 0 out (reverse out))
      (setq e nil)
      (setq out
        (vl-remove-if-not
          (function
            (lambda (fr)
              (setq cx (/ (+ (nth 0 fr) (nth 2 fr)) 2.0)
                    cy (/ (+ (nth 1 fr) (nth 3 fr)) 2.0))
              (vl-some
                (function
                  (lambda (b)
                    (and (>= cx (nth 0 b)) (<= cx (nth 2 b))
                         (>= cy (nth 1 b)) (<= cy (nth 3 b)))))
                out)))
          frames))
      (setq i 0)
      (foreach fr frames
        (if (member fr out) (setq n (1+ n)))
        (setq i (1+ i))
      )
      (if (= n 0) nil out)
    )
  )
)

(defun pldy:uidraw ( / doc ml olay dir tmp frames sel n i fr pdf pdfs f base out nm k r sfx)
  (setq sel (pldy:o "SEL"))
  (pldy:sync)
  (pldy:uimemo)
  (pldy:ensure)
  (setq dir (pldy:o "OUTDIR"))
  (if (or (null dir) (= dir "") (not (pldy:dirp dir)))
    (setq dir (getvar "DWGPREFIX"))
  )
  (if (not (pldy:dirp dir)) (setq dir (getvar "DWGPREFIX")))
  (pldy:cfgput "OUTDIR" dir)

  (setq frames (pldy:order-frames *pldy:frames*))
  ;; 列表里没选就按"全部图框"出图（源泉的做法也是默认全打），
  ;; 不再在命令行弹框选提示——那样在脚本/自动化下会静默卡住
  (setq pdfs nil)
  (cond
    ((null sel) (setq pdfs frames))
    ((numberp (car sel))
     (foreach k sel
       (setq fr (pldy:nth frames k))
       (if fr (setq pdfs (append pdfs (list fr))))
     )
    )
    (T (setq pdfs sel))
  )
  (setq frames pdfs pdfs nil)

  (if (null frames)
    (pldy:err "没有选中要打印的图框")
    (progn
      (setq tmp (strcat (getenv "TEMP") "\\pldy_std"))
      (if (not (pldy:dirp tmp)) (vl-catch-all-apply 'vl-mkdir (list tmp)))
      (if (not (pldy:dirp tmp)) (setq tmp dir))
      (foreach f (vl-directory-files tmp "*.pdf" 1)
        (vl-catch-all-apply 'vl-file-delete (list (pldy:full tmp f)))
      )
      (setq doc (vla-get-ActiveDocument (vlax-get-acad-object)))
      (setq ml (or (pldy:layoutby doc (pldy:o "TAB")) (pldy:getp doc "ActiveLayout") (pldy:modellay doc)))
      (setq olay (pldy:getp doc "ActiveLayout"))
      (if ml (pldy:putp doc "ActiveLayout" ml))
      (setq n (length frames) i 0)
      (pldy:msg (strcat "开始出图 " (itoa n) " 张 → " dir))
      (foreach fr frames
        (setq i (1+ i))
        (setq pdf (pldy:full tmp (strcat "s" (pldy:pad i) ".pdf")))
        (setq r (vl-catch-all-apply 'pldy:plotframe (list fr pdf)))
        (if (and (pldy:okp r) r)
          (setq pdfs (append pdfs (list pdf)))
          (pldy:msg (strcat "第 " (itoa i) " 张出图失败: " (if (pldy:okp r) "返回 nil" (pldy:emsg r))))
        )
        (pldy:msg (strcat "  " (itoa i) "/" (itoa n)))
      )
      (pldy:backlay doc olay)
      (cond
        ((null pdfs) (pldy:err "一张都没出成。检查打印设备 DWG To PDF.pc3 是否存在"))
        (T
         (setq base (pldy:o "PREFIX"))
         (if (or (null base) (= base "")) (setq base (vl-filename-base (getvar "DWGNAME"))))
         (setq out (pldy:full dir (strcat base "_合并_" (pldy:stamp) ".pdf")))
         (pldy:msg (strcat "合并 " (itoa (length pdfs)) " 张 → " out))
         (if (pldy:merge pdfs out)
           (progn
             (foreach f pdfs
               (if (pldy:filep f)
                 (progn
                   (setq k 0)
                   (while (and (< k 12) (pldy:filep f))
                     (vl-catch-all-apply 'vl-file-delete (list f))
                     (if (pldy:filep f) (progn (pldy:spin 1500000) (setq k (1+ k))))
                   )
                 )
               )
             )
             (vl-catch-all-apply 'vlax-invoke
               (list (pldy:sh) 'Run
                 (strcat "cmd.exe /c ping -n 4 127.0.0.1 >nul & del /f /q \"" tmp "\\*.pdf\" >nul 2>&1")
                 0 :vlax-false))
             (pldy:done out)
           )
           (pldy:err (strcat "合并没成功，单页在: " tmp))
         )
        )
      )
    )
  )
  (princ)
)

(defun pldy:uirun ( / st)
  (pldy:uidefaults)
  (setq *pldy:frames* (pldy:scanframes))
  (pldy:oset "SEL" nil)
  (setq st (pldy:uidlg))
  (while (> st 1)
    (cond
      ((= st 2) (pldy:ui-pick))
      ((= st 3) (setq *pldy:frames* (pldy:scanframes)) (pldy:oset "SEL" nil))
      ((= st 4) (pldy:uidefaults))
    )
    (setq st (pldy:uidlg))
  )
  (if (and *pldy:dclid* (numberp *pldy:dclid*) (> *pldy:dclid* 0))
    (progn (unload_dialog *pldy:dclid*) (setq *pldy:dclid* nil))
  )
  (if (= st 1) (pldy:uidraw))
  (princ)
)

(defun c:PLDYUI ( / r)
  (setq r (vl-catch-all-apply 'pldy:uirun nil))
  (if (vl-catch-all-error-p r)
    (progn (vl-catch-all-apply 'setvar (list "CMDECHO" 1))
           (pldy:err (strcat "内置界面出错: " (vl-catch-all-error-message r))))
    (princ)
  )
  (princ)
)

(defun c:PLDY ( / r)
  (setq r (vl-catch-all-apply 'pldy:run nil))
  (if (vl-catch-all-error-p r)
    (progn
      (vl-catch-all-apply 'setvar (list "CMDECHO" 1))
      (pldy:err (strcat "运行时出错: " (vl-catch-all-error-message r)))
    )
  )
  (princ)
)

;; 原样调用源泉批量打印，不合并
(defun c:PLDYB ()
  (if c:BPT (c:BPT) (pldy:err "找不到源泉的 BPT 命令"))
  (princ)
)

;; 手动合并一个目录里的 PDF
(defun c:PLDYM ( / f d names out)
  (setq f (getfiled "选这个文件夹里任意一个 PDF（用来定位目录）" "" "pdf" 0))
  (cond
    ((null f) (princ "\n[PLDY] 已取消"))
    (T
     (setq d (vl-filename-directory f))
     (setq names (pldy:listpdf d))
     (cond
       ((< (length names) 2) (pldy:err (strcat "这个目录里可合并的 PDF 不足 2 个：" d)))
       (T
        (setq out (pldy:merge-dir d names))
        (if out (pldy:done out) (pldy:err "合并失败"))
       )
     )
    )
  )
  (princ)
)

;; ------------------------------------------------------------------
;;  PLDYCLN —— 事后清理：删掉导出目录里所有单页，只留 *_合并_* 文件
;; ------------------------------------------------------------------
(defun pldy:clean-dir (dir / n x f)
  (setq n 0)
  (foreach x (pldy:listpdf dir)
    (if (not (wcmatch (strcase x) "*_合并_*"))
      (progn
        (setq f (pldy:full dir x))
        (if (pldy:filep f)
          (progn
            (vl-catch-all-apply 'vl-file-delete (list f))
            (if (not (pldy:filep f)) (setq n (1+ n)))
          )
        )
      )
    )
  )
  n
)

(defun c:PLDYCLN ( / d n)
  (setq d (pldy:cfgget "EXPORTDIR"))
  (if (or (null d) (= d "")) (setq d (getvar "DWGPREFIX")))
  (if (not (pldy:dirp d))
    (pldy:err (strcat "目录不存在或还没记下来: " d))
    (progn
      (pldy:msg (strcat "清理目录: " (pldy:normdir d)))
      (setq n (pldy:clean-dir d))
      (pldy:msg (strcat "已删掉 " (itoa n) " 个单页 PDF，保留 *_合并_* 文件"))
      (if (> n 0) (pldy:msg "  源文件（dwg 等）没动"))
    )
  )
  (princ)
)
(if (pldy:filep (pldy:bakfile)) (pldy:unmute-pdf))
(princ "\n[PLDY] v3.5 已加载。PLDY=源泉批量打印+合并成一个PDF   PLDYB=仅批量打印   PLDYM=手动合并某文件夹   PLDYCLN=清掉单页只留合并")
(princ)

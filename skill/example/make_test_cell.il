;; Builds TEST_TOP/layout with one violation per example rule, matching
;; example/sample_drc.db, so drcFix can be tried without real data.
;; Change lib and layer names to ones that exist in your tech.
;;   load("make_test_cell.il")  drcFixMakeTestCell("MY_SCRATCH_LIB")

procedure(drcFixMakeTestCell(lib)
  let((cv m1 v1)
    m1 = list("M1" "drawing")
    v1 = list("V1" "drawing")
    cv = dbOpenCellViewByType(lib "TEST_TOP" "layout" "maskLayout" "w")
    unless(cv error("cannot create %s/TEST_TOP/layout\n" lib))
    dbCreateRect(cv m1 list(1.0:2.0  1.08:2.5))      ; width 0.08   (M1.W.1)
    dbCreateRect(cv m1 list(3.0:3.0  3.1:3.1))       ; area  0.01   (M1.A.1)
    dbCreateRect(cv v1 list(5.0:5.0  5.05:5.05))     ; via
    dbCreateRect(cv m1 list(5.01:4.97 5.08:5.08))    ; M1 short on the left (V1.EN.M1)
    dbCreateRect(cv m1 list(6.8:7.0  7.0:7.4))       ; space 0.08   (M1.S.2, report)
    dbCreateRect(cv m1 list(7.08:7.0 7.3:7.4))
    dbSave(cv)
    geOpen(?lib lib ?cell "TEST_TOP" ?view "layout" ?mode "a")))

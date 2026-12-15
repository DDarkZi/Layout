;;=====================================================================
;; drcFix_config.il  -  rule table (EXAMPLE VALUES, replace them)
;;
;; ?rule      check name exactly as in the Calibre results db
;; ?regex t   treat ?rule as a regular expression
;; ?type      'minWidth | 'fillGap | 'minArea | 'enclosure | 'report
;; ?layer     list("layer" "purpose") to patch
;; ?value     minWidth: width (um)   minArea: area (um^2)
;;            enclosure: e  or  list(ex ey)   (um)
;; ?inner     enclosure only: cut layer, e.g. list("V1" "drawing")
;; ?space     optional: refuse a patch that comes within this
;;            distance (um) of another shape on the same layer
;; ?sameShape fillGap only (default t): fill only inside one shape or
;;            two touching rects. nil = fill between any shapes that
;;            are not on different nets. GDS layouts have no nets,
;;            so nil can create SHORTS.
;;
;; Check names and numbers below are placeholders, not a real PDK.
;;=====================================================================

drcFixGrid      = 0.001                 ; manufacturing grid (um)
drcFixMaxGrow   = 0.5                   ; max patch growth (um)
drcFixMarkerLpp = list("y0" "drawing")  ; marker layer, must exist in tech
drcFixMarkAll   = nil

drcFixClearRules()

;; ---- width ----------------------------------------------------------
drcFixAddRule(?rule "M1.W.1"  ?type 'minWidth ?layer list("M1" "drawing")
              ?value 0.10 ?space 0.10)
drcFixAddRule(?rule "M2.W.1"  ?type 'minWidth ?layer list("M2" "drawing")
              ?value 0.10 ?space 0.10)

;; ---- notch / same-shape gap ------------------------------------------
drcFixAddRule(?rule "M1.S.NOTCH" ?type 'fillGap ?layer list("M1" "drawing"))

;; ---- area -----------------------------------------------------------
drcFixAddRule(?rule "M1.A.1"  ?type 'minArea ?layer list("M1" "drawing")
              ?value 0.02 ?space 0.10)
drcFixAddRule(?rule "M2.A.1"  ?type 'minArea ?layer list("M2" "drawing")
              ?value 0.02 ?space 0.10)

;; ---- via enclosure (ex ey) ---------------------------------------------
drcFixAddRule(?rule "V1.EN.M1" ?type 'enclosure ?layer list("M1" "drawing")
              ?inner list("V1" "drawing") ?value list(0.005 0.03) ?space 0.10)
drcFixAddRule(?rule "V1.EN.M2" ?type 'enclosure ?layer list("M2" "drawing")
              ?inner list("V1" "drawing") ?value list(0.03 0.005) ?space 0.10)

;; ---- everything else: marker + log only -----------------------------------
drcFixAddRule(?rule "^M[0-9]+\\.S\\." ?regex t ?type 'report)   ; spacing between nets
drcFixAddRule(?rule "DEN"             ?regex t ?type 'report)   ; density
drcFixAddRule(?rule "ANT"             ?regex t ?type 'report)   ; antenna

printf("drcFix config: %d rule(s) loaded\n" length(drcFixRules))

;;=====================================================================
;; drcFix.il
;;
;; Reads a Calibre DRC ASCII results database and applies simple,
;; rule-driven geometric fixes to the layout open in Virtuoso.
;;
;;   load("drcFix.il")
;;   load("drcFix_config.il")          ; your rule table
;;   drcFixRun("drc.db" ?dryRun t)     ; markers only, no geometry change
;;   drcFixRun("drc.db")               ; apply patches
;;   drcFixUndo()                      ; remove patches of the last run
;;   drcFixClearMarkers()              ; remove markers of the last run
;;
;; Fix types (set per rule with drcFixAddRule):
;;   minWidth  : add a patch so the thin part reaches ?value
;;   fillGap   : fill a notch / same-shape gap (never across nets)
;;   minArea   : stretch a small rect along its long side to ?value
;;   enclosure : grow ?layer around each ?inner cut by ?value
;;   report    : no change, marker + log only
;;
;; Patches are separate rectangles on the same layer-purpose; they are
;; not merged into the original shape (Calibre merges same-layer
;; geometry, so the DRC result is the same and drcFixUndo stays exact).
;; Only shapes at the top level of the open cellview are changed.
;; Re-run DRC and LVS after every run.
;;=====================================================================

;;--------------------------- settings -------------------------------
unless(boundp('drcFixRules)     drcFixRules     = nil)
unless(boundp('drcFixGrid)      drcFixGrid      = 0.001)  ; manufacturing grid (um)
unless(boundp('drcFixMaxGrow)   drcFixMaxGrow   = 0.5)    ; refuse bigger patches (um)
unless(boundp('drcFixMarkerLpp) drcFixMarkerLpp = list("y0" "drawing"))
unless(boundp('drcFixMarkAll)   drcFixMarkAll   = nil)    ; t: mark fixed items too
drcFixLastPatches = nil
drcFixLastMarkers = nil

;;--------------------------- rule table -----------------------------
procedure(drcFixClearRules()
  drcFixRules = nil
  t)

procedure(drcFixAddRule(@key (rule nil) (type 'report) (layer nil)
                             (value nil) (inner nil) (space nil)
                             (regex nil) (sameShape t))
  unless(stringp(rule)
    error("drcFixAddRule: ?rule must be a string\n"))
  unless(memq(type '(minWidth fillGap minArea enclosure report))
    error("drcFixAddRule: unknown ?type %L for rule %s\n" type rule))
  when(!eq(type 'report) && !layer
    error("drcFixAddRule: rule %s needs ?layer\n" rule))
  when(memq(type '(minWidth minArea enclosure)) && !value
    error("drcFixAddRule: rule %s needs ?value\n" rule))
  when(eq(type 'enclosure) && !inner
    error("drcFixAddRule: rule %s needs ?inner (cut layer)\n" rule))
  drcFixRules = append(drcFixRules
    list(list(nil 'rule rule 'type type 'layer layer 'value value
              'inner inner 'space space 'regex regex
              'sameShape sameShape)))
  t)

procedure(drcFix_findRule(name)
  let((found)
    foreach(r drcFixRules
      when(!found
        when(if(r->regex rexMatchp(r->rule name) equal(r->rule name))
          found = r)))
    found))

;;--------------------------- box helpers ----------------------------
;; box = ((llx lly) (urx ury)) in user units (um)

procedure(drcFix_eq(a b)
  abs(a - b) < 1.0e-6)

procedure(drcFix_snapDn(x)
  drcFixGrid * floor(x / drcFixGrid + 1.0e-6))

procedure(drcFix_snapUp(x)
  drcFixGrid * ceiling(x / drcFixGrid - 1.0e-6))

procedure(drcFix_mkBox(x1 y1 x2 y2)
  list(list(min(x1 x2) min(y1 y2)) list(max(x1 x2) max(y1 y2))))

procedure(drcFix_grow(b dx dy)
  list(list(difference(caar(b) dx) difference(cadar(b) dy))
       list(plus(caadr(b) dx) plus(cadadr(b) dy))))

procedure(drcFix_snapOut(b)
  list(list(drcFix_snapDn(caar(b)) drcFix_snapDn(cadar(b)))
       list(drcFix_snapUp(caadr(b)) drcFix_snapUp(cadadr(b)))))

procedure(drcFix_w(b)
  caadr(b) - caar(b))

procedure(drcFix_h(b)
  cadadr(b) - cadar(b))

procedure(drcFix_touch(a b)
  caar(a) <= caadr(b) + 1.0e-6 && caar(b) <= caadr(a) + 1.0e-6 &&
  cadar(a) <= cadadr(b) + 1.0e-6 && cadar(b) <= cadadr(a) + 1.0e-6)

procedure(drcFix_center(b)
  let((cx cy)
    cx = (caar(b) + caadr(b)) / 2.0
    cy = (cadar(b) + cadadr(b)) / 2.0
    list(cx cy)))

procedure(drcFix_boxStr(b)
  if(b
    sprintf(nil "(%.4f %.4f)(%.4f %.4f)" caar(b) cadar(b) caadr(b) cadadr(b))
    "-"))

;;------------------------ results db parser -------------------------
;; Calibre ASCII DRC results database:
;;   <topcell> <precision>
;;   <check name>
;;   <count> <orig count> <n text lines> [date]
;;   <n text lines>
;;   p <ord> <nvertex>      followed by nvertex lines "x y"
;;   e <ord> <nedge>        followed by nedge lines   "x1 y1 x2 y2"
;;   CN <cell> ...          (hierarchical results only)
;; Returns  (top ((check (result ...)) ...))
;;   result = (kind cell points)   points in um

procedure(drcFix_readToks(port)
  let((line toks done)
    while(!done && gets(line port)
      toks = parseString(line)
      when(toks done = t))
    if(done toks nil)))

procedure(drcFix_isNum(s)
  rexMatchp("^-?[0-9.]+$" s))

procedure(drcFixParseDb(file)
  let((port toks top prec rules name cnt nTxt results cell kind nv pts
       i j k line)
    port = infile(file)
    unless(port error("drcFixParseDb: cannot open %s\n" file))
    toks = drcFix_readToks(port)
    unless(toks && cadr(toks) && drcFix_isNum(cadr(toks))
      close(port)
      error("drcFixParseDb: %s is not a Calibre ASCII results db\n" file))
    top = car(toks)
    prec = float(atoi(cadr(toks)))
    rules = nil
    while(toks = drcFix_readToks(port)
      name = buildString(toks " ")
      toks = drcFix_readToks(port)
      cnt = if(toks atoi(car(toks)) 0)
      nTxt = if(toks && caddr(toks) atoi(caddr(toks)) 0)
      for(j 1 nTxt gets(line port))
      results = nil
      cell = top
      i = 0
      while(i < cnt && (toks = drcFix_readToks(port))
        cond(
          (equal(car(toks) "CN")
            cell = cadr(toks))
          ((equal(car(toks) "p") || equal(car(toks) "e"))
            kind = car(toks)
            nv = atoi(caddr(toks))
            pts = nil
            k = 0
            while(k < nv && (toks = drcFix_readToks(port))
              when(drcFix_isNum(car(toks))
                pts = cons(mapcar(lambda((s) atof(s) / prec) toks) pts)
                k = k + 1))
            results = cons(list(kind cell reverse(pts)) results)
            i = i + 1)
          (t nil)))                         ; property lines etc.
      rules = cons(list(name reverse(results)) rules))
    close(port)
    list(top reverse(rules))))

;;----------------------- violation geometry -------------------------
;; Returns (box axis gap) or nil.
;;   edge pair, parallel, overlapping projection:
;;     box  = region between the two edges
;;     axis = 'x if the gap is measured along x, 'y otherwise
;;   polygon: box = bbox, axis/gap = its narrow side

procedure(drcFix_rawBox(res)
  let((xs ys)
    foreach(p caddr(res)
      xs = cons(nth(0 p) xs)
      ys = cons(nth(1 p) ys)
      when(length(p) == 4
        xs = cons(nth(2 p) xs)
        ys = cons(nth(3 p) ys)))
    when(xs
      drcFix_mkBox(apply('min xs) apply('min ys)
                   apply('max xs) apply('max ys)))))

procedure(drcFix_violGeom(res)
  let((kind pts e1 e2 lo hi a b bx)
    kind = car(res)
    pts = caddr(res)
    cond(
      ((equal(kind "e") && length(pts) == 2 &&
        length(car(pts)) == 4 && length(cadr(pts)) == 4)
        e1 = car(pts)
        e2 = cadr(pts)
        cond(
          ;; two horizontal edges -> gap along y
          ((drcFix_eq(nth(1 e1) nth(3 e1)) && drcFix_eq(nth(1 e2) nth(3 e2)))
            lo = max(min(nth(0 e1) nth(2 e1)) min(nth(0 e2) nth(2 e2)))
            hi = min(max(nth(0 e1) nth(2 e1)) max(nth(0 e2) nth(2 e2)))
            a = nth(1 e1)
            b = nth(1 e2)
            if(hi - lo > 1.0e-6
              list(drcFix_mkBox(lo a hi b) 'y abs(a - b))
              nil))
          ;; two vertical edges -> gap along x
          ((drcFix_eq(nth(0 e1) nth(2 e1)) && drcFix_eq(nth(0 e2) nth(2 e2)))
            lo = max(min(nth(1 e1) nth(3 e1)) min(nth(1 e2) nth(3 e2)))
            hi = min(max(nth(1 e1) nth(3 e1)) max(nth(1 e2) nth(3 e2)))
            a = nth(0 e1)
            b = nth(0 e2)
            if(hi - lo > 1.0e-6
              list(drcFix_mkBox(a lo b hi) 'x abs(a - b))
              nil))
          (t nil)))                         ; corner / diagonal
      (t
        bx = drcFix_rawBox(res)
        cond(
          ((!bx) nil)
          ((drcFix_w(bx) < 1.0e-6 || drcFix_h(bx) < 1.0e-6) nil)
          ((drcFix_w(bx) < drcFix_h(bx)) list(bx 'x drcFix_w(bx)))
          (t list(bx 'y drcFix_h(bx))))))))

;;------------------------- db queries --------------------------------

procedure(drcFix_shapesIn(cv box lpp)
  let((e)
    e = drcFixGrid / 2.0
    setof(s dbGetOverlaps(cv drcFix_grow(box e e) lpp)
      member(s~>objType '("rect" "polygon" "path" "pathSeg")))))

procedure(drcFix_instsIn(cv box)
  setof(o dbGetOverlaps(cv box)
    member(o~>objType '("inst" "mosaic"))))

procedure(drcFix_viasIn(cv box)
  setof(o dbGetOverlaps(cv box)
    member(o~>objType '("stdVia" "customVia"))))

;; shapes on lpp inside patch (grown by space) that do not touch anchor
procedure(drcFix_foreign(cv lpp patch anchor space)
  let((zone)
    zone = if(space drcFix_grow(patch space space) patch)
    setof(s drcFix_shapesIn(cv zone lpp) !drcFix_touch(s~>bBox anchor))))

procedure(drcFix_noShapeMsg(cv box)
  if(drcFix_instsIn(cv box)
    "shape is inside a sub-cell instance (fix it in that cell)"
    "no top-level shape found on layer"))

procedure(drcFix_makePatch(cv lpp box dryRun)
  let((s)
    if(dryRun
      t
      progn(
        s = dbCreateRect(cv lpp box)
        when(s drcFixLastPatches = cons(s drcFixLastPatches))
        s))))

procedure(drcFix_commit(cv lpp patch dryRun msg)
  if(drcFix_makePatch(cv lpp patch dryRun)
    list(if(dryRun "DRY" "FIXED") msg patch)
    list("SKIP" "dbCreateRect failed" patch)))

;;----------------------------- fixes ---------------------------------
;; Each returns (status message box); status is
;; "FIXED" "DRY" "SKIP" or "REPORT".

procedure(drcFix_doMinWidth(cv r g dryRun)
  let((box axis gap lpp need patch foreign)
    box  = car(g)
    axis = cadr(g)
    gap  = caddr(g)
    lpp  = r->layer
    need = r->value - gap
    cond(
      ((need <= 1.0e-6)
        list("SKIP" "width already meets rule value" box))
      ((need > drcFixMaxGrow)
        list("SKIP" sprintf(nil "needs %.4f um > drcFixMaxGrow" need) box))
      ((!drcFix_shapesIn(cv box lpp))
        list("SKIP" drcFix_noShapeMsg(cv box) box))
      (t
        patch = drcFix_snapOut(
          if(eq(axis 'x)
            drcFix_grow(box need / 2.0 0.0)
            drcFix_grow(box 0.0 need / 2.0)))
        foreign = drcFix_foreign(cv lpp patch box r->space)
        if(foreign
          list("SKIP" sprintf(nil "patch would reach %d other shape(s)"
                              length(foreign)) patch)
          drcFix_commit(cv lpp patch dryRun
            sprintf(nil "width +%.4f along %L" need axis)))))))

;; two rects form one connected piece of metal?
procedure(drcFix_connected2(sides)
  length(sides) == 2 &&
  equal(car(sides)~>objType "rect") && equal(cadr(sides)~>objType "rect") &&
  drcFix_touch(car(sides)~>bBox cadr(sides)~>bBox))

procedure(drcFix_doFillGap(cv r g dryRun)
  let((box gap lpp sides nets patch foreign)
    box = car(g)
    gap = caddr(g)
    lpp = r->layer
    sides = drcFix_shapesIn(cv box lpp)
    nets = nil
    foreach(s sides
      when(s~>net && !member(s~>net~>name nets)
        nets = cons(s~>net~>name nets)))
    cond(
      ((gap > drcFixMaxGrow)
        list("SKIP" sprintf(nil "gap %.4f um > drcFixMaxGrow" gap) box))
      ((!sides)
        list("SKIP" drcFix_noShapeMsg(cv box) box))
      ((length(nets) > 1)
        list("SKIP" "shapes on different nets" box))
      ((r->sameShape && length(sides) > 1 && !drcFix_connected2(sides))
        list("SKIP" sprintf(nil "gap is between %d separate shapes (sameShape)"
                            length(sides)) box))
      (t
        patch = drcFix_snapOut(box)
        foreign = setof(s drcFix_shapesIn(cv patch lpp) !member(s sides))
        if(foreign
          list("SKIP" sprintf(nil "fill would reach %d other shape(s)"
                              length(foreign)) patch)
          drcFix_commit(cv lpp patch dryRun
            sprintf(nil "gap %.4f filled" gap)))))))

procedure(drcFix_doMinArea(cv r g dryRun)
  let((box lpp all s b w h area need d patch foreign)
    box = car(g)
    lpp = r->layer
    all = drcFix_shapesIn(cv box lpp)
    cond(
      ((!all)
        list("SKIP" drcFix_noShapeMsg(cv box) box))
      ((length(all) != 1)
        list("SKIP" sprintf(nil "expected 1 shape, found %d" length(all)) box))
      ((!equal(car(all)~>objType "rect"))
        list("SKIP" sprintf(nil "shape is a %s, only rects are stretched"
                            car(all)~>objType) box))
      (t
        s = car(all)
        b = s~>bBox
        w = drcFix_w(b)
        h = drcFix_h(b)
        area = w * h
        need = r->value
        cond(
          ((area >= need - 1.0e-9)
            list("SKIP" "area already meets rule value" b))
          (t
            if(w >= h
              then d = (need / h - w) / 2.0
              else d = (need / w - h) / 2.0)
            cond(
              ((d > drcFixMaxGrow)
                list("SKIP" sprintf(nil "needs %.4f um per side > drcFixMaxGrow" d) b))
              (t
                patch = drcFix_snapOut(
                  if(w >= h drcFix_grow(b d 0.0) drcFix_grow(b 0.0 d)))
                foreign = drcFix_foreign(cv lpp patch b r->space)
                if(foreign
                  list("SKIP" sprintf(nil "stretch would reach %d other shape(s)"
                                      length(foreign)) patch)
                  drcFix_commit(cv lpp patch dryRun
                    sprintf(nil "area %.5f -> >= %.5f" area need)))))))))))

procedure(drcFix_doEnclosure(cv r g dryRun)
  let((box outer inner ex ey cuts patch foreign nOk nBad res)
    box   = car(g)
    outer = r->layer
    inner = r->inner
    ex = if(listp(r->value) car(r->value) r->value)
    ey = if(listp(r->value) cadr(r->value) r->value)
    cuts = drcFix_shapesIn(cv box inner)
    nOk = 0
    nBad = 0
    cond(
      ((and(!cuts drcFix_viasIn(cv box)))
        list("SKIP" "via object (stdVia/customVia): edit its enclosure parameters" box))
      ((!cuts)
        list("SKIP" drcFix_noShapeMsg(cv box) box))
      ((max(ex ey) > drcFixMaxGrow)
        list("SKIP" "enclosure value > drcFixMaxGrow" box))
      (t
        foreach(c cuts
          patch = drcFix_snapOut(drcFix_grow(c~>bBox ex ey))
          foreign = drcFix_foreign(cv outer patch c~>bBox r->space)
          if(!foreign && drcFix_makePatch(cv outer patch dryRun)
            then nOk = nOk + 1
            else nBad = nBad + 1))
        res = sprintf(nil "%d cut(s) enclosed, %d skipped (other shapes too close)"
                      nOk nBad)
        if(nOk > 0
          list(if(dryRun "DRY" "FIXED") res box)
          list("SKIP" res box))))))

;;------------------------------ markers -------------------------------

procedure(drcFix_mark(cv box text)
  let((b rect lbl)
    b = box
    when(drcFix_w(b) < 0.01 || drcFix_h(b) < 0.01
      b = drcFix_grow(b 0.01 0.01))
    rect = dbCreateRect(cv drcFixMarkerLpp b)
    lbl  = dbCreateLabel(cv drcFixMarkerLpp drcFix_center(b) text
                         "centerCenter" "R0" "stick" 0.02)
    when(rect drcFixLastMarkers = cons(rect drcFixLastMarkers))
    when(lbl  drcFixLastMarkers = cons(lbl drcFixLastMarkers))
    t))

;;------------------------------- main ---------------------------------

procedure(drcFixRun(dbFile @key (cv nil) (dryRun nil)
                           (logFile "./drcFix.log") (mark t))
  let((db top port rule g st tag box cell
       nFix nDry nSkip nRep nUnm)
    unless(cv cv = geGetEditCellView())
    unless(cv
      error("drcFixRun: no cellview. Open the layout in edit mode first.\n"))
    unless(member(cv~>mode '("a" "w"))
      error("drcFixRun: %s is open read-only\n" cv~>cellName))
    unless(drcFixRules
      error("drcFixRun: rule table is empty. Load drcFix_config.il first.\n"))
    db  = drcFixParseDb(dbFile)
    top = car(db)
    unless(equal(top cv~>cellName)
      warn("drcFixRun: results top cell %s != open cell %s, continuing\n"
           top cv~>cellName))
    port = outfile(logFile)
    unless(port error("drcFixRun: cannot write %s\n" logFile))
    drcFixLastPatches = nil
    drcFixLastMarkers = nil
    nFix = 0  nDry = 0  nSkip = 0  nRep = 0  nUnm = 0
    fprintf(port "# drcFix  db=%s  cell=%s/%s/%s  dryRun=%L  grid=%g\n"
            dbFile cv~>libName cv~>cellName cv~>viewName dryRun drcFixGrid)
    foreach(chk cadr(db)
      rule = drcFix_findRule(car(chk))
      foreach(res cadr(chk)
        cell = cadr(res)
        g = drcFix_violGeom(res)
        st = cond(
          ((!equal(cell top))
            list("SKIP" sprintf(nil "result is in cell %s (write flat results)" cell) nil))
          ((!rule)
            list("UNMAPPED" "no entry in rule table" nil))
          ((eq(rule->type 'report))
            list("REPORT" "manual fix" nil))
          ((!g)
            list("SKIP" "geometry not handled (corner/diagonal/single edge)" nil))
          ((eq(rule->type 'minWidth))  drcFix_doMinWidth(cv rule g dryRun))
          ((eq(rule->type 'fillGap))   drcFix_doFillGap(cv rule g dryRun))
          ((eq(rule->type 'minArea))   drcFix_doMinArea(cv rule g dryRun))
          ((eq(rule->type 'enclosure)) drcFix_doEnclosure(cv rule g dryRun))
          (t list("SKIP" "unknown fix type" nil)))
        tag = car(st)
        box = or(caddr(st) drcFix_rawBox(res))
        cond(
          ((equal(tag "FIXED"))    nFix  = nFix + 1)
          ((equal(tag "DRY"))      nDry  = nDry + 1)
          ((equal(tag "REPORT"))   nRep  = nRep + 1)
          ((equal(tag "UNMAPPED")) nUnm  = nUnm + 1)
          (t                       nSkip = nSkip + 1))
        fprintf(port "%-8s %-24s %s  %s\n" tag car(chk) drcFix_boxStr(box) cadr(st))
        when(mark && box && (!equal(tag "FIXED") || drcFixMarkAll)
          drcFix_mark(cv box sprintf(nil "%s:%s" tag car(chk))))))
    fprintf(port "# FIXED=%d DRY=%d SKIP=%d REPORT=%d UNMAPPED=%d\n"
            nFix nDry nSkip nRep nUnm)
    close(port)
    printf("drcFixRun: FIXED=%d DRY=%d SKIP=%d REPORT=%d UNMAPPED=%d  (log: %s)\n"
           nFix nDry nSkip nRep nUnm logFile)
    when(nFix > 0
      printf("drcFixRun: not saved. Check, then save and re-run DRC + LVS. drcFixUndo() reverts.\n"))
    list(nFix nDry nSkip nRep nUnm)))

;;------------------------------- undo ---------------------------------

procedure(drcFix_deleteAll(objs)
  let((n)
    n = 0
    foreach(o objs
      when(dbValidP(o)
        dbDeleteObject(o)
        n = n + 1))
    n))

procedure(drcFixUndo()
  let((n)
    n = drcFix_deleteAll(drcFixLastPatches)
    drcFixLastPatches = nil
    printf("drcFixUndo: removed %d patch(es)\n" n)
    n))

procedure(drcFixClearMarkers()
  let((n)
    n = drcFix_deleteAll(drcFixLastMarkers)
    drcFixLastMarkers = nil
    printf("drcFixClearMarkers: removed %d marker object(s)\n" n)
    n))

;; Deletes EVERY shape on drcFixMarkerLpp in the cellview, including
;; markers from earlier sessions. Use only if that layer is reserved.
procedure(drcFixClearAllMarkers(@optional (cv geGetEditCellView()))
  let((n)
    n = 0
    foreach(lp cv~>lpps
      when(equal(lp~>layerName car(drcFixMarkerLpp)) &&
           equal(lp~>purpose cadr(drcFixMarkerLpp))
        n = n + drcFix_deleteAll(lp~>shapes)))
    printf("drcFixClearAllMarkers: removed %d shape(s) on %L\n" n drcFixMarkerLpp)
    n))

printf("drcFix loaded: drcFixRun(\"drc.db\" ?dryRun t) | drcFixUndo() | drcFixClearMarkers()\n")

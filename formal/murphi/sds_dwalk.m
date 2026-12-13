-- sds_dwalk.m: superdupersparc L1D D-side page walk and one-entry fault cache
-- (l1d.sv r_walk_* / r_fc_*, exec.sv BLK_TLB release), abstracted.
--
-- A handful of memory ops in ROB order, each to a page that is mapped or not
-- (chosen at the start).  The LSU issues the oldest eligible op (exec.sv
-- w_mem_sched_oldest_ready) into a short in-order pipe to the L1D lookup; ops
-- already in the pipe are looked up later, possibly after a walk has answered.
-- At the lookup (l1d.sv port 2):
--   dtlb hit                        -> done
--   fault cached for the page and
--   no walk out                     -> done with the fault (t_fc_use)
--   miss                            -> BLK_TLB back to the LSU; a walk starts if
--                                      none is out and (HEADONLY) no fault is
--                                      cached or the op is the ROB head
-- A BLK_TLB op is eligible again whenever no walk is out (mem_tlb_busy low).
-- The walk answers at any time: a refill goes into the dtlb (round robin), a
-- fault into the fault cache (not if a restart happened while it was out).
-- Starting a walk drops the cached fault.  The ROB head retires when done; if
-- it is done with a fault it traps: the handler maps the page and the pipe
-- restarts from it (every op squashed, the fault cache dropped).
--
-- PARK=1 instead models somerset's park: a miss with the walker free holds the
-- port until its own walk answers and takes the verdict (refill or fault)
-- directly; nothing else is looked up meanwhile.
--
-- Property: livelock = walks keep starting while the ROB head neither retires
-- nor traps.  nwalk counts walk starts since the head last made progress and
-- must stay below BOUND (each op can need at most a couple of walks before the
-- head moves, so a long run of walks is a cycle).

const
  NOPS: 4;        -- memory ops in the ROB
  NPG: 4;         -- pages
  NTLB: 2;        -- dtlb entries
  PIPE: 2;        -- requests between the LSU and the lookup
  BOUND: 12;      -- walk starts without head progress
  HEADONLY: 1;    -- 1 = a9db9d9 (only the head may walk while a fault is cached)
  PARK: 0;        -- 1 = somerset-style park instead of the fault cache

type
  OpId: 0..NOPS-1;
  Pg: 0..NPG-1;
  TIdx: 0..NTLB-1;
  OpSt: enum {IDLE, INFL, BLK, PARKED, DONE_OK, DONE_FLT};

var
  prog: array[OpId] of Pg;          -- each op's page
  initmap: array[Pg] of boolean;    -- the mapping at the start of an iteration
  mapped: array[Pg] of boolean;
  st: array[OpId] of OpSt;
  rdy: array[OpId] of boolean;      -- address operands ready (sticky)
  head: OpId;                       -- the ROB head
  tlbv: array[TIdx] of boolean;
  tlbp: array[TIdx] of Pg;
  rr: TIdx;
  pipe: array[0..PIPE-1] of OpId;
  pn: 0..PIPE;
  wbusy: boolean;                   -- r_walk_busy
  wpg: Pg;                          -- r_walk_va's page
  wstale: boolean;                  -- r_walk_stale
  pkv: boolean;                     -- PARK: a parked op waits on the walk
  pkop: OpId;
  fcv: boolean;                     -- r_fc_valid
  fcpg: Pg;                         -- r_fc_vpn
  nwalk: 0..BOUND;

function tlb_hit(p: Pg): boolean;
begin
  for t: TIdx do
    if tlbv[t] & tlbp[t] = p then
      return true;
    endif;
  endfor;
  return false;
end;

function eligible(i: OpId): boolean;
begin
  return i >= head & rdy[i] & (st[i] = IDLE | (st[i] = BLK & !wbusy));
end;

function any_eligible(): boolean;
begin
  for i: OpId do
    if eligible(i) then
      return true;
    endif;
  endfor;
  return false;
end;

function oldest_eligible(): OpId;
begin
  for i: OpId do
    if eligible(i) then
      return i;
    endif;
  endfor;
  error "no eligible op";
  return 0;
end;

procedure walk_start(p: Pg);
begin
  wbusy := true;
  wpg := p;
  wstale := false;
  fcv := false;
  if nwalk < BOUND then
    nwalk := nwalk + 1;
  endif;
end;

procedure pipe_pop();
begin
  for k: 0..PIPE-2 do
    pipe[k] := pipe[k+1];
  endfor;
  pipe[PIPE-1] := 0;
  pn := pn - 1;
end;

-- squash every op from the head on (a trap at the head)
procedure restart();
begin
  for i: OpId do
    if i >= head then
      st[i] := IDLE;
      rdy[i] := false;
    endif;
  endfor;
  for k: 0..PIPE-1 do
    pipe[k] := 0;
  endfor;
  pn := 0;
  fcv := false;
  if wbusy then
    wstale := true;
  endif;
  pkv := false;
end;

ruleset pr0: Pg; pr1: Pg; pr2: Pg; pr3: Pg; m0: boolean; m1: boolean; m2: boolean; m3: boolean do
startstate "init"
begin
  prog[0] := pr0; prog[1] := pr1; prog[2] := pr2; prog[3] := pr3;
  initmap[0] := m0; initmap[1] := m1; initmap[2] := m2; initmap[3] := m3;
  for p: Pg do
    mapped[p] := initmap[p];
  endfor;
  for i: OpId do
    st[i] := IDLE;
    rdy[i] := false;
  endfor;
  head := 0;
  for t: TIdx do
    tlbv[t] := false;
    tlbp[t] := 0;
  endfor;
  rr := 0;
  for k: 0..PIPE-1 do
    pipe[k] := 0;
  endfor;
  pn := 0;
  wbusy := false;
  wpg := 0;
  wstale := false;
  pkv := false;
  pkop := 0;
  fcv := false;
  fcpg := 0;
  nwalk := 0;
end;
endruleset;

-- an op's address becomes ready (any time, any order)
ruleset i: OpId do
rule "ready"
  i >= head & !rdy[i]
==>
begin
  rdy[i] := true;
end;
endruleset;

-- the LSU issues the oldest eligible op
rule "issue"
  pn < PIPE & any_eligible()
==>
var i: OpId;
begin
  i := oldest_eligible();
  st[i] := INFL;
  pipe[pn] := i;
  pn := pn + 1;
end;

-- the L1D looks up the oldest request in the pipe
rule "lookup"
  pn > 0 & !(PARK = 1 & pkv)
==>
var i: OpId; p: Pg;
begin
  i := pipe[0];
  p := prog[i];
  pipe_pop();
  if tlb_hit(p) then
    st[i] := DONE_OK;
  elsif PARK = 0 & fcv & fcpg = p & !wbusy then
    st[i] := DONE_FLT;
    fcv := false;
  elsif PARK = 1 & !wbusy then
    st[i] := PARKED;
    pkv := true;
    pkop := i;
    walk_start(p);
  elsif PARK = 1 then
    -- a walk left over from before a restart: bounce until it answers
    st[i] := BLK;
  else
    st[i] := BLK;
    if !wbusy & (HEADONLY = 0 | !fcv | i = head) then
      walk_start(p);
    endif;
  endif;
end;

-- the walk answers
rule "walk_rsp"
  wbusy
==>
begin
  wbusy := false;
  if mapped[wpg] then
    tlbv[rr] := true;
    tlbp[rr] := wpg;
    rr := (rr + 1) % NTLB;
    if pkv then
      st[pkop] := DONE_OK;
    endif;
  else
    if PARK = 0 & !wstale then
      fcv := true;
      fcpg := wpg;
    endif;
    if pkv then
      st[pkop] := DONE_FLT;
    endif;
  endif;
  pkv := false;
  wstale := false;
end;

-- the head retires, or traps on its fault
rule "retire"
  st[head] = DONE_OK & (head != NOPS-1 | !wbusy)
==>
begin
  nwalk := 0;
  if head = NOPS-1 then
    -- the iteration is done (no walk out): start it again from the initial
    -- mapping, the dtlb flushed
    for p: Pg do
      mapped[p] := initmap[p];
    endfor;
    for t: TIdx do
      tlbv[t] := false;
    endfor;
    head := 0;
    restart();
  else
    head := head + 1;
  endif;
end;

rule "trap"
  st[head] = DONE_FLT
==>
begin
  nwalk := 0;
  mapped[prog[head]] := true;
  restart();
end;

invariant "no walk livelock"
  nwalk < BOUND;

invariant "a parked op is in flight"
  !(pkv & st[pkop] != PARKED);

# AGENTS.md

Notes for working on the cperl internals, esp. the compiler in `op.c`.

## Build a debugging perl

All `-D` flags below need a `-DDEBUGGING` build, `-g3` keeps the macros
for gdb:

    sh ./Configure -des -Dusedevel -Uversiononly -DDEBUGGING -Doptimize=-g3 \
        -Dman1dir=none -Dman3dir=none
    make -j4 miniperl     # enough for most compiler work
    make -j4              # perl, extensions and B

- Most compiler work only needs `./miniperl -Ilib`. `op.c` is compiled
  twice, as `opmini.o` and `op.o`.
- After changing `embed.fnc` run `perl regen/embed.pl` (or
  `./miniperl -Ilib regen/embed.pl`) to update `embed.h` and `proto.h`.
  Check the diff: it must only touch the changed declarations.
- After changing `regen/opcodes` run `perl regen/opcode.pl`.
- After changing `perly.y` run `regen_perly.pl` with `./perl -Ilib` and
  bison 3.0.x (newer bison versions are rejected).
- Recent gcc (>= 14) errors on old pointer mismatches in `perl.c`; build
  with `make OPTIMIZE='-g3 -Wno-error=incompatible-pointer-types'`.
- When `config.h` changed, stale objects in `libperl.a` are not always
  rebuilt: `rm -f *.o libperl.a`.

## The -D debugging flags

`perl -D<letters>` or `perl -D<number>`, the full list is in `perl -Dh`
and `perlrun`. Output goes to stderr, prefixed with `(file:line)` for the
compile-time messages. For the compiler the important ones:

| Flag           | What                                                                                                                                                |
| -------------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
| `-Dx`          | Dump the final optrees of the main program and all perl subs after compilation, BEGIN/END blocks when they are defined, string evals when compiled. |
| `-DB`          | As `-Dx` for the subs, including XS.                                                                                                                |
| `-Dk`          | cperl: trace the `ck_*` check functions and the optimizers: constant folding, type promotions, static method resolution, the sub inliner.           |
| `-Dkv`         | Also the verbose `DEBUG_kv` messages; the inliner dumps its cached and inlined optrees.                                                             |
| `-DX` / `-DXv` | Pad (scratchpad) allocation: which op got which `TARG`, lexical names, pad dumps.                                                                   |
| `-DS`          | Op slab allocation and freeing.                                                                                                                     |
| `-Dt`          | Trace execution, op by op. With `-Dts` also the stack.                                                                                              |
| `-Ds` / `-Dsv` | Stack snapshots / all stacks.                                                                                                                       |
| `-Dl`          | Context stack: enter/leave of blocks, loops, subs.                                                                                                  |
| `-Dq`          | Do not print the `EXECUTING...` line.                                                                                                               |
| `-Dv`          | Verbose, more details for other flags.                                                                                                              |

Typical combinations:

    ./miniperl -Ilib -Dx  -e 'my $x = 1; print $x + 2'      # optree
    ./miniperl -Ilib -Dk  t.pl 2>&1 | grep inline            # inliner decisions
    ./miniperl -Ilib -Dkv t.pl                               # + inlined trees
    ./miniperl -Ilib -DXv t.pl                               # pad slots
    ./miniperl -Ilib -Dtq -e 'print 1+$ARGV[0]' 2            # run-time trace

Without `-Ilib` miniperl skips `lib/buildcustomize.pl`, so `-Dx` shows
only your own code.

### Reading `-Dx` output

    9    +-sassign BINOP(0x1077d8f8) ===> 10 [nextstate 0x1077ebc0]
         | FLAGS = 0x45 (VOID,KIDS,STACKED,SLABBED,MORESIB)
         | PRIVATE = (0x2)
         | |
    11   | +-add BINOP(0x1077d780) ===> 12 [padsv 0x1077bc80]
         | | TARG = 3
    8    | | +-padsv OP(0x1077f208) ===> 13 [const 0x1077f248]

- The tree is printed in sibling order (`op_first`/`op_sibparent`), the
  number in front is the execution order, `===> N [name addr]` is the
  `op_next` pointer. `OTHER ===>` is the `op_other` branch of a LOGOP.
- `null (ex-rv2sv)` is a nulled op, `op_targ` holds the old type. Nulled
  ops are skipped by `op_next` after the peephole optimizer.
- `TARG` is the pad index (for `pad*` ops the lexical, else the target
  temp), `PAD = $x` its name. `FLAGS`/`PRIVATE` are `op_flags`/`op_private`.
- `-Dx` shows the tree *after* `optimize_optree`, the peephole optimizer
  (`rpeep`) and `finalize_optree`. Many ops there do not exist at
  `ck_*` time: `padrange`, `multideref`, `multiconcat`, `signature`,
  `aelemfast`. To see the pristine tree use `-Dkv` in the inliner, or add
  a `DEBUG_kv(op_dump(o))` where you need it.

### In the code and in gdb

- `DEBUG_k(Perl_deb(aTHX_ "fmt\n", ...))` prints with the `(file:line)`
  prefix only with `-Dk`, `DEBUG_kv(...)` only with `-Dkv`. Same for the
  other letters: `DEBUG_x`, `DEBUG_X`, `DEBUG_Xv`, ...
- `op_dump(o)` dumps an optree, `sv_dump(sv)` an SV, and
  `padlist_dump(CvPADLIST(cv))` the pad names and values (as with `-DXv`).
  In gdb on non-threaded builds: `call Perl_op_dump(o)`,
  `call Perl_sv_dump(sv)`; with threads pass `my_perl` first:
  `call Perl_op_dump(my_perl, o)`.
- `Devel::Peek::Dump(\&sub)` shows `INLINE = 0x...` for subs with an
  inliner cache, and the `INLINABLE` flag.
- With the full perl: `./perl -Ilib -MO=Concise,-exec,sub -e ...`.

## The sub inliner (`PERL_INLINE_SUBS`)

Enabled in `perl.h`, code in `op.c` under `#ifdef PERL_INLINE_SUBS`.
`no inline;` (`lib/inline.pm`) disables it lexically, via `$^H{inline}`.

1. `S_process_optree` calls `cv_inline_cache(cv, root, start)` with the
   pristine, linked but unoptimized optree of each new named sub. It is
   checked by `S_inline_walk`, and if inlinable cloned by
   `S_inline_clone` into `CvINLINE(cv)`, and `CvINLINABLE` is set.
   `cv_undef` frees it.
2. `optimize_op` calls `cv_do_inline(entersub)` for each call, when the
   context of the call is final and the caller's optree is linked. For
   calls to `CvINLINABLE` subs with the default call checker, not as
   lvalue, it clones `CvINLINE(cv)` with all pad slots remapped into the
   caller's pad (named lexicals get hidden names which are never in
   scope, targets new temps), replaces the `@_` accesses with the args
   (`S_inline_replace`, using `op_sibling_splice` and relinking
   `op_next`/`op_other`), and replaces the call by the guarded
   `cond_expr(cvcheck, INLINED, CALL, CALLCOP)`. `INLINED` is either a
   `do { }` block (`null(leave(enter, ...))`), or a bare expression
   `ex-lineseq(setstate, EXPR, keepstate)`: `setstate` (the sub's cloned
   nextstate) sets `PL_curcop` for die, warn and caller without the
   stack/temps reset of `nextstate`, `keepstate` (a copy of the caller's
   cop) restores it, unless a `nextstate` follows. The context
   of the call is applied with the warnings of the involved cops off. With
   hidden lexicals for the args the guard is wrapped into a `do { }`
   block which assigns them first, and the call uses them. The
   `pushmark` of the call is reused as first op (`ex-pushmark` or
   `enter`), so the links into the call stay valid; the call gets a new
   one.
3. The frame of the inlined sub for `caller` (cperl #459): the cloned
   statements of the sub are marked `OPpCOP_INLINED`, and `CALLCOP`, a
   never executed `keepstate` copy of the caller's cop, is the last kid
   of the guard. When a sub is called from the inlined code (a
   `__DIE__`/`__WARN__` handler, tie, overload, DESTROY), its frame's
   `blk_oldcop` is such a statement. `pp_caller` (`S_caller_frame`, not
   the `caller_cx` API) then reports an extra frame after it: the
   inlined CV from the `cvcheck` pad slot in the frame's `prevcomppad`,
   called from `CALLCOP`, with the context of `CALL` and its args as
   `@DB::args`, the constants and (hidden) lexicals in that pad. So
   Carp and stack traces are the same as without inlining.

`-Dk` prints why a sub is `not inlinable` or why a call was skipped.

Inlinable: max `PERL_MAX_INLINE_OPS` (10) counted ops, `@_` only via
`$_[N]`, unconditional `shift`/`pop`, rvalue `@_`; no sub calls (they would
see a missing `caller` frame), no loops, no `return` except as last
statement, no `caller`, `wantarray`, `goto`, `eval`, `sort`, regexes,
`die`, `warn` (handlers and stack traces need the frame),
closures, `state` vars, signatures, lvalue or method subs. Call args must be
scalars; constants and lexicals are used directly (aliased), others are
evaluated once into hidden lexicals.

`cvcheck` (`pp_cvcheck`) pushes true if the GV of the call still holds
the inlined CV, kept in a const pad slot at its `op_targ`. Else the
original call is done, e.g. after Memoize, a redefinition or `local
*name`. `cv_undef` sets the sticky `CvNOINLINE`, as the same CV may get
a new body; such subs are not inlined again. `cv_do_inline` skips the
fallback call of a guard.

## The loop unroller

Also under `PERL_INLINE_SUBS`, it reuses the inliner's cloner
(`S_inline_clone_tree`, `S_inline_clone_links`, `S_inline_replace`,
`S_inline_relink`, `S_inline_pad_hidden`). `no unroll;`
(`lib/unroll.pm`) disables it lexically, via `$^H{unroll}`. The old WIP
stub in `newFOROP` was on the branch `feature/unroll-loops` (2017).

`optimize_op` calls `unroll_loop(leaveloop)` top-down for each loop,
when the context of the loop is known and the optree is linked, before
the peephole optimizer, so the copies are optimized like written code
(and calls in them inlined). `S_unroll_loop` takes `foreach` loops in
void context (a statement, not the value of a sub) over a constant
integer range (`iter_lazyiv`, also after constant folding: `0..N-1`)
or a list of constants (`iter`), with max `PERL_MAX_UNROLL_LOOP_COUNT`
(8) iterations, and max `PERL_MAX_UNROLL_OPS` (200) ops in all copies.
`S_unroll_walk` checks the body and records the uses of a lexical loop
variable. Rejected: loop control (`next`, `last`, `redo`, `goto`,
`dump`), labels (also of the loop), a `continue` block, nested loops
(the inner one is unrolled), `eval`, closures and lexical subs, `state`,
`given`/`when`, sort blocks, ops the cloner can't copy (regex ops, `tr`,
`split`, ...), `return` in an lvalue sub, a lexical `$_`, the debugger.

Each copy is a clone of the body `lineseq` with its `unstack`, in the
same pad with the same lexicals, but new targets (the peephole
optimizer may free the target of an op, while another copy still uses
it). If all uses of a lexical loop variable are plain rvalues (no
`OPf_MOD`/`OPf_REF`, not in the args of `map`, `grep`, `sort`), they
are replaced by the constant; for a range the value is a new
`PADTMP|READONLY` IV, as a folded constant. Then the copies are just
concatenated:

    for my $i (0..2) { $s += $a[$i] }  =>  $s += $a[0]; $s += $a[1]; ...

Else, and for a global loop variable (`$_`, `for $x`), only over a list
of constants (for a range each value needs a fresh copy by `srefgen`,
measured 50-140% slower than the loop, so it is skipped: `global/lvalue
loop variable of a range`), each copy is preceded by a refaliasing
assignment, built without `ck_refassign`:
`refassign(srefgen(const), gv)` (`\local $_ = \V`) or
`refassign(srefgen(const))` with a hidden lexical `op_targ` (`\my $h =
\V`), always with `OPpLVAL_INTRO`. `\CONST` of a read-only list element
is folded to a reference to it (aliased, read-only as in the loop), a
`PADTMP` range value is copied by `srefgen` (fresh and modifiable as in
the loop). With such an alias, or when the body declares lexicals or
localizes something, the copies are in a block `leave(enter, ...)`, and
the cloned `unstack` ops stay between them: `pp_unstack` leaves the
scope of each iteration (`CX_LEAVE_SCOPE` of the block), so the
lexicals of the body are freed and its `local`s restored after each
iteration, and the next alias localizes again. The last `unstack` is
removed, the `leave` restores `$_`.

The first executed op of the loop, the pushmark of the list of
`enteriter`, becomes the first op of the unrolled code (`enter` or
ex-pushmark), and the loop gets a new one. The links of the caller into
the loop point to it, or to the ex-pushmark before it, whose `op_next`
it is (`newWHILEOP` of an outer loop and `rpeep` skip the null). The
result is `null(...)` with `op_targ` `OP_LEAVELOOP` and `OPf_SPECIAL`,
whose last kid is the original loop, never executed nor optimized, for
`B::Deparse` (`pp_null` deparses it). The compile-time warnings and
errors of `finalize_op` (strict barewords, `called too early to check
prototype`, scalar slices) are cleared on the copies, so they are
emitted once, for the original.

Only the first alias localizes (`OPpLVAL_INTRO`); with lexicals or
`local` in the body every alias does, as the `unstack` between the copies
leaves the scope of each iteration.

Benchmark (`-O2` non-DEBUGGING, CPU time, median of 5, 3M runs of the
inner loop, vs `no unroll`): rvalue lexical loop variable 2-8 iterations
-30% to -60%, `my` in the body -23%, `$_` over a constant list 0%,
aliased lexical over a list -6%; aliased range values (now skipped)
+48% to +143%.

`-Dk` prints `unroll: loop with N iterations, M ops[, block][, loop
variable]` or `unroll: not unrollable: <reason>`; `-Dkv` dumps the
unrolled tree. Tests: `lib/unroll.t`.

## Type origins (cperl #415)

Each type has a 2-bit origin (`op.h`): `TYPE_DECLARED` (3, user
declarations and literals), `TYPE_INFERRED` (2, the compiler),
`TYPE_HINT` (1, observed, only behind a guard), `TYPE_ORIGIN_NONE`;
the stronger wins (`TYPE_ORIGIN_MERGE`). Design: `perltypes`, "Type
origins".

- Pad names: `PADNAMEt_TYPED` declared, `PADNAMEt_INFERRED` inferred
  (set by `S_op_check_type` for `my $o = Class->new`, and by
  `types::infer` for the native types), `PadnameTYPE_ORIGIN(pn)`. Never
  hints. The inliner's hidden lexicals copy the flags.
- Ops: `op_rettype` = coretype in the low 6 bits (`0x3f` = Void, so
  `OpRETTYPE` maps it back to 255) | origin << 6. `OpRETTYPE_set` sets
  an inferred type, `OpRETTYPE_set_origin` any. `finalize_op` sets the
  declared types of typed `pad[sah]v`. `-Dx`: `RETTYPE = int (declared)`.
- `S_op_type_origin(o)` is the origin of what `op_typed_user` returns.
  The type checks use it: an inferred arg type mismatch only warns
  "should be X (not inferred Y)", the signature's run-time check decides.
  `S_multi_static` only binds declared types.
- The multi dispatch hint: `finalize_op` turns the `gv` of an unbound
  multi sub call (`S_multi_hint_op`) into `multihint`, which pushes the
  candidate from the polymorphic inline cache in its `op_targ` pad temp
  (`Perl_multi_hint`, 4 entries keyed by `MULTI_ARGCLASS` of max 4
  args, valid for the proto and its `cache_gen`), else the GV for the
  generic dispatch of `pp_entersub`. A fifth arg class combination turns
  it off and the guard back into the `gv` op (`OpTYPE_set` at run-time). `-Dk` traces `multi_hint`. Tests: `t/op/type-origin.t`.

## The type inferer, `types::infer` (cperl #488)

An optional XS extension, `ext/types-infer` (`infer.xs`, `infer.pm`),
as the jit with a registration hook in core: `infer_register()` sets
`PL_infer`, which `S_process_optree` calls with each finished pristine
optree (`cv`, `root`, `start`), before `cv_inline_cache` and
`optimize_optree`. `PL_check` is too early for it (no tree yet),
`PL_peepp` too late (the native ops are selected in `optimize_op`).
Without the extension loaded this is one pointer test per sub. Design
and rules: `perltypes`, "types::infer", and the POD of `infer.pm`.

- It is the type-set flow analysis of Stalin, as `flow_analysis` in
  `B::CC`: `S_walk` numbers the ops in preorder (`ictx.ops`, kids via
  `S_first`/`S_kid`), `S_classify` finds the role of each use of a
  lexical (`ivar.users`: read, store, escape), `S_rule` is the transfer
  function of an op, run from a worklist until nothing changes. A type
  set (`tset`) has the bits `T_UNDEF .. T_ANY` and the range of its
  integers as bit counts (`neg`, `pos`), which proves that `+ - *` do
  not overflow.
- The rule for everything: the program behaves as without the pragma,
  with the same values, IV/NV/PV representation, warnings and errors.
  A pad name type alone does not give this, as the native ops wrap
  around and skip the IV-preserving arithmetic. So `S_prove` marks each
  op which behaves as its native variant with the native type as
  `op_rettype` and an inferred origin, and the `S_native_*` optimizer
  converts an op with an inferred lexical only with this mark
  (`NATIVE_PROVEN`, `NATIVE_UNPROVEN` in `op.c`). A declared
  `my int $i` is converted as before.
- A new op needs: its entry in `S_init_readers` (how it uses a scalar
  argument, else the lexical is `any`), a case in `S_rule` for the type
  set of its value (else `any`), and a case in `S_prove` if it has a
  native variant.
- Native arrays: `S_array_uses` whitelists the ops of an array,
  `S_index_ok` and `S_bound` prove an index to be in range. The indices
  are checked with the final type sets: the fixpoint runs with all of
  them as proven, and again with the unproven ones (`OF_BADINDEX`).
- `-Dk` prints `infer: flow type $x: {int} => int` or the set with the
  reason for no type, `types::infer::trace(1)` collects the same lines
  without `-DDEBUGGING`, `-Dx` shows the native ops.
- `PERL_TYPES_INFER_ALL=3` (the option bits: 1 on, 2 arrays, 4 float)
  turns it on for all code once the module is loaded. Run the core
  tests with it after each change of a rule, from `t/`:

      PERL_TYPES_INFER_ALL=3 PERL5OPT_TEST="-I$PWD/../lib -Mtypes::infer" \
          ./perl -I../lib harness op/*.t re/*.t ../lib/*.t ../ext/*/t/*.t

  Any failure there, which does not fail without, is a bug of a rule.
  `t/TEST` (and `t/harness`, which loads it) deletes `PERL5OPT` from the
  environment of the tests, and sets it to `PERL5OPT_TEST`. The jit
  loads the inferer for all code anyway, see below. The pragma
  overrides these options: `no types::infer` is off also then.
- Tests: `ext/types-infer/t/`, with `same()` in `common.pl` to compare
  the values, warnings and errors of the same code with and without
  the pragma.
- The option `subs` (bit 8, `PERL_TYPES_INFER_ALL=11`): each sub
  compiled with it gets an entry in `MY_CXT.subs` (`S_sub_add`): a copy
  of its pristine optree by `op_clone_optree`, made after its generic
  analysis and before its marks (the copy holds a reference on the
  constants, which `S_const_ts` sees as shared), the compile-time
  verdicts of its lexicals (`S_verdicts`, the pad changes later), its
  generic trace, buffered. Its unit is the CV of the main program, a
  string eval or a required file (`S_unit_of`). When the hook is called
  with the main optree of the unit, `S_subs_unit` analyzes all its
  subs and the main optree again, in rounds (`S_round`), from all args
  `any`, until the arg types (`P`) and return types (`R`) do not change.
  `S_find_params` finds the params, `S_call_sub` the callee of an
  `entersub`, `S_collect` adds the args of the calls. A lexical sub is
  closed (`S_closed`) unless `S_unit_escapes` (the analyzed optrees) or
  `S_escapes` (every other sub, also before the pragma is enabled, with
  its `s///e` and regex code blocks) see another use of its `padcv`.
  `S_escapes` runs before the sub may have its entry, so it records the
  pad name of the declaration in `MY_CXT.escaped`, and a unit with a
  string eval in `MY_CXT.evals`. The params of a closed sub come from
  the calls in the sound round, where the params of the other subs are
  `any`: their generic optree makes the same calls with any args. The
  params of the other subs come from the speculative round (`c->spec`:
  the args passed to a sub which only copies @_ are read), as they are
  checked. `S_respecialize` optimizes a sub again with `cv_reoptimize`
  if a dry run of `S_apply` types a lexical anew: a closed one replaces
  its generic optree, else the custom op `infer_guard` (`S_add_guard`,
  `S_pp_infer_guard`, `S_arg_ok`) is its new `CvSTART`, with the generic
  optree as kid and `op_other`. Not with FATAL warnings in the sub
  (`S_fatal_warnings`: the second run of the optimizers may warn anew),
  nor with the pads of recursive calls. The params of signatures get
  inferred types: `PadnameTYPE_DECLARED` keeps them out of the signature
  checks.
- `$_[N]` (`S_arg_read`, `iop.arg`, the arg number + 1 after the
  shifts) is an alias: its rule (`OP_AELEM` in `S_rule`) gives it the
  seed of the arg only with `c->atyped`, when nothing can change the SV
  of the caller during the call: in a closed sub, or in a quiet one
  (`S_not_quiet`: only numeric ops which neither warn nor run other
  code, all args numbers), whose guard has `defer` and replaces
  `PL_signalhook` until the sub is left. `S_find_params` drops all of
  it with any other use of `@_`. `S_prove` gives an int or num `$_[N]`
  its native type, `S_loud` and `S_pleased` are true for it (the caller
  may depend on the cached integer). In op.c such a proven `aelem` of a
  global array is `NATIVE_BOXED`: `S_native_kidtype` returns its type,
  `S_native_convert` wraps it into `unbox_int`/`unbox_num`
  (`S_native_unbox`). `S_reads_args` returns how the callee reads its
  args (`dsub.aread`, `RC_*`), for the lexical of the caller.
- With ithreads the GVs and CV refs of the ops live in the pad, and
  nulling an op of the first optree frees its entry: `S_clone_pad` gives
  the copy its own entries, as constants (`&PL_padname_const`), which
  `pad_tidy` keeps in a closure prototype. Test the option with a
  `-Duseithreads` build too, CI job `linux threads`.

## perl5 class syntax

cperl classes (`class_role`, `class_role_finalize`, `hasterm` in `op.c`,
`XS_Mu_new` in `universal.c`) also accept the syntax of the perl5 5.38
classes, see `perlclass`, "PERL5 CLASS SYNTAX". There is no `SVt_PVOBJ`
and no `class.c`: an object stays the shaped AV of its fields.

- `use feature 'class'` at the declaration sets `HvP5CLASS` on the stash
  (`CLASS_DECL_P5` in the op list of the `CLASSDECL` token): named
  constructor args, own `new` (`class_inject_new`), no `Mu` in `@ISA`,
  untyped `$self`, the args of a method without signature in `@_`,
  `sv_reftype` `OBJECT`, an open stash, the unit class `class NAME;`
  (`PL_parser->in_class == 2`, closed by `S_class_unit_end` at the end
  of its scope). After a parse error `S_class_cleanup` makes the stash a
  package again. All the other syntax works in every class.
- The fields are in `HvFIELDS` (name and pad offset) and `HvFIELDINFO`
  (`struct class_field` in `hv.h`), both filled by `S_class_field_add`.
  A `has` field is stored without the sigil, as its accessor; a `field`
  with it (`CLASS_FIELD_P5`), so no accessor, positional arg, `oelemfast`
  conversion or `$self->name` optimization finds it. The entry ending
  `HvFIELDINFO` has a NULL `pn`, its `sv` is the AV of the `ADJUST`
  blocks. `S_class_inherit` copies the fields of the first parent first
  when the class is declared, so the field indices of the inherited
  methods stay valid.
- A `field` is a lexical of the class block. A method captures it as
  any outer lexical; the name of an outer lexical shares the string of
  its declaration, so `PADNAME_FROM_PV(PadnamePV(pn))` is the declared
  padname, which `S_class_field_ix` looks up in the `HvFIELDINFO` of
  the class. `class_method_body` (called by `perly.y` for each method)
  prepends the op `methstart` (`pp.c`) with these pad and field index
  pairs in its `op_aux`: it checks the invocant and aliases the field
  SVs of the object into the pad, restored on leave, as in perl5. So
  closures, arrays and hashes just work. With a signature it comes
  before the signature op (`OPpMETHSTART_SIG`, the invocant is the first
  arg on the stack), else it shifts the invocant from `@_` into the pad
  slot 1, added by `class_method_start`.
- The array and hash `has` fields are bound by `methstart` too
  (`S_class_has_aggr`), the scalar ones are turned into `oelemfast` by
  `method_finalize`. The index of the field of a role is only known at
  the end of the class: `METHSTART_UNRESOLVED` until `method_finalize`
  sets it, `S_role_field_fixup` maps it in the copied method of a role.
- Roles follow Corinna (perl5 has none): `:does(ROLE)` in the lexer is
  `does ROLE`. A `field` of a role is private: `S_add_isa_fields` adds
  it to the class by its padname, never by name, so the class and other
  roles may have a field of this name; `S_check_role_field_fixup` maps
  its index by padname for the copied methods. The methods of a role
  which are not copied (lexical and anonymous methods, initializers,
  `ADJUST` blocks, composed by `S_class_inherit_adjust`) keep the role as
  `CvSTASH`: `pp_methstart` accepts the invocant with `class_does_role`
  and finds the field with `field_index_in` at run-time. A `has` field
  of a role is public and a lexical of the class
  (`S_class_does_lexicals`).
- The initializer of `field $x = EXPR` is compiled as a method of its own
  (`class_field_init_start`, `class_field_init`), called by the
  constructor per object, as the `ADJUST` blocks (the token `ADJUST`).
  `:reader` and `:writer` are compiled from source, which
  `lex_stuff_stmts` inserts after the declaration.
- `regen/keywords.pl` (needs `Devel::Tokenizer::C`) got `field`, `ADJUST`
  and `__CLASS__`, all only keywords in a class. `__CLASS__` is
  `ref($self) || $self`. `$obj->&name` is the token `ARROWAMP`.
- Tests: `t/class/*.t`, `t/lib/croak/class` and `t/lib/warnings/class`,
  ported from perl5 (`use v5.36`, `builtin` and the wording of the
  signature errors are adapted), `t/op/class.t` for the cperl syntax.

## Named signature parameters

`sub f ($pos, :$name, :$opt = 1, %rest)`, as in perl5 5.44, also in
methods. They are not in the `OP_SIGNATURE` op, so none of the walkers
of its actions knows them (`ck_subr`, the multi dispatch, `types::infer`,
`B`): `parse_subsignature` (`toke.c`) gives the signature op a slurpy
array for the name/value pairs, the user's `@rest` or the hidden
`@(named)`, and `S_sig_named_ops` appends the statements

    my $(named) = Internals::signamed(\@(named), KIND, \my %rest,
                      REQUIRED, "name", \my $name, "opt", \my $opt);
    $(named) & 2 or $opt = 1;       # //= and ||= are plain assignments

after the default expressions of the positional parameters. The XS
`Internals::signamed` (`universal.c`) assigns the values, handles the
unrecognized names by `KIND` (`SIGNAMED_*`: error, stay in `@rest`,
`%rest`, ignored) and the missing `REQUIRED` ones, and returns the bits
of the passed names, so max 62. The parameters are only passed by
reference, so every optimizer sees them as escaped. `signature_stringify`
(`dump.c`, for `prototype`) and `B::Deparse::deparse_signature` find
them again in the arguments of this call. Tests: `t/op/signatures.t`.

## The LLVM jit, `perl -j` (cperl #220)

Optional, built with `-Dusellvmjit` (LLVM 15 or newer, `-Dllvm_config=`
selects another `llvm-config`). Without it `USE_LLVMJIT` is undefined,
`ext/llvmjit` is not built and `-j` dies without the bbv jit. On x86-64 the
jit is the bbv jit (`PERL_JIT_DEFAULT` in `perl.h`), so
`PERL_JIT=llvm make test_harness` runs the whole suite with this jit
(CI job `linux llvmjit`).

The jit is the default: `S_parse_body` sets `PL_jit` to 1 after the
switches, unless `-j0` (`PERL_JIT_OFF` while the switches are parsed),
`PERL_JIT=0`, any `-D` switch, `-d` (`PL_perldb`) or `-MO=Backend`
(found in `PL_preambleav`). Explicit `-j` is only ignored with `-d`
and `-Dt`, `-Ds`, `-DP` (`JIT_TRACED` in `jit.c`, also checked at
run-time). So the whole test suite runs jitted; `PERL_JIT=0 make
test_harness` is the interpreter (CI jobs `linux nojit`). Never set
`PERL5OPT=-j` for that, `t/TEST` deletes it. Then `jit_infer` loads
`types::infer` for all code (`PERL_JIT_INFER`, default 3), before the
program is parsed and again by each `use` (`utilize`) until it is found:
an uninstalled perl has its lib in `@INC` only after the test set it.
`jit_compile` retries to load the backend the same way, when `@INC`
changed (`S_jit_inc_sig`), silently; only `-j` warns. `S_jit_require`
keeps `$@` and `PL_evalseq`, so the program's evals keep their numbers.
miniperl has no jit: `jit.o` is not linked into it, so code in files
which are compiled once (`pp_ctl.c`) calls the jit via `op.c`, as
`op_run_single`.

Two parts: the core `jit.c` (call counters, `jit_install`,
`jit_compile`, `jit_register`) and the XS extension `ext/llvmjit` with the
LLVM backend. Only the extension links libLLVM: dlopened `RTLD_LOCAL`
on the first compile (`load_module` in `jit_compile`), so libLLVM's
libz, libzstd, libstdc++, ... neither interpose other XS modules (linking
libLLVM into perl broke the bundled zlib of Compress::Raw::Zlib) nor
slow down every start of perl. Its BOOT calls
`jit_register(compile, freeop, destroy, ppaddr)`.

Build pieces: `Configure` probes an ORC LLJIT link and builds `ext/llvmjit`
only with usellvmjit (`win32/FindExt.pm` skips it), `ext/llvmjit/Makefile.PL`
adds the `llvm-config` flags, `-std=gnu11` (the LLVM C headers need C99)
and an rpath. New config keys `usellvmjit` and `llvm_config`: after
adding a key to `config_h.SH` run `Porting/checkcfgvar.pl --regen
--default=undef`, `regen/uconfig_h.pl`, add it to
`ext/Config/Config_xs.in` and regenerate the canned `Config_xs.out` with
`./perl -Ilib ext/Config/Config_xs.PL --regen` (needs gperf, else
`XSConfig.t` and `-V:key` fail in CI). `makedef.pl` skips the
`Perl_jit_*` exports without `USE_LLVMJIT`.

Design (`ext/llvmjit/llvmjit.xs`), a call-threading method jit: compiling a
region (a sub or the main program, `root` and `start`) collects the ops
reachable via `op_next`, `op_other`, the loop targets and
`op_pmreplstart`, from `start` and from the starts of the nested run
loops (sort blocks, `(?{})` code lists, by a walk of `root`). It emits
one LLVM function `OP* perl_jit_N(pTHX)` with one block per op: call the
saved pp function, store `PL_op`, branch directly to the block of
`op_next` or `op_other`, else to a dispatch on the next op. Only the
entries get the function as `op_ppaddr`: the starts, the `op_next` of
calls (the return points), the loop targets and the loop heads after
`unstack`; the other ops keep theirs and run interpreted when the run
loop enters there (goto, die). The dispatch continues at an entry of
the region, so recursion stays in the function, else returns to the run
loop. cperl ops which change their type at run-time (`OpTYPE_set` in
`pp_enteriter`, `pp_entersub`: iter, entersub, enterxssub, enterffi)
call their current `op_ppaddr`; an entry adopts it in a slot and sets
itself back. The code is freed with an ORC ResourceTracker per region,
by `jit_freer` from the core op free hook.

Core `jit.c`: `PL_jit` (the `-jN` threshold) makes `process_optree`
call `jit_install(root, start)`, which replaces `op_ppaddr` of the start
op by `S_pp_jitcount` (a call counts 16) and of the loop `unstack` ops by
`S_pp_jitloop` (an iteration counts 1). At `PL_jit * 16` it restores
them and compiles, then continues with the new `op_ppaddr` of the
current op, so a hot loop continues jitted (on-stack replacement). The
main program is compiled in `S_run_body`. With `once` (`jit_install`)
a call does not count, only the loops: the optrees which are run once,
a string eval, a required file (`CvUNIQUE`) and the special blocks
(`S_cv_is_special_block` in `op.c`: they are not `CvSPECIAL` yet, and
each `use` is a `BEGIN` block) are not installed without a loop. The
LLVM jit compiled each of them before, ms each. An `op_ppaddr` may so be a
counter or an entry into jitted code, which runs more than its op:
`jit_op_ppaddr(o)` returns the pp function of the op itself (the fourth
hook of `jit_register`). The op cloners (`OP_CLONE_PPADDR` in
`S_op_clone_tree` and `S_inline_clone_tree`) and `pp_goto` into a
construct (`op_run_single`) use it; a copied optree gets its own
`jit_install`, as the methods of a role. An op which may free the
optree with its own running code (`leavesub`, `leaveeval`, `goto`,
`return`, `last`, ...: `JIT_TAIL` in `llvmjit.xs`, `S_is_tail` in `jit.xs`)
is called as tail call, nothing of the code runs after it. The op free
hook is chained
once (File::Glob chains its own after it). All jit state is process
global under `OP_REFCNT_LOCK`; never warn or croak while holding it (a
`__WARN__` handler may run jitted code). All LLVM modules share one
context; LLVM 21 removed `LLVMOrcThreadSafeContextGetContext`.

Inlining (`PERL_JIT_INLINE=N`, opt-in): `ext/llvmjit/Makefile.PL` compiles
`pp_hot.c`, `pp.c` and `pp_type.c` (the typed and native ops) with the
clang of the LLVM (PIC, only the `-D`
and semantic flags of `ccflags`) to `auto/llvmjit/pp.bc`. `S_jit_load_pp`
keeps the external functions with at most N instructions (default 100)
as `available_externally` `alwaysinline`, without clang's target
attributes, the others become declarations resolved to perl's symbols
by the process symbol generator. Per pp function (found by `dladdr` of
the op's pp address) a module with it and its static callees is cached
and linked into a region calling it, then
`always-inline,elim-avail-extern,globaldce`. While optimizing, the ops
of the region are the external globals `op.N` (N = index in the
region's op list, sized as the op struct) and perl's globals stay named
declarations, so LLVM's alias analysis knows they are distinct objects.
`S_jit_pp_entry_op` rewrites all loads of `PL_op` in the small
`Perl_pp_*` bitcode functions which do not store it to one load at
their entry (callees restore `PL_op`, as `call_sv`). Each inlined op
block first stores `op.N` to `PL_op`, so after `instcombine,early-cse,gvn`
`S_jit_fold_ops` folds the loads of the constant fields of the region's
ops (`op_next`, `op_sibparent`, `op_targ`, the type bits except for
entersub and the iters, `op_flags` except `dbstate`, `op_first`,
`op_last`, `op_other`; never `op_ppaddr` nor `op_private`), also
through phis, twice, then `default<O2>` (without inlining
`default<O1>`). Then `S_jit_resolve_globals` replaces `op.N` and the
declarations by their addresses (`dlsym`), for codegen. Codegen is for
the host CPU at `LLVMCodeGenLevelLess`.

Code cache (`PERL_JIT_CACHE=1|dir`, `llvmjit::_cache`): if the region has a
source file and all its pp functions have symbol names,
`S_jit_cache_path` hashes the build (`S_jit_build_tag`: LLVM version,
CPU, inlining, the bitcode, libperl and jit.so files) and the region
(types, flags, targs, pp names, entries, links as op indices) to
`<dir>/<file>.<hash>.o`, `.jitcache/` next to the source with `1`.
Dirs and files must be owned by the euid and not group/world writable.
A hit is linked by `S_jit_add_object` into its own bare JITDylib with
the absolute symbols `op.N` and `jit.panic`, and the process symbols;
the function is `perl_jit`. A miss compiles with the symbols kept
(no `resolve_globals`, entry dispatch as compare chains instead of
switches, pointer folds only to region ops), emits a static large
code model object with `jit_objtm` (all addresses are `movabs`
immediates with absolute relocations), writes it atomically, and links
it the same way. The bitcode is only loaded on a miss.

Type inference: the `-j` switch in `perl.c` pushes a preamble `BEGIN`
which loads `types::infer` and calls `types::infer::_all(3)` (the
`MY_CXT.force` of `PERL_TYPES_INFER_ALL`), so `PL_infer` runs for every
optree before the optimizer selects the native ops and before
`jit_install`. `PERL_JIT_INFER=N` selects the options, `0` none. Not for
`-j` in the `#!` line (`PL_parser` is set, the preamble is done).

`-Dk` traces the compiles and frees, `-Dkv` dumps the optimized IR.
Tests: `t/run/switchj.t`, `ext/llvmjit/t/llvmjit.t`. Benchmark:
`./perl -Ilib ext/jit/bench.pl` on an optimized (`-O2`, no DEBUGGING)
build; the results are in the jit POD: the jit is not faster than the
interpreter warm, besides sort blocks (-15%), and inlining saves 5-10%
of the instructions (hardware counters; wall time is too noisy).

Issue #220 prefers a jit which specializes the ops on the types of
their values, which the call-threading jit cannot do; most of its time
is in the non-inlined helpers (`sv_setiv_mg`, ...). This is the bbv
jit.

## The bbv jit, `perl -jb` (cperl #220)

The second backend of `jit.c`: lazy basic block versioning, as YJIT,
with its own assemblers, the XS extension `ext/jit` (`jit`,
`jit.xs`). `perl.h` defines `USE_BBVJIT` on x86-64 with the SysV ABI
and on little-endian arm64 linux, with 64-bit IV and double NV
(`-DNO_BBVJIT` disables it), and `USE_JIT` for the core hooks with it
or `USE_LLVMJIT`; `jit.o` is
always linked, empty without `USE_JIT`. No Configure key: the
extension is built everywhere and is empty elsewhere
(`jit::supported()`). `-jb` or `PERL_JIT=bbv` select it
(`jit_backend`), `PERL_JIT=llvm` the LLVM jit. The default is
`PERL_JIT_DEFAULT`: the bbv jit on x86-64, else the LLVM jit if built,
else the bbv jit. `-jl` is `-j -l`. Only the ops with the pp function
of their type are compiled inline (`S_is_core_pp`), an `op_ppaddr` set
by an extension is called.

- `S_bbv_compile` (the `jit_compile` hook) compiles nothing: it makes
  the start op, the op after each call (`entersub`, `entereval`,
  `require`, `leavetry`), the loop ops (`unstack`, the targets of next,
  redo, last) and the sort blocks *entries* (`S_entry`): their
  `op_ppaddr` is a thunk, which sets up the frame (`R_INTERP` =
  `my_perl` or the anchor `&PL_stack_sp` of the globals, `R_PAD` =
  `PL_curpad`) and jumps to the version of the op with the empty
  context. Never the ops
  with a run-time `OpTYPE_set` (`S_is_dynamic`: `entersub`, `iter`),
  they are called via their current `op_ppaddr`.
- A *version* (`bbv_block`) is the code of the block at an op for a
  context (`bbv_ctx`: max 8 pad slots with a type, `T_IVB` bodyless IV,
  `T_IV`, `T_NVB`, `T_NV`, each one flags test, see the `*_MASK`). A
  branch (`bbv_branch`) to a version without code jumps to its stub,
  which calls `S_bbv_hit` via the trampoline: `S_compile` compiles the
  version, with the pad and stack of the interpreter which runs it, so
  `S_opnd` peeks at the types (`pad0`, `sp0`), and the jump of the
  branch is patched (`a_patch`: one aligned word, atomic for the other
  threads). Max 5 versions per op, then the one for the empty context.
- `S_special` compiles an op inline, else `S_generic` calls its pp
  function: `PL_op` is set, the result compared with `op_next` (and
  `op_other` of a LOGOP, which ends the block), anything else is
  returned to the run loop. Ops which leave or free their optree
  (`S_is_tail`) are tail calls. After a call which is not `S_is_pure`
  the context is empty again and nothing can be peeked: the next op
  which needs a type ends the block (`SP_DEFER`), and is compiled when
  it is run.
- An inline op does what the fast path of its pp function does: the
  guards for the types (`S_guard`) and for the target as `TARGi`/`TARGn`
  (`S_guard_targ`), then the op. Everything else (overflow, signals,
  temps, a scope to leave) is a *side exit* (`S_exit`) before any side
  effect: the stack as before the op is flushed, and it jumps to the
  version at this op with `BBV_CTX_GENFIRST`, which calls the pp
  function of this op. When you add an op: read its pp function with
  every macro, the flags it sets and clears are part of the behaviour
  (`sv_setsv_flags` of two bodyless SVs sets all flags of the target).
- The virtual stack (`bbv_stk`): `padsv` and `const` push `VS_PAD` and
  `VS_CONST` entries without code. `S_flush` stores them to the perl
  stack and sets `PL_stack_sp`, before each pp function and at the end
  of a block, so there the state is the state of the interpreter.
  `S_extend` is `EXTEND`, with the high-water mark of DEBUGGING.
  A compare with a following `and`, `or`, `cond_expr` is one `cmp` and
  `jcc` (`S_compare`, `S_cmp_end`), with the signal check of the logop.
- The native ops of `pp_type.c` (`S_native`, `-j` loads `types::infer`
  with `PERL_JIT_INFER` 3) pass raw values, no SVs. `int_padsv` guards
  the class of its lexical and pushes `VS_NPAD` (slot and class),
  `int_const` `VS_NCONST`, both without code: `S_nload`/`S_nloadf`
  read the raw value when an op needs it, `S_flush` stores it. So
  before an inline op sets any lexical, `S_nspill` must store the
  `VS_NPAD` entries below its operands. The results are stored to
  their place on the perl stack (`S_push_raw`, without setting
  `PL_stack_sp`), or with `OPpBOXRET`/`OPpTARGET_MY` into the target
  (`S_nset`: as `TARGi`, also for a new scalar without body). The ops
  on raw operands need no guards and no exit, only the errors (division
  by zero, an index outside of the native array) exit to the pp
  function. NEVER call `S_opnd` for a raw operand: it peeks at the SV.
- The code is in one RWX mapping (`PERL_JIT_MEM` MB, default 16), with
  a first-fit free list. A region (`bbv_region`) is all code of an
  optree, freed when one of its ops is freed (`S_bbv_freeop`). When the
  memory is full the stub returns the op to the run loop, and an entry
  gets its `op_ppaddr` back (`S_unenter`).
- All state is process global under `bbv_mutex`. Pointers into the
  interpreter are only emitted relative to `R_INTERP` (`S_var`), never
  as constants: the code is shared by the threads.
- With `-T` nothing is inline (`TARGi` checks `PL_tainted`).
- The compiler in `jit.xs` is CPU independent. It emits the
  instructions `e_*` of the backend, `x86_64.h` or `aarch64.h`, with
  the registers `R_T0`-`R_T5`, `R_SV0`, `R_SV1` (scratch), `R_ARG0`-`3`,
  `R_RET`, `F0`-`F2`, see the interface before the `#include` in
  `jit.xs`. A new instruction needs both backends. On x86-64 the
  scratch registers overlap with the argument registers (`rax` is
  `R_T0` and `R_RET`), on arm64 they are `x8`-`x15`, with `x16` and
  `x17` as temporaries of the instructions: an offset or immediate
  which is not encodable is loaded there, `br x16` may enter a function
  with BTI. arm64 flushes the instruction cache of all written code
  (`a_flush`), a conditional branch to another version is the inverted
  `b.cc` over the patched `b`, and `b` limits `PERL_JIT_MEM` to 128.
- Not yet: NV comparisons (`do_ncmp` caches the IV in the NV:
  `SvIV_please_nomg`), the native `str` ops, `iter`,
  `aelemfast`, unboxed values in registers, arm64 on macOS (needs
  `MAP_JIT` and `pthread_jit_write_protect_np`) and Windows.

`-Dk` traces `bbv: compile <op> with N ops, M inline, X exits` and the
context, `-Dkv` the code as hex: decode it with
`xxd -r -p | objdump -D -b binary -mi386:x86-64 -`, or
`aarch64-linux-gnu-objdump -D -b binary -maarch64 -`. Tests:
`ext/jit/t/jit.t` (`same()` compares the output with the flags and
body types of the scalars with `-jb` and `-j0`), `t/run/switchj.t`,
and the whole suite, as the jit is the default: CI jobs `linux default`,
`threads`, `debugging` and `linux bbvjit` (`-DDEBUGGING`, also with
threads, and on arm64). Benchmark: `./perl -Ilib ext/jit/bench.pl --bbv`;
`--all` compares no jit, the new and the old jit (CI job `bench jit`).

The arm64 backend is tested on x86-64 with the cross gcc and qemu-user
(fedora: `gcc-aarch64-linux-gnu`, `sysroot-aarch64-fc44-glibc`,
`qemu-user-static-aarch64`, which registers binfmt_misc, so Configure
and the build run the arm64 miniperl as on a native host):

    SR=/usr/aarch64-redhat-linux/sys-root/fc44; export QEMU_LD_PREFIX=$SR
    sh ./Configure -des -Dusedevel -Uversiononly -DDEBUGGING -Doptimize=-g3 \
        -Dcc=/path/a64-gcc -Dsysroot=$SR -Darchname=aarch64-linux -Uusenm \
        -Dar=/usr/bin/aarch64-linux-gnu-ar \
        -Dranlib=/usr/bin/aarch64-linux-gnu-ranlib
    make -j8 && cd t && ./perl harness ../ext/jit/t/jit.t run/switchj.t

`a64-gcc` is a script: `exec aarch64-linux-gnu-gcc --sysroot=$SR
-L/path "$@"`, as the linux hints replace `ldflags`, with empty
`libatomic_asneeded.a` (the gcc specs of fedora) and `libcrypt.a` (the
hints) made by `aarch64-linux-gnu-ar rc` in `/path`. qemu does not
need the cache flush: only real hardware (the CI job) tests `a_flush`.

## Tests

    ./miniperl -Ilib lib/inline.t
    ./perl -Ilib lib/inline.t
    cd t && ./perl harness ../lib/inline.t op/sub.t op/sub_lval.t
    make minitest        # miniperl only
    make test_harness    # everything

`t/TEST` and `t/harness` must be run from `t/`.

## CI

The actions of `.github/workflows` are locked to commits in
`.github/workflows/actions.lock`, checked by the `verify-lockfile`
workflow. After adding or changing a `uses:` run `gh actions-lock`
(`gh extension install github/gh-actions-lock`) and commit both;
`gh actions-lock --relock` advances moved refs as `master`.

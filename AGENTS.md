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
- Recent gcc (>= 14) errors on old pointer mismatches in `perl.c`; build
  with `make OPTIMIZE='-g3 -Wno-error=incompatible-pointer-types'`.
- When `config.h` changed, stale objects in `libperl.a` are not always
  rebuilt: `rm -f *.o libperl.a`.

## The -D debugging flags

`perl -D<letters>` or `perl -D<number>`, the full list is in `perl -Dh`
and `perlrun`. Output goes to stderr, prefixed with `(file:line)` for the
compile-time messages. For the compiler the important ones:

| Flag | What |
|------|------|
| `-Dx` | Dump the final optrees of the main program and all perl subs after compilation, BEGIN/END blocks when they are defined, string evals when compiled. |
| `-DB` | As `-Dx` for the subs, including XS. |
| `-Dk` | cperl: trace the `ck_*` check functions and the optimizers: constant folding, type promotions, static method resolution, the sub inliner. |
| `-Dkv` | Also the verbose `DEBUG_kv` messages; the inliner dumps its cached and inlined optrees. |
| `-DX` / `-DXv` | Pad (scratchpad) allocation: which op got which `TARG`, lexical names, pad dumps. |
| `-DS` | Op slab allocation and freeing. |
| `-Dt` | Trace execution, op by op. With `-Dts` also the stack. |
| `-Ds` / `-Dsv` | Stack snapshots / all stacks. |
| `-Dl` | Context stack: enter/leave of blocks, loops, subs. |
| `-Dq` | Do not print the `EXECUTING...` line. |
| `-Dv` | Verbose, more details for other flags. |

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
   `cond_expr(cvcheck, INLINED, CALL)`. `INLINED` is either the bare
   expression or a `do { }` block (`null(leave(enter, ...))`); with
   hidden lexicals for the args the guard is wrapped into a `do { }`
   block which assigns them first, and the call uses them. The
   `pushmark` of the call is reused as first op (`ex-pushmark` or
   `enter`), so the links into the call stay valid; the call gets a new
   one.

`-Dk` prints why a sub is `not inlinable` or why a call was skipped.

Inlinable: max `PERL_MAX_INLINE_OPS` (10) counted ops, `@_` only via
`$_[N]`, unconditional `shift`/`pop`, rvalue `@_`; no sub calls (they would
see a missing `caller` frame), no loops, no `return` except as last
statement, no `caller`, `wantarray`, `goto`, `eval`, `sort`, regexes,
closures, `state` vars, signatures, lvalue or method subs. Call args must be
scalars; constants and lexicals are used directly (aliased), others are
evaluated once into hidden lexicals.

`cvcheck` (`pp_cvcheck`) pushes true if the GV of the call still holds
the inlined CV, kept in a const pad slot at its `op_targ`. Else the
original call is done, e.g. after Memoize, a redefinition or `local
*name`. `cv_undef` sets the sticky `CvNOINLINE`, as the same CV may get
a new body; such subs are not inlined again. `cv_do_inline` skips the
fallback call of a guard.

## Macros (`use experimental 'macros'`, cperl #261)

User docs in `pod/perlcperl.pod` "Macros", tests in `t/comp/macro.t`.
Code in `toke.c` (`S_scan_macro_name`, `S_scan_quasi`,
`S_macro_op_token`) and `op.c` after the inliner (`macro_install`,
`S_ck_macro_call`, `S_macro_apply`, `macro_binop`, `macro_opcall`).

- A `macro` is a lexical `state sub` with `CvMACRO`. Operator macros are
  named `infix<op>`, `prefix<op>`, `postfix<op>`. `macro_install` sets
  a prototype from the signature and the call checker
  `S_ck_macro_call`, which runs the macro at compile-time.
- `quasi { }` is lexed into perl code building a template
  `bless [1, CODE, VALUE, CODE, ...], "AST"`; unquotes and the macro's
  own lexicals become the VALUEs. Macro args are passed as
  `bless [2, OP*, used], "AST"`.
- The expansion text is parsed in the caller's scope with `parse_fullexpr`,
  args as `${^MACRO_HOLE<n>}` placeholders, which are replaced by the arg
  op trees. A second use of an arg is cloned with the inliner's
  `S_inline_clone` (`keeplex`).
- `CVf_EXPANDING` marks a macro while its expansion is parsed: it is not
  expanded again there. User operators are looked up in the lexical hint
  `macro_ops` (guarded by `PL_parser->macro_ops`), builtin binary
  operators via `macro_binop` in the `perly.y` actions.
- After changing `perly.y` run `regen_perly.pl` with `./perl -Ilib` and
  bison 3.0.x (newer bison versions are rejected).
- `-Dk` traces the macro installs and calls.

## Tests

    ./miniperl -Ilib lib/inline.t
    ./perl -Ilib lib/inline.t
    cd t && ./perl harness ../lib/inline.t op/sub.t op/sub_lval.t
    make minitest        # miniperl only
    make test_harness    # everything

`t/TEST` and `t/harness` must be run from `t/`.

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

## The LLVM jit (cperl #220, branch `feature/gh220-llvmjit`)

Work in progress, not merged: 4 jit commits from 2017 plus a 2020
MANIFEST fixup (`git log master..origin/feature/gh220-llvmjit`) on a
pre-5.30 base. Its last commit "optims WIP" says "perl doesn't link
anymore". Rebase onto master first, in a separate worktree:

    git worktree add -b llvmjit /tmp/cperl-jit origin/feature/gh220-llvmjit
    cd /tmp/cperl-jit && git rebase master

Design (`jit.c`, a method jit): `jit_init` loads `libperl.bc`, the
libperl objects compiled by clang with `-emit-llvm`, `$archlib/libperl.bc`
or `./libperl.bc` with `PERL_CORE=1`. `jit_compile(cv)` walks
`CvSTART(cv)` along `op_next` and emits one `PL_op = Perl_pp_<name>()` call
per op (with threads `my_perl->Iop = ...(my_perl)`), either with the
LLVM builder API or as IR text parsed by `LLVMParseIRInContext`
(`-DPERL_LLVM_NOBUILDER`). The pass manager then inlines the pp
functions from `libperl.bc`. The function is stored in
`CvXSUBANY(cv).any_ptr` with the new `CvJIT` flag (`CVf_JIT` in `cv.h`),
and called by `jit_run`. The module is cached as a `.bc` next to the
`.pmc`/`.plc` (`jit_checkcache`, exposed as `Internals::JitCache::load`
in `universal.c`). `runops_jit` is meant as the run loop for `cperl -j`
(`-jc`: compile and save the jit caches only).

Build pieces in the branch: `Makefile.SH` adds `.c.bc`/`.c.ll` rules,
`jitmini.c` (symlink to `jit.c`, as `opmini.c`), and with
`$usellvmjit` the `JITCFLAGS`/`JITLINKFLAGS`/`JITLIBFLAGS` from
`llvm-config` (`$llvm_config`, e.g. `LLVM_CONFIG=llvm-config-mp-xx` on
macports, see `pod/perlhacktips.pod`). The new API is declared in
`embed.fnc` under `USE_CPERL`; `deb_curcv` was made extern for it.

Missing, to be done:

- `Configure` knows neither `usellvmjit` nor `llvm_config`, and nothing
  defines `USE_LLVMJIT` in `config.h`, so `jit.c` always compiles the
  stubs. Use `-Accflags=-DUSE_LLVMJIT -Dusellvmjit` until it does.
- `perllib_objs` lists `jitmini.o` instead of `jit.o`, and the
  `libperl.bc` rule archives the `.o` files with `$(AR)` instead of
  linking the `.bc` files with `llvm-link`.
- `JITCFLAGS`, `JITLINKFLAGS` and `JITLIBFLAGS` are defined but not used
  by the `jit.o` compile rule nor the `perl` link.
- Nothing calls `jit_init`, `jit_destroy`, `jit_compile` or
  `runops_jit` yet (`perl.c` option `-j`, `perl_destruct`), and there is
  no `-Dj` flag for the `DEBUG_j` dumps used in `jit.c`.
- `jit.c` uses the LLVM 3.x-4 C API. With current LLVM (llvm-config 22
  on this machine) `LLVMBuildCall` is gone (use `LLVMBuildCall2` with
  the function type), `llvm-c/Transforms/{PassManagerBuilder,Scalar,IPO}.h`
  and all `LLVMAdd*Pass` are gone (use `LLVMRunPasses(module,
  "default<O2>", tm, opts)` from `llvm-c/Transforms/PassBuilder.h`), and
  the legacy jit is gone (`LLVMLinkInMCJIT` and
  `LLVMCreateMCJITCompilerForModule` remain; ORC is in `llvm-c/LLJIT.h`).
  Drop the `LLVMVER < 306` legacy-jit branches.
- The emitted code ignores the pp return value for control flow: it is
  only correct for straight-line code without `op_other`/branches and
  with no `PERL_ASYNC_CHECK`.

Issue #220 prefers a tracing jit (calls and loops, as v8) for memory,
with dynasm as an alternative backend, and the jit also replacing libffi
for `extern sub`. Keep the LLVM jit optional: without `USE_LLVMJIT` the
stubs must keep the build and `make test` unchanged.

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

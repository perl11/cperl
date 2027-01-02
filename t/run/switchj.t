#!./perl -w

# The jit, which is the default, and perl -j: the LLVM jit and the bbv
# jit. The jitted code must behave as the interpreter, perl -j0.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}
use strict;
use Config;

skip_all_if_miniperl("no jit in miniperl");
# the bbv jit is built on x86-64, the LLVM jit with -Dusellvmjit
my $bbv = eval { require jit; jit::supported() };
my $llvm = $Config{usellvmjit};
# the backend of -j: the bbv jit on x86-64, else the LLVM jit if built
my $default = $bbv && (!$llvm || $Config{archname} =~ /^(?:x86_64|amd64)-/)
    ? 'bbv' : 'llvm';
if (!$llvm && !$bbv) {
    plan(tests => 3);
    like(runperl(switches => ['-j'], prog => '1', stderr => 1),
         qr/^This perl was not built with a jit/,
         "-j without a jit dies");
    like(runperl(switches => ['-jb'], prog => '1', stderr => 1),
         qr/^This perl was not built with a jit/,
         "-jb without a jit dies");
    is(runperl(switches => ['-j0'], prog => 'print 1', stderr => 1), "1",
       "-j0 without a jit");
    exit;
}

# compare the output with and without the jit
my @progs = (
    [ 'sub fac { my $n = shift; $n > 1 ? $n * fac($n-1) : 1 } print fac(10)',
      'recursion and cond_expr' ],
    [ 'my $s = 0; $s += $_ for 1..1000; print $s', 'foreach range' ],
    [ 'my @a = (3,1,2); my $s = q(); for (@a) { $s .= $_ } print $s',
      'foreach array' ],
    [ 'my $i = 0; while ($i < 10) { $i++; next if $i % 2; last if $i > 7; print $i }',
      'while, next and last' ],
    [ 'OUTER: for my $i (1..3) { for my $j (1..3) { next OUTER if $j > $i; print $i, $j, q( ) } }',
      'nested loops with labels' ],
    [ 'print join q(,), map { $_ * 2 } grep { $_ & 1 } 1..9', 'map and grep' ],
    [ 'print join q(,), sort { $b <=> $a } 5, 3, 9', 'sort block' ],
    [ 'my $s = q(abcabc); (my $t = $s) =~ s/(b)/uc $1/ge; print $t', 's///e' ],
    [ 'my $r = eval { die qq(x\n); 1 }; print defined $r ? q(no) : qq(caught $@)',
      'eval and die' ],
    [ 'sub f { return wantarray ? q(list) : q(scalar) } my @l = f(); print scalar(f()), $l[0]',
      'return and wantarray' ],
    [ 'my %h = (a => 1, b => 2); print join q(,), map { qq($_=$h{$_}) } sort keys %h',
      'hashes' ],
    [ 'sub g { local $_ = shift; /(\d+)/ ? $1 : q(none) } print g(q(ab12)), g(q(x))',
      'regex captures' ],
    [ 'my $c = do { my $n = 0; sub { ++$n } }; $c->() for 1..4; print $c->()',
      'closures' ],
    [ 'package P; sub new { bless {v => $_[1]}, $_[0] } sub v { $_[0]{v} } package main; print P->new(7)->v',
      'methods' ],
    [ 'my $x = 1; goto L; $x = 2; L: print $x', 'goto label' ],
    [ 'sub a1 { b1() } sub b1 { return 5 } my $s = 0; $s += a1() for 1..50; print $s',
      'calls in a loop' ],
    [ 'sub f { 1 } BEGIN { require File::Glob } sub g { 2 } print eval q(f() + g())',
      'the op free hook of File::Glob' ],
);

# the inlined pp functions, if clang built their bitcode
my $bitcode = -f '../lib/auto/llvmjit/pp.bc';

for my $p (@progs) {
    my ($prog, $name) = @$p;
    my $expect = runperl(switches => ['-j0'], prog => $prog, stderr => 1);
    # the subs are compiled on their 3rd call
    my $twice = "$prog for 1..3";
    my $expect3 = runperl(switches => ['-j0'], prog => $twice, stderr => 1);
    is(runperl(prog => $prog, stderr => 1), $expect, "by default: $name");
    SKIP: {
        skip "no -Dusellvmjit", 3 unless $llvm;
        local $ENV{PERL_JIT} = 'llvm';
        is(runperl(switches => ['-j'], prog => $prog, stderr => 1),
           $expect, "-j: $name");
        is(runperl(switches => ['-j3'], prog => $twice, stderr => 1),
           $expect3, "-j3: $name");
        skip "no pp.bc", 1 unless $bitcode;
        local $ENV{PERL_JIT_INLINE} = 1;
        is(runperl(switches => ['-j'], prog => $prog, stderr => 1),
           $expect, "-j, PERL_JIT_INLINE=1: $name");
    }
    SKIP: {
        skip "no bbv jit", 2 unless $bbv;
        is(runperl(switches => ['-jb'], prog => $prog, stderr => 1),
           $expect, "-jb: $name");
        is(runperl(switches => ['-jb3'], prog => $twice, stderr => 1),
           $expect3, "-jb3: $name");
    }
}
SKIP: {
    skip "no pp.bc or no -DDEBUGGING", 1
        unless $llvm && $bitcode && $Config{ccflags} =~ /-DDEBUGGING/;
    local $ENV{PERL_JIT} = 'llvm';
    local $ENV{PERL_JIT_INLINE} = 1;
    like(runperl(switches => ['-j', '-Dk'], prog => '1', stderr => 1),
         qr/jit: inline \d+ of \d+ functions of /, "PERL_JIT_INLINE=1 loads pp.bc");
}

# the backend of the jit: the bbv jit on x86-64, else the LLVM jit if
# built, else the bbv jit. -jb and PERL_JIT=bbv select the bbv jit,
# PERL_JIT=llvm the LLVM jit. -j0 and PERL_JIT=0 turn it off.
{
    my $which = 'print join q(,), grep { exists $INC{qq($_.pm)} } q(llvmjit), q(jit)';
    delete local $ENV{PERL_JIT};
    is(runperl(prog => $which, stderr => 1),
       $default eq 'bbv' ? "jit" : "llvmjit",
       "the default is " . ($default eq 'bbv' ? "jit" : "llvmjit"));
    is(runperl(switches => ['-j'], prog => $which, stderr => 1),
       $default eq 'bbv' ? "jit" : "llvmjit",
       "-j loads " . ($default eq 'bbv' ? "jit" : "llvmjit"));
    is(runperl(switches => ['-j0'], prog => "$which; print q(none)", stderr => 1),
       "none", "-j0: no jit");
    is(runperl(switches => ['-jb0'], prog => "$which; print q(none)", stderr => 1),
       "none", "-jb0: no jit");
    {
        local $ENV{PERL_JIT} = 0;
        is(runperl(prog => "$which; print q(none)", stderr => 1), "none",
           "PERL_JIT=0: no jit");
        is(runperl(switches => ['-j'], prog => $which, stderr => 1),
           $default eq 'bbv' ? "jit" : "llvmjit", "but with -j");
    }
    # without the extension in @INC the jit is silently off
    is(runperl(nolib => 1, switches => ['-I/nonexistent'],
               prog => "BEGIN { \@INC = () } $which; print q(none)", stderr => 1),
       "none", "no jit and no warning without its extension");
    like(runperl(nolib => 1, switches => ['-j'],
                 prog => "BEGIN { \@INC = () } sub f { 1 } f(); print 1",
                 stderr => 1),
         qr/^Cannot load the \w+ jit: /, "-j warns then");
    SKIP: {
        skip "no bbv jit", 3 unless $bbv;
        is(runperl(switches => ['-jb'], prog => $which, stderr => 1), "jit",
           "-jb loads jit");
        is(runperl(switches => ['-jb2'], prog => $which, stderr => 1), "jit",
           "-jb2 too");
        local $ENV{PERL_JIT} = 'bbv';
        is(runperl(switches => ['-j'], prog => $which, stderr => 1), "jit",
           "PERL_JIT=bbv -j loads jit");
    }
    SKIP: {
        skip "no -Dusellvmjit", 1 unless $llvm;
        local $ENV{PERL_JIT} = 'llvm';
        is(runperl(switches => ['-j'], prog => $which, stderr => 1), "llvmjit",
           "PERL_JIT=llvm -j loads llvmjit");
    }
    SKIP: {
        skip "with the bbv jit", 1 if $bbv;
        like(runperl(switches => ['-jb'], prog => '1', stderr => 1),
             qr/^This perl was not built with the bbv jit/,
             "-jb without the bbv jit dies");
    }
    # -jl is -j -l
    is(runperl(switches => ['-jl'], prog => 'print 1', stderr => 1),
       "1\n", "-jl is -j and -l");
}

# the jit infers the native types of all code first
SKIP: {
    skip "no types::infer", 8 unless eval { require types::infer; 1 };
    delete local $ENV{PERL_JIT_INFER};
    delete local $ENV{PERL_JIT};
    my $loaded = 'print exists $INC{q(types/infer.pm)} ? 1 : 0';
    is(runperl(prog => $loaded, stderr => 1), "1",
       "the jit loads types::infer");
    is(runperl(switches => ['-j'], prog => $loaded, stderr => 1), "1",
       "-j loads types::infer");
    # a perl which is not installed finds it after the program set @INC
    is(runperl(nolib => 1,
               prog => 'BEGIN { @INC = q(../lib) } use strict; ' . $loaded,
               stderr => 1), "1", "types::infer is loaded by a later use");
    SKIP: {
        skip "no -Dusellvmjit", 1 unless $llvm;
        local $ENV{PERL_JIT} = 'llvm';
        is(runperl(switches => ['-j'], prog => $loaded, stderr => 1), "1",
           "PERL_JIT=llvm -j loads types::infer");
    }
    is(runperl(switches => ['-j0'], prog => $loaded, stderr => 1), "0",
       "not with -j0");
    SKIP: {
        skip "no bbv jit", 1 unless $bbv;
        is(runperl(switches => ['-jb'], prog => $loaded, stderr => 1), "1",
           "-jb loads types::infer");
    }
    # the tests below with any jit
    local $ENV{PERL_JIT_INFER} = 3;
    {
        local $ENV{PERL_JIT_INFER} = 0;
        is(runperl(switches => ['-j'], prog => $loaded, stderr => 1), "0",
           "not with PERL_JIT_INFER=0");
    }
    # the lexical of the loop gets a native type, without the pragma
    my $prog = 'BEGIN { types::infer::trace(1) }'
             . ' my $i = 0; my $s = 0; while ($i < 10) { $s += $i; $i++ }'
             . ' print $s, q( ), scalar grep { /=> int/ } types::infer::trace()';
    like(runperl(switches => ['-j'], prog => $prog, stderr => 1),
         qr/^45 [1-9]/, "-j infers native types");
    local $ENV{PERL_JIT_INFER} = 0;
    like(runperl(switches => ['-j', '-mtypes::infer'], prog => $prog,
                 stderr => 1),
         qr/^45 0/, "not with PERL_JIT_INFER=0");
}

like(runperl(switches => ['-j99999999999'], prog => '1', stderr => 1),
     qr/^Invalid number of calls for -j/, "-j99999999999 is invalid");
# no jit with -Dt, which traces the ops run by the interpreter
SKIP: {
    skip "no -DDEBUGGING", 1 unless $Config{ccflags} =~ /-DDEBUGGING/;
    like(runperl(switches => ['-Dt'], prog => 'my $i = 1; $i++', stderr => 1),
         qr/^\(-e:1\)\s+(?:int_)?preinc/m, "-Dt traces all ops");
}
# the number of the evals of the program
is(runperl(prog => 'sub f { eval q{__FILE__} } print f()', stderr => 1),
   "(eval 1)", "loading the jit does not count as eval");
# goto into a construct runs single ops, not the jitted code
is(runperl(switches => ['-X'],
           prog => 'my $i = 0; goto L; while ($i < 3) { L: $i++; print $i }',
           stderr => 1), "123", "goto into a loop");
# a copied optree has no call counters: the methods of a role
is(runperl(prog => 'role R { method m { 42 } } class C does R { }'
                 . ' class D does R { } print C->new->m, D->new->m',
           stderr => 1), "4242", "the methods of a role");
# the jitted code is shared by the threads: compiled by the one which
# runs it first, freed by another
SKIP: {
    skip "no ithreads", 1 unless $Config{useithreads};
    is(runperl(prog => 'use threads; sub f { my $s = 0;'
                     . ' for my $i (1..10) { $s += $i } $s }'
                     . ' print threads->create(\&f)->join, f()',
               stderr => 1), "5555", "code compiled in a thread");
}
{
    local $ENV{PERL5OPT} = '-j';
    is(runperl(prog => 'sub f { $_[0] + 1 } print f(41)', stderr => 1), "42",
       "-j in PERL5OPT");
}
SKIP: {
    skip "no -DDEBUGGING or no -Dusellvmjit", 6
        unless $llvm && $Config{ccflags} =~ /-DDEBUGGING/;
    local $ENV{PERL_JIT} = 'llvm';
    my $out = runperl(switches => ['-j2', '-Dk'],
                      prog => 'no inline; sub f { 1 } f() for 1..3', stderr => 1);
    my @c = $out =~ /jit: compile perl_jit_\d+ with \d+ ops/g;
    is(scalar @c, 2, "-j2: compiles main and the sub once") or diag $out;
    $out = runperl(switches => ['-j2', '-Dk'],
                   prog => 'no inline; sub f { 1 } f()', stderr => 1);
    @c = $out =~ /jit: compile perl_jit_\d+/g;
    is(scalar @c, 1, "-j2: a sub called once is not compiled") or diag $out;
    # a hot loop compiles a sub called once, and continues jitted
    $out = runperl(switches => ['-j2', '-Dk'],
        prog => 'no inline; sub f { my $s = 0; $s += $_ for 1..100; $s } print f()',
        stderr => 1);
    @c = $out =~ /jit: compile perl_jit_\d+ with \d+ ops from (\w+)/g;
    is("@c", "enter nextstate", "-j2: a hot loop compiles its sub") or diag $out;
    like($out, qr/^5050/m, "-j2: the loop continues jitted");
    # sort blocks and regex code blocks are run by nested run loops
    $out = runperl(switches => ['-j', '-Dkv'],
        prog => 'my @a = sort { lc($a) cmp lc($b) } 2, 1; q(a) =~ /a(?{ $x = 1 })/',
        stderr => 1);
    like($out, qr/^lc\d*:/m, "-j: the sort block is jitted");
    # the code of freed subs is freed
    $out = runperl(switches => ['-j', '-Dk'],
        prog => 'my $c = eval q{sub { $_[0] + 1 }}; $c->(1); undef $c; print 1',
        stderr => 1);
    like($out, qr/jit: free the code of the optree at nextstate/,
         "-j: frees the code of a freed sub");
}
SKIP: {
    skip "no -DDEBUGGING or no bbv jit", 10
        unless $bbv && $Config{ccflags} =~ /-DDEBUGGING/;
    local $ENV{PERL_JIT_INFER} = 0;
    my $out = runperl(switches => ['-jb2', '-Dk'],
                      prog => 'no inline; sub f { 1 } f() for 1..3', stderr => 1);
    my @c = $out =~ /bbv: optree at /g;
    is(scalar @c, 2, "-jb2: prepares main and the sub once") or diag $out;
    $out = runperl(switches => ['-jb2', '-Dk'],
                   prog => 'no inline; sub f { 1 } f()', stderr => 1);
    @c = $out =~ /bbv: optree at /g;
    is(scalar @c, 1, "-jb2: not a sub called once") or diag $out;
    # a hot loop compiles a sub called once, and continues jitted
    $out = runperl(switches => ['-jb2', '-Dk'],
        prog => 'no inline; no unroll; sub f { my ($s, $i) = (0, 0); while ($i < 100) { $s += $i; $i++ } $s } print f()',
        stderr => 1);
    like($out, qr/bbv: compile unstack \w+ with .*^4950/ms,
         "-jb2: a hot loop continues jitted");
    # a string eval runs once: only compiled with a hot loop
    $out = runperl(switches => ['-jb', '-Dk'],
                   prog => 'print eval q{1 + $_} for 1..3', stderr => 1);
    @c = $out =~ /bbv: optree at /g;
    is(scalar @c, 1, "-jb: a string eval is not compiled") or diag $out;
    like($out, qr/^234/m, "and run");
    $out = runperl(switches => ['-jb', '-Dk'],
        prog => 'no unroll; print eval q{my ($s, $i) = (0, 0); while ($i < 100) { $s += $i; $i++ } $s}',
        stderr => 1);
    @c = $out =~ /bbv: optree at /g;
    is(scalar @c, 2, "-jb: but with a hot loop") or diag $out;
    like($out, qr/^4950/m, "which continues jitted");
    # as a BEGIN block, also the one of each use
    $out = runperl(switches => ['-jb', '-Dk'],
                   prog => 'BEGIN { $x = 41 } BEGIN { $x++ } print $x',
                   stderr => 1);
    @c = $out =~ /bbv: optree at /g;
    is(scalar @c, 1, "-jb: a BEGIN block is not compiled") or diag $out;
    like($out, qr/^42/m, "and run");
    # the code of freed subs is freed
    $out = runperl(switches => ['-jb', '-Dk'],
        prog => 'my $c = eval q{sub { $_[0] + 1 }}; $c->(1); undef $c; print 1',
        stderr => 1);
    like($out, qr/bbv: free the code of the optree at /,
         "-jb: frees the code of a freed sub");
}

done_testing();

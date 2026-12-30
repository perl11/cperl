#!./perl -w

# perl -j: the LLVM jit. The jitted code must behave as the interpreter.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}
use strict;
use Config;

if (!$Config{usellvmjit}) {
    plan(tests => 1);
    like(runperl(switches => ['-j'], prog => '1', stderr => 1),
         qr/^This perl was not built with the LLVM jit/,
         "-j without -Dusellvmjit dies");
    exit;
}
skip_all_if_miniperl("no jit in miniperl");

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
plan(tests => 3 * @progs + 14);

# the inlined pp functions, if clang built their bitcode
my $bitcode = -f '../lib/auto/jit/pp.bc';

for my $p (@progs) {
    my ($prog, $name) = @$p;
    my $expect = runperl(prog => $prog, stderr => 1);
    is(runperl(switches => ['-j'], prog => $prog, stderr => 1),
       $expect, "-j: $name");
    # the subs are compiled on their 3rd call
    my $twice = "$prog for 1..3";
    is(runperl(switches => ['-j3'], prog => $twice, stderr => 1),
       runperl(prog => $twice, stderr => 1), "-j3: $name");
    SKIP: {
        skip "no pp.bc", 1 unless $bitcode;
        local $ENV{PERL_JIT_INLINE} = 1;
        is(runperl(switches => ['-j'], prog => $prog, stderr => 1),
           $expect, "-j, PERL_JIT_INLINE=1: $name");
    }
}
SKIP: {
    skip "no pp.bc or no -DDEBUGGING", 1
        unless $bitcode && $Config{ccflags} =~ /-DDEBUGGING/;
    local $ENV{PERL_JIT_INLINE} = 1;
    like(runperl(switches => ['-j', '-Dk'], prog => '1', stderr => 1),
         qr/jit: inline \d+ of \d+ functions of /, "PERL_JIT_INLINE=1 loads pp.bc");
}

# -j infers the native types of all code first
SKIP: {
    skip "no types::infer", 5 unless eval { require types::infer; 1 };
    my $loaded = 'print exists $INC{q(types/infer.pm)} ? 1 : 0';
    is(runperl(switches => ['-j'], prog => $loaded, stderr => 1), "1",
       "-j loads types::infer");
    is(runperl(prog => $loaded, stderr => 1), "0", "not without -j");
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

like(runperl(switches => ['-j0'], prog => '1', stderr => 1),
     qr/^Invalid number of calls for -j/, "-j0 is invalid");
{
    local $ENV{PERL5OPT} = '-j';
    is(runperl(prog => 'sub f { $_[0] + 1 } print f(41)', stderr => 1), "42",
       "-j in PERL5OPT");
}
SKIP: {
    skip "no -DDEBUGGING", 6 unless $Config{ccflags} =~ /-DDEBUGGING/;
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

#!./perl
# The origins of types: declared, inferred, hint [cperl #415]

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
    skip_all_if_miniperl("needs B");
}
use Config;
use B ();

plan 41;

my $DEBUGGING = $Config{ccflags} =~ /-DDEBUGGING\b/;

# ---- declared vs inferred diagnostics

my $pre = <<'EOF';
class Plain { has $v; }
sub f (Str $s) { ref(\$s) }
EOF

fresh_perl_is($pre . 'my Plain $o = Plain->new; print f($o), "\n";',
    "Type of arg \$s to f must be Str (not Plain) at - line 3, near \"\$o)\"\n"
    . "Execution of - aborted due to compilation errors.",
    {}, 'declared arg type mismatch: compile-time error');

fresh_perl_is($pre . 'my $o = Plain->new; print f($o), "\n";',
    "Type of arg \$s to f should be Str (not inferred Plain) at - line 3.\n"
    . "Type of arg \$s to f should be Str (not Plain) at - line 3.\nREF",
    {}, 'inferred arg type mismatch: compile-time warning, run-time check');

fresh_perl_is($pre . 'my $o = Plain->new; $o = "x"; print f($o), "\n";',
    "Type of arg \$s to f should be Str (not inferred Plain) at - line 3.\nSCALAR",
    {}, 'inferred type may be wrong: the run-time check passes');

fresh_perl_is($pre . 'my $o = Plain->new; no warnings "types"; print f($o), "\n";',
    "Type of arg \$s to f should be Str (not Plain) at - line 3.\nREF",
    { switches => ['-X'] }, 'inferred arg type warning is in the types category');

fresh_perl_is($pre . 'my Plain $o = Plain->new; my Str $s = $o;',
    "Type of scalar assignment to \$s must be Str (not Plain) at - line 3.",
    { switches => ['-Mtypes=strict'] }, 'declared assignment mismatch');

fresh_perl_is($pre . 'my $o = Plain->new; my Str $s = $o;',
    "Type of scalar assignment to \$s should be Str (not inferred Plain) at - line 3.",
    { switches => ['-Mtypes=strict'] }, 'inferred assignment mismatch names the inference');

fresh_perl_is($pre . 'my $o = Plain->new; my $p = $o; $o = ""; print "ok\n"',
    "ok", { switches => ['-Mtypes=strict'] },
    'no check of inferred lexical types');

# ---- the origin bits in B

sub padname_of {
    my ($cv, $name) = @_;
    my @names = ($cv->PADLIST->ARRAY)[0]->ARRAY;
    my @found = grep { B::class($_) ne 'SPECIAL' && $_->LEN && $_->PVX eq $name }
                @names;
    return $found[-1];
}

{
    my $code = 'class Plain2 { has $v; } my $o = Plain2->new; my int $i = 1;'
             . ' my Plain2 $d = Plain2->new; $o; $d; $i';
    my $cv = eval "sub { $code }" or die $@;
    my $b = B::svref_2object($cv);
    my $o = padname_of($b, '$o');
    my $d = padname_of($b, '$d');
    my $i = padname_of($b, '$i');
    ok($o->FLAGS & B::PADNAMEt_INFERRED(), 'inferred lexical type: PADNAMEt_INFERRED');
    ok(!($o->FLAGS & B::SVpad_TYPED()), '  not typed');
    is($o->TYPE->NAME, 'Plain2', '  with the class');
    ok($d->FLAGS & B::SVpad_TYPED(), 'declared lexical type: TYPED');
    ok(!($d->FLAGS & B::PADNAMEt_INFERRED()), '  not inferred');
    ok($i->FLAGS & B::SVpad_TYPED(), 'declared coretype: TYPED');
}

# all ops of an optree, depth first
sub ops {
    my ($op, $list) = @_;
    $list ||= [];
    return $list if !$op || !$$op;
    push @$list, $op;
    if ($op->flags & B::OPf_KIDS()) {
        for (my $k = $op->first; $$k; $k = $k->sibling) {
            ops($k, $list);
            last unless $k->can('sibling');
        }
    }
    return $list;
}
sub origin { $_[0]->rettype >> 6 }
sub rtype  { $_[0]->rettype & 0x3f }

{
    my $cv = eval 'sub { my int $x = $_[0]; my $y = $x + 1; $y }' or die $@;
    my @ops = @{ ops(B::svref_2object($cv)->ROOT) };
    my @pn = (B::svref_2object($cv)->PADLIST->ARRAY)[0]->ARRAY;
    my ($xi) = grep { B::class($pn[$_]) ne "SPECIAL" && $pn[$_]->LEN
                      && $pn[$_]->PVX eq q($x) } 0..$#pn;
    my ($padsv) = grep { $_->name =~ /padsv$/ && $_->targ == $xi } @ops;
    ok($padsv, 'found the padsv of my int $x');
    is(origin($padsv), 3, '  its rettype is declared');
    is(rtype($padsv), 5, "  as Int, the boxed coretype of int");
    my ($add) = grep { $_->name eq 'int_add' } @ops;
    ok($add, 'add promoted to int_add');
    is(origin($add), 2, '  with an inferred rettype');
}

# inlined: the cloned ops and hidden lexicals keep their origin
fresh_perl_is(<<'EOF', "ok 4\nok\n", {}, 'origin kept through inlining');
use B;
sub g { my int $x = $_[0]; $x + 1 }
sub ops { my ($op, $l) = @_; return $l if !$op || !$$op; push @$l, $op;
  if ($op->flags & B::OPf_KIDS) { for (my $k = $op->first; $$k; $k = $k->sibling) { ops($k, $l) } }
  $l }
my $r = g(3);
print "ok $r\n";
my @main = grep { $_->name eq 'int_add' } @{ ops(B::main_root, []) };
my @sub  = grep { $_->name eq 'int_add' } @{ ops(B::svref_2object(\&g)->ROOT, []) };
my @names = grep { B::class($_) ne 'SPECIAL' && $_->LEN && $_->PVX eq '$x' }
            (B::main_cv->PADLIST->ARRAY)[0]->ARRAY;
print @main && @sub && $main[0]->rettype == $sub[0]->rettype
    && $main[0]->rettype >> 6 == 2
    && @names && $names[0]->FLAGS & B::SVpad_TYPED
    && $names[0]->TYPE->NAME eq 'int'
    ? "ok\n" : "not ok @main @sub @names\n";
EOF

fresh_perl_is(<<'EOF', "ok 6\nok\n", {}, 'origin kept through unrolling');
use B;
sub ops { my ($op, $l) = @_; return $l if !$op || !$$op; push @$l, $op;
  if ($op->flags & B::OPf_KIDS) { for (my $k = $op->first; $$k; $k = $k->sibling) { ops($k, $l) } }
  $l }
my $s = 0;
for my $i (0..2) { my int $k = $i; $s += $k * 2 }
print "ok $s\n";
my @mul = grep { $_->name eq 'int_multiply' } @{ ops(B::main_root, []) };
print @mul >= 3 && !grep({ $_->rettype != $mul[0]->rettype } @mul)
    && $mul[0]->rettype >> 6 == 2
    ? "ok\n" : "not ok " . scalar(@mul) . "\n";
EOF

# ---- the multi dispatch hint: the guard and the fallback

{
    package Obj { sub new { bless {}, shift } }
    multi sub mh (Int $x) { "Int" }
    multi sub mh (Str $x) { "Str" }
    multi sub mh (Num $x) { "Num" }
    multi sub mh ($x)     { "Any" }
    sub call_mh { mh($_[0]) }

    my $ops = ops(B::svref_2object(\&call_mh)->ROOT);
    my ($guard) = grep { $_->name eq 'multihint' } @$ops;
    ok($guard, 'an unbound multi call gets the multihint guard');
    is(origin($guard), 1, '  its rettype is a hint');
    my $c = eval 'sub { mh(1) }';
    ok(!grep({ $_->name eq 'multihint' } @{ ops(B::svref_2object($c)->ROOT) }),
       'a call bound at compile-time has no guard');

    my @r = map { call_mh($_) } (1, "a", 2, "b", 1.5);
    is("@r", "Int Str Int Str Num", 'hinted calls');
    # objects are never hinted: the generic dispatch
    is(call_mh(Obj->new), "Any", 'object arg: generic dispatch');
    # megamorphic: -1 is an Int, 1 a non-negative Int, undef, ~0 an UInt
    sub gen_mh { goto &mh }
    my @v = (-1, undef, ~0, 3, "c", 2.5, [1], 0);
    @r = map { call_mh($_) } @v;
    is("@r", join(" ", map { gen_mh($_) } @v),
       "megamorphic call falls back to the generic dispatch");
    is("@r[0,1,3,4,5]", "Int Any Int Str Num", "  with the same candidates");
    ok(!grep({ $_->name eq "multihint" } @{ ops(B::svref_2object(\&call_mh)->ROOT) }),
       "  the guard became the gv op it was");

    # a new candidate clears the hint
    sub call_mh2 { mh($_[0]) }
    is(call_mh2(-5), "Int", 'hinted Int');
    eval 'multi sub mh (UInt $x) { "UInt" } 1' or die $@;
    is(call_mh2(~0), "UInt", 'a new candidate is dispatched');
    is(call_mh2(-5), "Int", '  and the old ones');

    # the GV holds another sub: the hint is not used
    {
        no warnings 'redefine';
        local *mh = sub { "plain" };
        is(call_mh2(1), "plain", 'redefined sub: no hint');
    }
    is(call_mh2(1), "Int", 'restored multi sub');

    # magical args are never hinted
    my $tied;
    { package TS; sub TIESCALAR { bless [] } sub FETCH { "s" } }
    tie $tied, 'TS';
    is(call_mh2($tied), "Str", 'magical arg: generic dispatch');

    # recursion: each depth has its own hint
    multi sub rec (Int $n) { $n <= 0 ? 0 : 1 + rec_call($n - 1) }
    multi sub rec (Str $n) { "s" }
    sub rec_call { rec($_[0]) }
    is(rec_call(5), 5, 'recursive hinted calls');
    is(rec_call("x"), "s", '  and another type');
}

SKIP: {
    skip "no threads", 1 unless $Config{useithreads};
    fresh_perl_is(<<'EOF', "Int Str Num|Int Str Num", {}, 'hints in threads');
use threads;
multi sub foo (Int $x) { "Int" }
multi sub foo (Str $x) { "Str" }
multi sub foo (Num $x) { "Num" }
sub call { foo($_[0]) }
my $main = join " ", map { call($_) } (1, "a", 1.5);
my $thr = threads->create(sub { join " ", map { call($_) } (1, "a", 1.5) });
print "$main|", $thr->join;
EOF
}

SKIP: {
    skip "no DEBUGGING", 4 unless $DEBUGGING;
    my $prog = <<'EOF';
multi sub foo (Int $x) { "Int" }
multi sub foo (Str $x) { "Str" }
multi sub foo (Num $x) { "Num" }
multi sub foo ($x)     { "Any" }
sub call { foo($_[0]) }
call($_) for (1, "a", 1, -1, 1.5, undef, "b");
EOF
    my $out = fresh_perl($prog, { switches => ["-Dk"], stderr => 1 });
    my @hint = $out =~ /multi_hint main::foo => main::foo\((\w+)\) \[(\d)\]/g;
    is("@hint", "Int 1 Str 2 Int 3 Num 4", 'guard misses add entries');
    like($out, qr/multi_hint main::foo: off/, 'a fifth combination: off');
    unlike($out, qr/multi_hint main::foo => main::foo\(Any\)/,
           'no entries after off');
    $out = fresh_perl(q(my int $i = 1; $i), { switches => ["-Dx"], stderr => 1 });
    like($out, qr/RETTYPE = Int \(declared\)/, '-Dx shows declared rettypes');
}

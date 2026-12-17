#!./perl

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
}
use strict;
use warnings;
use Config;

plan(tests => 108);

my $has_B = !is_miniperl() && $Config{extensions} =~ /\bB\b/;
my $debugging = $Config{ccflags} =~ /-DDEBUGGING/;

# How many foreach loops does the sub execute? The unrolled loop is still
# in the optree, but not executed.
sub runs_loop {
    my $cv = shift;
    require B;
    my @todo = (B::svref_2object($cv)->START);
    my %seen;
    my $n = 0;
    while (my $op = shift @todo) {
        next if !$$op or $seen{$$op}++;
        $n++ if $op->name eq 'enteriter';
        push @todo, $op->next;
        push @todo, $op->other if $op->can('other');
    }
    return $n;
}

sub unrolled {
    my ($cv, $name) = @_;
  SKIP: {
        skip "no B", 1 unless $has_B;
        ok(!runs_loop($cv), "$name: unrolled");
    }
}

sub not_unrolled {
    my ($cv, $name) = @_;
  SKIP: {
        skip "no B", 1 unless $has_B;
        ok(runs_loop($cv), "$name: not unrolled");
    }
}

# the qualifying forms, with the same results as the loop
sub range { my @r; for my $i (1..3) { push @r, $i * 2 } "@r" }
sub range_nu { no unroll; my @r; for my $i (1..3) { push @r, $i * 2 } "@r" }
is(range(), "2 4 6", 'for my $i (1..3)');
is(range(), range_nu(), 'same as the loop');
unrolled(\&range, 'range');
not_unrolled(\&range_nu, 'no unroll');

sub defrange { my $r = ""; for (1..3) { $r .= "<$_>" } $r }
$_ = "outer";
is(defrange(), "<1><2><3>", 'for (1..3)');
is($_, "outer", '$_ restored');
not_unrolled(\&defrange, 'for (1..3): copies of range values are slower');

sub defmod { my $r = ""; print "" for 1..2; for (1..2) { $_ .= "x"; $r .= $_ } $r }
is(defmod(), "1x2x", 'range values are modifiable copies');
is(defmod(), "1x2x", 'and fresh each time');

sub list { my $r = ""; for my $x (1, 2, "c") { $r .= $x } $r }
is(list(), "12c", 'for my $x (1, 2, "c")');
unrolled(\&list, 'constant list');

sub qwlist { my $r = ""; for my $x (qw(a b c)) { $r .= uc $x } $r }
is(qwlist(), "ABC", 'qw()');
unrolled(\&qwlist, 'qw()');

sub deflist { my @r; for (qw(a b)) { push @r, $_ } "@r" }
$_ = "outer";
is(deflist(), "a b", 'for (qw(a b))');
is($_, "outer", '$_ restored');
unrolled(\&deflist, 'for (qw(...))');

use constant N => 4;
sub folded { my $s = 0; for my $i (0..N-1) { $s += $i } $s }
is(folded(), 6, 'for my $i (0..N-1)');
unrolled(\&folded, 'folded range');

sub neg { my $r = ""; for my $i (-2..1) { $r .= $i } $r }
is(neg(), "-2-101", 'negative range');

sub eight { my $r = ""; for my $i (1..8) { $r .= $i } $r }
sub nine  { my $r = ""; for my $i (1..9) { $r .= $i } $r }
is(eight(), "12345678", '8 iterations');
is(nine(), "123456789", '9 iterations');
unrolled(\&eight, '8 iterations');
not_unrolled(\&nine, 'too many iterations');

# the loop variable
our $g = "g";
sub global { my $r = ""; for $g (1, 2) { $r .= $g } $r }
is(global(), "12", 'for $g (...)');
is($g, "g", 'global loop variable restored');
unrolled(\&global, 'global loop variable');

sub id { $_[0] }
sub outerlex { my $v = "v"; my $r = ""; for $v (1, 2) { $r .= id($v) } "$r $v" }
is(outerlex(), "12 v", 'outer lexical loop variable restored');
unrolled(\&outerlex, 'outer lexical loop variable');
sub outerrange { my $v = "v"; my $r = ""; for $v (1..2) { $v .= "x"; $r .= $v } "$r $v" }
is(outerrange(), "1x2x v", 'outer lexical loop variable of a range restored');
not_unrolled(\&outerrange, 'lvalue loop variable of a range');

sub modvar { my $r = ""; for my $i (1..3) { $i++; $r .= $i } $r }
is(modvar(), "234", 'modified lexical loop variable');
not_unrolled(\&modvar, 'modified loop variable of a range');

sub inc { $_[0]++ }
sub byref { my $r = ""; for my $i (1..2) { inc($i); $r .= $i } $r }
is(byref(), "23", 'loop variable passed by reference');

like(eval { for (1, 2) { $_++ } 1 } // $@,
     qr/^Modification of a read-only value attempted/, 'read-only $_');
like(eval { for my $x (1, 2) { $x++ } 1 } // $@,
     qr/^Modification of a read-only value attempted/, 'read-only $x');
like(eval { for my $x (1, 2) { inc($x) } 1 } // $@,
     qr/^Modification of a read-only value attempted/, 'read-only $_[0]');
sub foldmod { my $r = ""; for (1+1, 3*1) { $_++; $r .= $_ } $r }
is(foldmod(), "34", 'folded constants are copied');

sub refs { my @r; for (1, 2, 3) { push @r, \$_ } my @s; for my $i ("a", "b") { push @s, \$i } join ",", map $$_, @r, @s }
is(refs(), "1,2,3,a,b", 'each iteration has its own value');
unrolled(\&refs, 'references to the loop variable');

sub mapalias { my $r = ""; for my $i (1..2) { map { $_ *= 10 } $i; $r .= $i } $r }
is(mapalias(), "1020", 'map aliases the loop variable');

# lexicals and local in the body
sub lexrefs { my @r; for my $i (0..2) { my $y = $i; push @r, \$y } join ",", map $$_, @r }
is(lexrefs(), "0,1,2", 'each iteration has its own lexicals');
unrolled(\&lexrefs, 'my in the body');

my @destroyed;
package D { sub new { bless [$_[1]] } sub DESTROY { push @destroyed, "d$_[0][0]" } }
sub destroy { for my $i (1, 2) { my $o = D->new($i); push @destroyed, "b$i" } "@destroyed" }
is(destroy(), "b1 d1 b2 d2", 'lexicals are freed at the end of each iteration');

our $lg = 0;
sub localg { my $r = ""; for (1, 2, 3) { local $lg = $lg + $_; $r .= $lg } "$r $lg" }
is(localg(), "123 0", 'local is restored at the end of each iteration');
unrolled(\&localg, 'local in the body');

# side effects, nested data, context
my %h;
sub nested { for my $k (qw(a b)) { $h{$k}{x} = [$k, length $k] } join ",", map "$_=@{$h{$_}{x}}", sort keys %h }
is(nested(), "a=a 1,b=b 1", 'nested data');

my @order;
sub f1 { push @order, "f$_[0]"; 1 }
sub g1 { push @order, "g"; 2 }
sub order { for my $i (1..3) { my @x = (f1($i), g1()) } "@order" }
is(order(), "f1 g f2 g f3 g", 'order of side effects');

sub ctx { my $c = ""; for (1) { $c = wantarray ? "L" : defined wantarray ? "S" : "V" } $c }
my @l = ctx(); my $s = ctx();
is("$l[0]$s", "LS", 'wantarray in the body');
unrolled(\&ctx, 'wantarray');

sub ret { for my $i (1..3) { return $i if $i == 2 } 0 }
is(ret(), 2, 'return in the body');
unrolled(\&ret, 'return');

# the values left on the stack by the copies (the alias assignments, the
# statements without nextstate) must not leak into the list of the caller
sub listmod { my $s = 0; $s += $_ for 1, 2, 3; ($s, 7) }
is(join(" ", listmod()), "6 7", 'statement modifier before a list');
unrolled(\&listmod, 'statement modifier before a list');
sub listpush { my @r = (1, 2); push @r, $_ for 4, 5, 6; @r }
is(join(" ", listpush()), "1 2 4 5 6", 'push in a statement modifier');
unrolled(\&listpush, 'push in a statement modifier');
sub mapbody { map { my $t = 0; $t += $_ for 1, 2, 3; $t } 1 .. 2 }
is(join(" ", mapbody()), "6 6", 'in a map block');
unrolled(\&mapbody, 'in a map block');
sub maplist { (0, map { my $t = $_; for my $i (0..2) { $t += $i } ($t, -$t) } 1 .. 2) }
is(join(" ", maplist()), "0 4 -4 5 -5", 'in a map block returning a list');
unrolled(\&maplist, 'in a map block returning a list');
sub piles { (map { my $n = 0; $n++ for 1, 2, 3, 4, 5, 6, 7, 8; $n } 1 .. 3), 9 }
is(join(" ", piles()), "8 8 8 9", '8 aliases in a map block');
is(scalar(() = piles()), 4, '8 aliases in a map block: count');
unrolled(\&piles, '8 aliases in a map block');

sub sum { my @a = (10, 20, 30); my $s = 0; for my $i (0..2) { $s += $a[$i] } $s }
is(sum(), 60, 'sum loop');

sub dies { my $r = ""; for my $i (1..3) {
        die "died at $i\n" if $i == 2;
        $r .= $i } $r }
is(eval { dies() } // $@, "died at 2\n", 'die in the body');

# line numbers
my (@warn, $l1, $l2);
{
    local $SIG{__WARN__} = sub { push @warn, $_[0] };
    my $u;
    $l1 = __LINE__ + 2;
    for my $i (1..2) {
        my $x = "x" . $u;
    }
    $l2 = __LINE__ + 2;
    for (1, 2) {
        warn "w$_";
    }
}
like($warn[0], qr/uninitialized value \$u .* line $l1\.$/, 'warning line 1');
like($warn[1], qr/uninitialized value \$u .* line $l1\.$/, 'warning line 2');
like($warn[2], qr/^w1 at .* line $l2\.$/, 'warn line 1');
like($warn[3], qr/^w2 at .* line $l2\.$/, 'warn line 2');
is(scalar @warn, 4, 'warnings');

my @lines;
sub callee { push @lines, (caller)[2] }
sub calls { for (1, 2) {
        callee();
    } "@lines" }
my $line = __LINE__ - 2;
is(calls(), "$line $line", 'caller');
like(eval { dies(); 1 } // $@, qr/^died at 2$/, 'die');
sub dieline { for my $i (1..2) {
    die "x$i" } 1 }
eval { dieline() };
like($@, qr/^x1 at .* line ${\(__LINE__-2)}\.$/, 'die line');
unrolled(\&dieline, 'die');

# not unrolled
sub notvoid { my $s = 0; for my $i (1..2) { $s += $i } }
not_unrolled(\&notvoid, 'not in void context');
sub withnext { my $r = ""; for my $i (1..3) { next if $i == 2; $r .= $i } $r }
is(withnext(), "13", 'next');
not_unrolled(\&withnext, 'next');
sub withlast { my $r = ""; for my $i (1..3) { last if $i == 2; $r .= $i } $r }
not_unrolled(\&withlast, 'last');
sub withredo { my $r = ""; my $n = 0; for my $i (1..3) { redo if !$n++; $r .= $i } $r }
is(withredo(), "123", 'redo');
not_unrolled(\&withredo, 'redo');
sub withcont { my $r = ""; for my $i (1..3) { $r .= $i } continue { $r .= "," } $r }
is(withcont(), "1,2,3,", 'continue');
not_unrolled(\&withcont, 'continue block');
sub labeled { my $r = ""; L: for my $i (1..3) { $r .= $i } $r }
not_unrolled(\&labeled, 'label');
sub nested_loop { my $r = ""; for my $i (1..2) { for my $j (1..2) { $r .= "$i$j" } } $r }
is(nested_loop(), "11122122", 'nested loops');
not_unrolled(\&nested_loop, 'nested loop');
SKIP: {
    skip "no B", 1 unless $has_B;
    is(runs_loop(\&nested_loop), 1, 'the inner loop is unrolled');
}
sub inner_cond { my $r = ""; for my $i (1..2) { $r .= "<"; if ($i) { print "" for 1, 2 } $r .= $i } $r }
is(inner_cond(), "<1<2", 'a modifier loop under a condition in a loop');
SKIP: {
    skip "no B", 1 unless $has_B;
    is(runs_loop(\&inner_cond), 1, 'the conditional inner loop is unrolled');
}
sub withclosure { my @s; for my $x (1..2) { push @s, sub { $x } } join ",", map $_->(), @s }
is(withclosure(), "1,2", 'closure');
not_unrolled(\&withclosure, 'closure');
sub withevalstr { my $r = ""; for my $i (1..2) { $r .= eval '$i' } $r }
is(withevalstr(), "12", 'eval string');
not_unrolled(\&withevalstr, 'eval');
sub withevalblk { my $r = ""; for my $i (1..2) { $r .= eval { $i } } $r }
not_unrolled(\&withevalblk, 'eval block');
sub withstate { use feature "state"; my $r = ""; for my $i (1..2) { state $n = 0; $r .= $n++ } $r }
is(withstate(), "01", 'state');
not_unrolled(\&withstate, 'state');
sub withsort { my @r; for my $i (1..2) { push @r, sort { lc($a) cmp lc($b) } 1, $i } "@r" }
not_unrolled(\&withsort, 'sort block');
sub withmatch { my $r = 0; for (qw(a b)) { $r++ if /a/ } $r }
is(withmatch(), 1, 'match');
not_unrolled(\&withmatch, 'regex');
sub nonconst { my $n = 2; my $r = ""; for my $i (1..$n) { $r .= $i } $r }
not_unrolled(\&nonconst, 'no constant range');
sub manyops { my $r = 0; for my $i (1..8) {
        $r += $i * 2 + $i * 3 + $i * 4 + $i * 5 + $i * 6 + $i * 7 + $i * 8 + $i * 9 } $r }
is(manyops(), 1584, 'many ops');
not_unrolled(\&manyops, 'too many ops');

# the reasons
SKIP: {
    skip "no DEBUGGING", 5 unless $debugging;
    my $out = runperl(switches => ['-Dk'], stderr => 1,
                      prog => 'for my $i (1..2) { next } for (1..20) {} for (1, 2) { L: 1 } my @a; for (1, 2) { push @a, sub {1} } for (1..2) { 1 } 1');
    like($out, qr/unroll: not unrollable: loop control/, '-Dk loop control');
    like($out, qr/unroll: not unrollable: too many iterations/, '-Dk too many iterations');
    like($out, qr/unroll: not unrollable: label/, '-Dk label');
    like($out, qr/unroll: not unrollable: closure/, '-Dk closure');
    like($out, qr/unroll: not unrollable: global loop variable of a range/, '-Dk global loop variable of a range');
}

SKIP: {
    skip "no B", 3 unless $has_B;
    require B::Deparse;
    my $d = B::Deparse->new->coderef2text(\&range);
    like($d, qr/foreach my \$i \(1 \.\. 3\) \{\s+push \@r, \$i \* 2;\s+\}/, 'Deparse');
    $d = B::Deparse->new->coderef2text(\&deflist);
    like($d, qr/foreach \$_ \('a', 'b'\)/, 'Deparse $_');
    my $sub = eval "sub $d";
    is($sub && $sub->(), "a b", "Deparse round trip") or diag("$d\n$@");
}

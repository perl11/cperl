#!./perl

# The bbv jit: with -jb the code behaves as interpreted, with the same
# values, flags, body types, warnings and errors.
# See t/run/switchj.t for the -j switch.

use strict;
use Config;
use Test::More;
use File::Temp ();

require jit::bbv;
ok(defined $jit::bbv::VERSION, "jit::bbv loads without -j");
if (!jit::bbv::supported()) {
    is(ref jit::bbv::stats(), 'HASH', "no bbv jit on this platform");
    done_testing;
    exit;
}

my $perl = $^X;
my @inc = map { "-I$_" } @INC;
my $dir = File::Temp::tempdir(CLEANUP => 1);

# the flags and the body type of a scalar
my $pre = <<'EOS';
use B ();
sub fl {
    my $o = B::svref_2object(\$_[0]);
    # without PADTMP, PADSTALE and TEMP
    sprintf "%s:%x", B::class($o), $o->FLAGS & ~0x000e0000;
}
EOS

sub run_prog {
    my ($sw, $prog, %env) = @_;
    my $file = "$dir/prog.pl";
    open my $fh, '>', $file or die "$file: $!";
    print $fh $pre, $prog;
    close $fh;
    local @ENV{keys %env} = values %env;
    # no native types, they are not specialized
    local $ENV{PERL_JIT_INFER} = 0 unless exists $env{PERL_JIT_INFER};
    return scalar `"$perl" @inc $sw "$file" 2>&1`;
}

# the same output with and without the jit, and with a threshold
sub same {
    my ($prog, $name, $like) = @_;
    my $expect = run_prog('', $prog);
    like($expect, $like, "$name: interpreted") if $like;
    for my $sw ('-jb', '-jb3') {
        is(run_prog($sw, $prog), $expect, "$sw: $name");
    }
}

like(run_prog('-jb', 'print exists $INC{q(jit/bbv.pm)} ? 1 : 0'), qr/^1$/,
     "-jb loads jit::bbv");
like(run_prog('-j', 'print exists $INC{q(jit/bbv.pm)} ? 1 : 0',
              PERL_JIT => 'bbv'), qr/^1$/, "PERL_JIT=bbv -j loads jit::bbv");
like(run_prog('', 'print exists $INC{q(jit/bbv.pm)} ? 1 : 0'), qr/^0$/,
     "not without -j");

# IV:1101 is an IV without body with IOK and pIOK
same(<<'EOS', 'while loop with integers', qr/^499500 1000 IV:1101 IV:1101$/);
my ($i, $s) = (0, 0);
while ($i < 1000) { $s += $i; $i++ }
my @f = (fl($i), fl($s));
print "$s $i @f\n";
EOS

same(<<'EOS', 'for loop, all integer ops', qr/^3325 2097152 39 -4187746 IV:1101/);
my ($a, $b, $c, $d) = (0, 1, 0, 0);
for (my $i = 0; $i < 50; $i++) {
    $a = $a + $i * 3 - 7;
    $b = $b * 2 if $i <= 20;
    $c++ if $i >= 10;
    $c-- if $i == 40;
    $d = $i if $i != 49;
    my $t = $i > 25 ? $a - $b : $b - $a;
    $d += $t if $t < 0;
}
my @f = map { fl($_) } $a, $b, $c, $d;
print "$a $b $c $d @f\n";
EOS

same(<<'EOS', 'integer overflow to NV and UV');
my $i = 9223372036854775800;
my $n = 0;
my @r;
while ($n < 12) { $i++; $n++; push @r, fl($i) }
my $j = 9223372036854775800;
my $k = $j + 100;
my $m = $j * 3;
my $l = -$j - 1000;
my $p = -9223372036854775807;
$p--; $p--;
my $q = 4611686018427387904;
$q = $q + $q;
my $u = 9223372036854775807; my $v = $u++;
my @f = map { fl($_) } $k, $m, $l, $p, $q, $u, $v;
print "$i @r\n$k $m $l $p $q $u $v\n@f\n";
EOS

same(<<'EOS', 'floating point ops, and integer valued NVs');
my ($x, $y, $n) = (0.5, 1.25, 0);
while ($n < 20) { $x = $x * 1.5 + 0.25; $y = $y - $x * 0.125; $n++ }
my $two = 2.0; my $three = 3.0;
my $five = $two + $three;
my $six = $two * $three;
my $m1 = $two - $three;
my $h = $two * 0.5;
my $nan = 9**9**9; $nan = $nan - $nan;
my $nn = $nan + 1.5;
my $inf = 9**9**9; my $i2 = $inf * 2.5;
my $z = -0.0; my $zz = $z * 1.5;
my @f = map { fl($_) } $x, $y, $five, $six, $m1, $h, $two, $nn, $i2, $zz;
print "$x $y $five $six $m1 $h $nn $i2 $zz\n@f\n";
EOS

same(<<'EOS', 'a lexical changes its type in a loop');
my $x = 1; my @r;
for (my $i = 0; $i < 12; $i++) {
    $x = $x + 1;
    $x = 1.5      if $i == 3;
    $x = "7"      if $i == 5;
    $x = "12abc"  if $i == 7;
    $x = undef    if $i == 9;
    no warnings;
    push @r, fl($x), defined $x ? $x : "undef";
}
print "@r\n";
EOS

same(<<'EOS', 'strings, undef and warnings');
use warnings;
my ($s, $u, $t) = ("10", undef, "3abc");
my $i = 0;
while ($i < 3) {
    my $a = $s + $i;
    my $b = $u + 1;
    my $c = $t * 2;
    my $d = $s < $i ? 1 : 0;
    my @f = map { fl($_) } $s, $a, $b, $c;
    print "$a $b $c $d @f\n";
    $i++;
}
EOS

same(<<'EOS', 'tied scalars and overloading');
package Cnt; sub TIESCALAR { bless [0] } sub FETCH { ++$_[0][0] }
sub STORE { print "store $_[1]\n" }
package Num; use overload '+' => sub { Num->new($_[0][0] + (ref $_[1] ? $_[1][0] : $_[1]) + 100) },
    '<' => sub { print "lt\n"; 0 }, '""' => sub { "N$_[0][0]" }, '++' => sub { $_[0][0] += 10; $_[0] };
sub new { bless [$_[1]] }
package main;
tie my $t, 'Cnt';
my $o = Num->new(1);
my ($i, $s) = (0, 0);
while ($i < 4) {
    $s = $s + $t;
    $t = $i + 1;
    my $r = $o + $i;
    $o++;
    print "$s $r $o ", ($o < $i ? "y" : "n"), "\n";
    $i++;
}
EOS

same(<<'EOS', 'readonly values and errors');
for my $x (1) {
    eval { $x++ }; print "1: $@";
    eval { $x = $x + 1 }; print "2: $@";
}
my $c = 5;
Internals::SvREADONLY($c, 1);
for (1 .. 2) {
    eval { $c += 1 }; print "3: $@";
    eval { my $d = 1; $c = $d }; print "4: $@";
    print $c + 1, "\n";
}
EOS

same(<<'EOS', 'recursion', qr/^6765 3628800$/);
sub fib { my $n = shift; $n < 2 ? $n : fib($n-1) + fib($n-2) }
sub fac { my $n = shift; $n > 1 ? $n * fac($n-1) : 1 }
print fib(20), " ", fac(10), "\n";
EOS

same(<<'EOS', 'lexicals of a loop body, local and closures');
our $g = 0; my @subs; my $s = 0;
for (my $i = 0; $i < 6; $i++) {
    my $j = $i * 2;
    local $g = $g + $j;
    push @subs, sub { $j + $i };
    my $k;
    $k = $j + 1;
    $s += $k + $g;
}
print "$s $g ", join(",", map { $_->() } @subs), "\n";
EOS

same(<<'EOS', 'foreach, next, last, redo and labels');
my ($s, $r, @o) = (0, 0);
for my $i (1 .. 20) { next if $i == 3; last if $i > 15; $s += $i * 2 }
for my $x (3, 1.5, 4) { $r = $r + $x }
OUTER: for my $i (1 .. 4) {
    my $j = 0;
    while ($j < 4) { $j++; next OUTER if $j > $i; push @o, $i * $j }
}
my $n = 0;
for my $i (1 .. 3) { if ($n < 5) { $n++; redo } $n = $n + 10 }
print "$s $r @o $n\n";
EOS

same(<<'EOS', 'aliases of the same scalar');
my $y = 1; my @r;
for my $x ($y) {
    for (my $i = 0; $i < 5; $i++) {
        $x = $x + 1;
        $y = $y * 2;
        $x = $y;
        push @r, $x, $y;
    }
}
my ($p, $q) = (2, 2.5);
for my $x ($p, $q, $p) { $x = $x + 0.5; $p = $p + 1; }
my @f = (fl($p), fl($q));
print "@r $p $q @f\n";
EOS

same(<<'EOS', 'the values of the ops');
my ($i, $j, @r) = (3, 0);
for (1 .. 4) {
    my $a = $i++ + $i--;
    my $b = ++$j * $j--;
    my $c = ($i < 3);
    my $d = ($i == 3) + 5;
    my $e = $i && $j;
    my $f = $j || $i;
    my $g = ($j > 5) || 7;
    my $h = $j ? $i : $a;
    $i = $j = $i + 1;
    push @r, fl($c), fl($a), fl($e), $a, $b, $c + 0, $d, $e, $f, $g, $h;
}
print "@r\n";
EOS

same(<<'EOS', 'assignments', qr/^IV:1101 NV:2202 /);
my $a = 5; my $b; my $c = 2.5; my ($d, $e, $f);
my @r;
for (1 .. 3) {
    $b = $a; $d = $c; $e = $b; $e = $d; $f = $e; $f = $a;
    my $g = $a; my $h = $c; my $u = undef; $u = $a;
    push @r, map { fl($_) } $b, $d, $e, $f, $g, $h, $u;
    $a = $a + 1; $c = $c * 1.5;
}
print "@r $b $d $e $f\n";
EOS

same(<<'EOS', 'many values on the stack');
my ($a, $b) = (1, 2);
my @l;
for (1 .. 3) {
    @l = ($a, $b, $a, $b, $a, $b, $a, $b, $a, $b, $a, $b, $a, $b, $a, $b,
          $a, $b, $a, $b, $a + $b, $a * $b, $a, $b, $a, $b, 1, 2, 3, 4);
    $a = $a + scalar(@l);
}
print "@l $a\n";
EOS

same(<<'EOS', 'sort blocks, map and grep');
my @a = map { ($_ * 7919) % 101 } 1 .. 40;
my $lim = 50;
my @s = sort { $a <=> $b } @a;
my @t = sort { my $x = $a + 1; my $y = $b + 1; $y <=> $x } @a;
my @g = grep { $_ < $lim } @a;
my @m = map { my $v = $_ * 2; $v + 1 } @a;
print "@s[0..4] @t[0..4] ", scalar(@g), " @m[0..4]\n";
EOS

same(<<'EOS', 'eval, die and string evals', qr/^caught x 5 55$/);
my $r = eval { my $i = 1; $i = $i + 1; die "x\n"; 1 };
my $c = defined $r ? "no" : "caught $@";
chomp $c;
my $n = 0;
for my $k (1 .. 5) {
    $n++ if !defined eval { my $j = $k * 2; die "y\n" if $j > 0; 1 };
}
my $s = 0;
for my $k (1 .. 10) { $s += eval q{ my $j = 0; my $t = 0; while ($j < $k) { $j++; $t = $t + 1 } $t } }
print "$c $n $s\n";
EOS

# the code of a freed sub is freed, and its memory is used again
like(run_prog('-jb', <<'EOS'), qr/^55 1 1 1 1$/, "the code of freed optrees is freed");
my $s = 0;
for my $k (1 .. 10) {
    my $f = eval q{ sub { my $j = 0; while ($j < $_[0]) { $j++ } $j } };
    $s += $f->($k);
}
my $st = jit::bbv::stats();
print "$s ", join(" ", map { $_ ? 1 : 0 } $st->{freed}, $st->{versions},
                  $st->{inline}, $st->{used} < $st->{bytes}), "\n";
EOS

SKIP: {
    skip "no -DDEBUGGING", 3 unless $Config{ccflags} =~ /-DDEBUGGING/;
    my $out = run_prog('-jb -Dk', <<'EOS');
my ($i, $s) = (0, 0);
while ($i < 100) { $s += $i; $i++ }
print "sum $s\n";
EOS
    like($out, qr/^sum 4950$/m, "-Dk: the loop");
    # the loop: with the guards, and without for the known types
    like($out, qr/bbv: compile \w+ \w+ with \d+ ops, [1-9]\d* inline, \d+ exits, \d+ bytes:\n/,
         "a version for the empty context");
    like($out, qr/bbv: compile \w+ \w+ with \d+ ops, [1-9]\d* inline, 1 exits, \d+ bytes: \d+:IVB \d+:IVB/,
         "a version for integers, with the exit of unstack only");
}

# a signal is dispatched in a loop of specialized ops only
SKIP: {
    skip "no alarm", 2 unless $Config{d_alarm};
    my $prog = <<'EOS';
my $done = 0; my $i = 0;
$SIG{ALRM} = sub { $done = 1 };
alarm 1;
while ($done < 1) { $i++ }
print $i > 0 ? "ok\n" : "not ok\n";
EOS
    is(run_prog('-jb', $prog), "ok\n", "a signal in a loop of inline ops");
    # $i may be 0 when the signal ends the loop
    $prog =~ s/\{ \$i\+\+ \}/{ \$i = \$i + 1; \$i = 0 if \$i > 1000 }/;
    $prog =~ s/\$i > 0/\$done == 1/;
    is(run_prog('-jb', $prog), "ok\n", "a signal in a loop with a branch");
}

# with taint checks no op is specialized
like(run_prog('-T -jb', <<'EOS'), qr/^4950 1 0$/, "-T: only call-threaded");
my ($i, $s) = (0, 0);
while ($i < 100) { $s += $i; $i++ }
my $st = jit::bbv::stats();
print "$s ", ($st->{versions} ? 1 : 0), " $st->{inline}\n";
EOS

# the native ops of types::infer are called
like(run_prog('-jb', <<'EOS', PERL_JIT_INFER => 3), qr/^4950 100$/, "with types::infer");
my ($i, $s) = (0, 0);
while ($i < 100) { $s += $i; $i++ }
print "$s $i\n";
EOS

# not enough memory for the code: the rest is interpreted
like(run_prog('-jb', <<'EOS', PERL_JIT_MEM => 1), qr/^ok \d+$/, "PERL_JIT_MEM=1 is full");
my $s = 0;
for my $k (1 .. 3000) {
    my $f = eval "sub { my \$i = 0; my \$t = $k; while (\$i < 3) { \$i++; \$t = \$t + \$i } \$t }";
    push @main::keep, $f;
    $s += $f->();
}
print $s == 3000 * 3001 / 2 + 6 * 3000 ? "ok" : "not ok $s", " ", jit::bbv::stats()->{used}, "\n";
EOS

SKIP: {
    skip "no threads", 1 unless $Config{useithreads};
    like(run_prog('-jb', <<'EOS'), qr/^(?:499500 ){4}$/, "threads share the code");
use threads;
sub work { my ($i, $s) = (0, 0); while ($i < 1000) { $s += $i; $i++ } $s }
work();
print join(" ", map { $_->join } map { threads->create(\&work) } 1 .. 4), " \n";
EOS
}

done_testing;

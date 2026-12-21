#! /usr/bin/env perl
# B::CC -ftype-infer: the flow analysis of the lexical types must not change
# the behaviour, also with captured, aliased, tied and redone lexicals.
use strict;
BEGIN {
  if ($ENV{PERL_CORE}) {
    @INC = ('t', '../../lib');
  } else {
    unshift @INC, 't';
  }
  require TestBC;
}
use Test::More;
if ($] < 5.010) {
  plan skip_all => "-ftype-infer tests need state";
}
plan tests => 5;
my $base = "ccode_infer";

my $loops = <<'EOF';
use strict;
my $g = 0;
my $cap = 10;
my $inc = sub { $cap = $cap + 1; $cap };
our @log;
sub note { push @log, join(",", @_); scalar @log }
sub fib { my $n = shift; return $n if $n < 2; my $a = 0; my $b = 1; my $i = 2;
  while ($i <= $n) { my $t = $a + $b; $a = $b; $b = $t; $i++; } $b }
sub rfib { my $n = shift; my $r = 0; $r = $n < 2 ? $n : rfib($n - 1) + rfib($n - 2); $r }
sub calls { my $s = 0; for (my $i = 0; $i < 4; $i++) { note($i); $s += $i; note("s", $s) if $i % 2; } $s }
sub nestloop { my $c = 0; my $i = 0;
  while ($i < 5) { my $j = 0; $i++; next if $i == 2;
    while (1) { $j++; last if $j > $i; $c += $j * 0.5; } }
  "$c $i" }
sub tern { my $c = shift; my $x = 0; $x = $c ? 1 : 2.5; my $y = 0; $y = $x; $y = $y - 1; my $z = 3; $z = -$y; "$x $y $z" }
sub chain { my $p = 0; my $q = 0; $p = $q = 7; $q = $q * 2; my $r = 1; ($r = 5) =~ s/5/six/; "$p $q $r" }
sub post { my $i = 3; my $o = 0; $o = $i++; my $d = 9; $d--; --$d; my @a = (10, 20, 30, 40, 50); my $k = 0; my $e = $a[$k++] + $a[$k]; "$i $o $d $k $e" }
sub late { note("before"); my $w = 0; if (@log) { $w = $w + 2 } else { $w = $w + 3 } my $v = 1; $v = $v * $w; note("mid", $v); $v = $v + 0.5; "$w $v" }
sub tryit { my $n = 0; my $m = 5; eval { $n = $n + 1; $m++; note("in eval"); die "x\n" if $n; $n = $n + 10; }; $n = $n + 100; $m = $m + $n; "$n $m" }
sub st { use feature 'state'; state $cnt = 0; $cnt = $cnt + 1; my $l = 0; $l = $l + $cnt; $l }
sub strinc { my $s = "az"; $s++; my $u; $u++; my $b = 1; $b = $b + 1; "$s $u $b" }
sub ints { my $i = 17; my $m = $i % 5; my $sh = 1; $sh = 1 << $m; my @a = (1..9); my $e = $a[$m]; my $f = sprintf("%d|%s", $i, $m); my $eq = $m == 2 ? "two" : "not"; "$m $sh $e $f $eq" }
sub untilloop { my $n = 10; my $steps = 0; until ($n <= 1) { $n = $n % 2 ? $n * 3 + 1 : $n / 2; $steps++; } do { $steps++ } while ($steps < 8); "$n $steps" }
sub copyback { my $a = 1.5; my $b = 0; $b = $a; $a = $a * 2; my $c = 0; $c = $b + $a; note($c); $c = $c + 1; $c }
sub modifier { my $x = 0; $x = $x + $_ for 1 .. 4; my $y = 1; $y = $y * 2 while $y < 50; "$x $y" }
sub byval { my $v = 4; $v = $v + 1; my $r = note($v); $v = $v + $r; $v }
$g = $g + 1 while $g < 3;
$inc->(); $inc->();
print "$g $cap ", fib(20), " ", rfib(10), " ", calls(), " ", nestloop(), "\n";
print tern(1), " ", tern(0), " ", chain(), " ", post(), " ", late(), "\n";
print tryit(), " ", st(), " ", st(), " ", strinc(), " ", ints(), "\n";
print untilloop(), " ", copyback(), " ", modifier(), " ", byval(), "\n";
print join(";", @log), "\n";
EOF
my $loops_out = <<'EOF';
3 12 6765 55 6 16 5
1 0 0 2.5 1.5 -1.5 7 14 six 4 3 7 1 30 2 2.5
101 107 1 2 ba 1 2 2 4 3 17|2 two
1 8 5.5 10 64 16
0;1;s,1;2;3;s,6;before;mid,2;in eval;4.5;5
EOF

my $captures = <<'EOF';
use strict; use warnings;
my $shared = 0;                              # captured by a named sub
sub bump { $shared = "s$shared" }
$shared = $shared + 1; bump();
my $clo = 0;                                 # captured by a closure
my $f = sub { $clo = "c$clo" };
$clo = $clo + 2; $f->();
my $fv = 0; $fv = $fv + 3;                   # captured by a format
format STDOUT =
fmt @<<<
$fv
.
my $endv = 0; $endv = $endv + 4;             # captured by an END block
END { print "end $endv\n" }
my $free = 0; $free = $free + 5;             # not captured
print "$shared $clo $free\n";
sub maps { my $n = 0; my @a = map { $n = $n + $_; $n } 1 .. 4; my $i = 0; my @b = grep { $i++ < 2 } 5 .. 9; my $j = 0; $j = $j + 1 for @b; "@a|@b|$n $i $j" }
sub rx { my $m = 0; $m = $m + 1 while "abcabc" =~ /b/g; my $s = 0; (my $str = "a1b22") =~ s/(\d+)/$s = $s + $1; "<$1>"/ge; "$m $s $str" }
sub labels { my $c = 0; my $o = 0; OUTER: while ($o < 5) { $o++; my $i = 0; while ($i < 5) { $i++; next OUTER if $i > $o; last OUTER if $o == 4; $c += $i; } } my $r = 0; my $once = 0; for my $x (1 .. 3) { $r = $r + $x; if ($x == 2 and !$once) { $once = 1; redo } } "$c $o $r" }
sub warnh { my $w = 0; local $SIG{__WARN__} = sub { $w = $w + 1 }; warn "a\n"; warn "b\n"; $w = $w * 2; $w }
sub listas { my ($a, $b) = (1, 2); $a = $a + $b; my $c = 0; ($c, $b) = ($b, $a); $c = $c + 0.5; "$a $b $c" }
sub wh { my @d = (3, 4, 5); my $count = 0; my $sum = 0; while (defined(my $e = shift @d)) { $count++; $sum += $e } my $avg = 0; $avg = $sum / $count; "$count $sum $avg" }
sub early { my $n = shift; my $acc = 1; return $acc if $n < 1; $acc = $acc * $n; my $z = 0; $z = $acc - 1; return "$acc $z" }
sub neg { my $z = 0; $z = $z - 1.5; my $a = abs($z); my $i = int($a * 3); my $q = 2 ** 3; my $h = 0; $h = hex("ff") + $i; "$z $a $i $q $h" . ($z < 0 ? " neg" : "") }
print maps(), " ", rx(), " ", labels(), " ", warnh(), "\n";
print listas(), " ", wh(), " ", early(0), " ", early(3), " ", neg(), "\n";
EOF
my $captures_out = <<'EOF';
s1 c2 5
1 3 6 10|5 6|10 5 2 2 23 a<1>b<22> 10 4 8 4
3 3 2.5 3 12 4 1 3 2 -1.5 1.5 4 8 259 neg
end 4
EOF

my $signatures = <<'EOF';
use v5.36; no warnings;
sub sig($x, $y = 2, @r) { my $n = 0; $n = $n + $x * $y; $x = $x + 1; $y++; my $c = 0; $c = $c + @r; "$n $x $y $c" }
sub lexsub { my $z = 0; my sub add1 { $z = $z + 1 } add1(); add1(); $z = $z * 2; $z }
sub ch { my $a = 1; my $b = 2; my $c = 3; my $r = 0; $r = $r + 1 if $a < $b <= $c; $r = $r + 10 if $a == $b != $c; $r }
sub dfl { my $u; my $d = 0; $d = ($u // 5) + 1; my $e = 0; $e ||= 7; $e = $e * 2; my $f = 1; $f //= 9; $f = $f + 1; "$d $e $f" }
say sig(3), " ", sig(3, 4, 5, 6), " ", lexsub(), " ", ch(), " ", dfl();
EOF
my $signatures_out = "6 4 3 0 12 4 5 2 4 1 6 14 2\n";
# my $x; is typed without its undef only if it is assigned before any read
my $decls = <<'EOF';
sub f { my ($dx, $dy); my $e; $dx = 1.5 * 2; $e = $dx + 1; $dy = $e; $dy }
sub g { my $r; $r = $r + 1 if @_; $r = 2.5; $r }
sub h { my $u; my $d = defined $u ? 1 : 0; $u = 1.5; $u + $d }
sub w { my $w; for (1 .. 2) { $w = 1.5 } $w }
sub z { my $z; { $z = 2.5 } $z }
sub loop { my $s = 0; for my $i (1 .. 3) { my ($t, $u); $t = $i * 0.5; $u = $t + $s; $s = $u } $s }
print f(), " ", g(1), " ", h(), " ", w(), " ", z(), " ", loop(), "\n";
EOF
my $decls_out = "4 2.5 1.5 1.5 2.5 3\n";
chomp( $loops_out, $captures_out, $signatures_out, $decls_out );    # as ctest does

ctest(1, '^'.quotemeta($loops_out).'$', "CC,-O1,-ftype-infer", $base, $loops,
      "typed loops, calls and copy-back");
ctest(2, '^'.quotemeta($captures_out).'$', "CC,-O1,-ftype-infer", $base, $captures,
      "captured and aliased lexicals stay untyped");
SKIP: {
  skip "signatures and chained comparisons need 5.36", 1 if $] < 5.036;
  ctest(3, '^'.quotemeta($signatures_out).'$', "CC,-O2,-ftype-infer", $base, $signatures,
        "signatures, lexical subs, chained comparisons");
}
ctest(4, '^'.quotemeta($decls_out).'$', "CC,-O2", $base, $decls,
      "declarations assigned before a read");

# Native arrays of numbers, and the arrays which may not be native: passed
# as sub argument, with $#len, with a variable index, captured by a closure
# which stores a string, and with a reference to an element.
my $natives = <<'EOF';
my (@n, @i, @arg, @len, @var, @clo, @ref);
BEGIN { @n = (0, 1.5, 2.5); @i = (1, 2, 3); @arg = (1.5, 2); @len = (1.5, 2); @var = (1.5, 2); @clo = (1.5, 2); @ref = (1.5, 2) }
sub inc { $_[0] = "str" }
sub num { my $x = 2.0; $n[1] = - $x / 4; $n[2] -= $x * $n[0]; $n[0] += 0.25; $n[1] + $n[2] + $n[0] }
sub int3 { $i[0] = $i[1] + $i[2]; $i[2] -= 1; $i[0] * $i[2] }
sub last_store { $n[2] = $n[1] * 2 }
inc($arg[0]);
my $k = 1; my $l = $#len;
my $c = sub { $clo[0] = "c" }; $c->();
my $r = \$ref[1]; $$r = "r";
print num(), " ", int3(), " ", last_store(), " $n[0] $n[1] $n[2] $i[0] $i[1] $i[2] ",
  "$arg[0] $l $var[$k] $clo[0] $ref[1]\n";
EOF
ctest(5, '^'.quotemeta("2.25 10 -1 0.25 -0.5 -1 5 2 2 str 1 2 c r").'$', "CC,-O2", $base,
      $natives, "native arrays");

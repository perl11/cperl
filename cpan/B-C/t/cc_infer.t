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
plan tests => 19;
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

# Native arrays of numbers, also with $#len and with a variable index, and
# the arrays which may not be native: passed as sub argument, captured by a
# closure which stores a string, and with a reference to an element.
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

# The types of the arguments and return values of the closed subs, which are
# only called by their name. Not with an argument modified by its alias, a
# list as argument, a reference to the sub, its name as string or method, or
# its glob.
my $ipo = <<'EOF';
use strict;
our ($g, $cb, @log);
sub idx { my $dt = $_[0]; my $x = 0; $x = $dt * 2; $x }
sub lst { my ($a, $b) = @_; my $s = 0; $s = $a + $b; $s }
sub opt { my ($a, $b) = @_; defined $b ? $a + $b : $a }
sub shf { my $n = shift; my $m = shift; $n - $m }
sub rec { my $n = shift; return $n if $n < 2; rec($n - 1) + rec($n - 2) }
sub half { $_[0] / 2 }
sub strnum { $_[0] ? 1.5 : "x" }
sub dbl { my $n = $_[0]; $n * 2 }
sub inc { $_[0]++ }
sub setstr { $_[0] = "s" }
sub viafor { $_ = "f$_" for @_; 1 }
sub viamap { my @r = map { $_ .= "m" } $_[0]; scalar @r }
sub rd { my $v = $_[0]; $v + 1 }
sub tail { half($_[0] * 4) }
sub early { my $n = $_[0]; return "neg" if $n < 0; for my $i (1 .. 2) { $n = $n + $i } $n }
sub cond { my $a = shift; my $b = shift if @_; defined $b ? "$a,$b" : "$a" }
sub refd { my $n = $_[0]; $n + 1 }
sub held { my $n = $_[0]; $n . "h" }
BEGIN { $cb = \&held }
sub byname { $a <=> $b }
sub meth { my $n = $_[1]; $n * 3 }
sub Other::meth { my $n = $_[1]; $n . "o" }
sub viaglob { *idx2{CODE}->("5") }
sub idx2 { my $n = $_[0]; $n + 1 }
sub count { my $n = @_; my $f = $_[0]; $f = $f + $n; $f }
sub lists { my @a = (1.5, 2); my $r = lst(@a); my $o = opt(@a[0, 0]); "$r $o" }
my $e = idx(0.01); $e = $e + 1;
my $s = lst(1.5, 2); $s = $s * 2;
my $o1 = opt(1); my $o2 = opt(1, 2.5); $o1 = $o1 + $o2;
my $d = shf(5, 1.5); $d = $d + 1;
my $f = rec(12); $f = $f + 0.5;
my $h = half(3); $h = $h + 1;
my $r = strnum(1); $r = $r . "z"; my $r0 = strnum(0); $r0 = $r0 . "z";
my $x = 1; inc($x); $x = $x + 1;
my $y = 2; setstr($y); $y = $y . "t";
my $z = 3; viafor($z); my $w = 4; viamap($w);
my $q = 2; $q = $q * 2; my $p = rd($q); $q = $q + $p;
my $t = tail(1.5); $t = $t + 1;
my $c = sub { dbl($_[0]) + 1 };
my $rf = \&refd;
{ no warnings; print dbl("3abc"), " "; }
print "$e $s $o1 $d $f $h $r $r0 $x $y $z $w $q $p $t ", early(-1), " ", early(1.5), " ",
  cond(1), " ", cond(1, 2), " ", $c->(2.5), " ", $rf->(1), " ", refd("7"), " ", $cb->(1), " ",
  held(2.5), " ", join(",", sort byname 3, 1, 2), " ", Other->meth(2), " ", meth(0, 1.5), " ",
  idx2(1), " ", viaglob(), " ", count(1.5, 2, 3), " ", lists(), "\n";
EOF
ctest(6, '^'.quotemeta("6 1.02 7 4.5 4.5 144.5 2.5 1.5z xz 3 st f3 4m 9 5 4 neg 4.5 1 1,2 6 2 8 1h 2.5h 1,2,3 2o 4.5 2 6 4.5 3.5 3").'$', "CC,-O2", $base,
      $ipo, "types of arguments and return values");

# The closed subs which only compute numbers are C functions, called
# directly: with native arrays, nested, with the line of an error. Not a
# call with any other argument.
my $direct = <<'EOF';
use strict;
my (@v, @c);
BEGIN { @v = (1.5, 2.5, 4); @c = (1, 2) }
sub hyp { my ($a, $b) = @_; my $s; $s = $a * $a + $b * $b; sqrt($s) }
sub scale { my $f = shift; $v[0] *= $f; $v[1] = $v[1] * $f; $v[2] -= $f / 2; $v[0] + $v[1] }
sub mean { my $n = $_[0] + $_[1]; my ($unused, $h); $h = $n / 2; return $h }
sub both { my $p = $_[0]; my $x = hyp($p, 4.0); my $y = mean($x, $p); $x - $y }
sub neg { my $d = $_[0] * 1.0; my $m = - $d; $m / 4 }
sub cnt { $c[0] = $c[0] + $_[0]; $c[1] += 1; $c[0] * $c[1] }
sub root { my $r = $_[0] - 10.5; my $q; $q = sqrt($r); $q + 0.0 }
sub ints { my $i = 3; my $j = $i + $_[0]; $j * 2 }
sub branch { my $x = $_[0] * 2.5; $x = $x + 1 if $x > 3; $x }
sub setarg { $_[0] = "s$_[0]" }
sub pass { setarg($_[0]); 1 }
my $al = 1; $al = $al + 1; pass($al); $al = $al . "!";
my $t = 3.0; $t = $t * 1.0;
scale(2.0);
my $h = hyp($t, 4.0); $h = $h + 0.5;
my @l = (mean(1.5, $t), mean($t - 1, $t * 2 + 1));
my $k = "7"; my $far = mean(abs($t), 2.5); my $str = mean($k + 0, 1.0);
print "$h @l $far $str ", both(3.0), " ", neg(2.0), " ", cnt(1.5), " ", cnt(2.5), " ",
  ints(1.5), " ", branch(0.5), " ", branch(2.0), " $v[0] $v[1] $v[2] $c[0] $c[1] ",
  eval { root(11.5) }, " ", (eval { root(1.5); 1 } ? "ok" : $@ =~ /^(Can.t take sqrt of -9) at .* line 10\.$/ ? $1 : $@), " $al\n";
EOF
ctest(7, '^'.quotemeta("5.5 2.25 4.5 2.75 4 1 -0.5 7.5 20 9 1.25 6 3 5 3 5 4 1 Can't take sqrt of -9 s2!").'$', "CC,-O2", $base,
      $direct, "direct C calls of closed subs");

# Direct subs with branches, loops and integers, with the errors of perl.
# Not with a do while, a label, a redo, a call of itself, a string, or a
# logical op whose value is assigned to later. $_ is an integer at the begin
# of the body of a loop or map over a range of numbers: not after a call
# or an assignment, with a redo, or with a range of strings.
my $control = <<'EOF';
use strict;
our $done;
sub w1 { my $n = $_[0]; my $s = 0.5; my $i = 0; while ($i < $n) { $s += $i * 0.5; $i++; } $s }
sub f1 { my $n = $_[0]; my $s = 0.5; for (my $i = 0; $i < $n; $i++) { next if $i == 3; last if $s > 100.0; $s += $i * 0.5; } $s }
sub e1 { my $n = $_[0]; my $s = 0.5; for my $i (1 .. $n) { $s += $i * 0.5 } $s }
sub c1 { my $x = $_[0]; my $y = $_[1]; if ($x < $y) { return $y - $x } elsif ($x == $y) { return 0.0 } else { $x -= $y } $x * 2 }
sub c2 { my $x = $_[0]; $x < 0.0 ? -$x : $x }
sub u1 { my $x = $_[0]; my $s = 1.5; until ($x <= 0) { $s *= 2; $x-- } unless ($s > 5) { $s = 5.5 } $s }
sub i1 { use integer; my $a = $_[0] * 7 + $_[1]; my $b = $a / 3 - $a % 5; -$b * 2 }
sub m1 { my $a = $_[0]; my $b = $_[1]; my $m = $a % $b; my $p = $a ** 2; $m + $p }
sub l1 { my $a = $_[0]; my $b = $_[1]; my $r = ($a > 0.0 && $b > 0.0) ? $a * $b : 0.0; my $t = $a || $b; $r + $t }
sub g1 { my $n = $_[0]; my $c = 0; my $i = 0; while (1) { $i++; next if $i % 2; last if $i > $n; $c += $i; } $c }
sub n1 { my $n = $_[0]; my $m = $_[1]; my $s = 0.0; for my $i (1 .. $n) { for my $j ($i .. $m) { next if $j == 2; $s += $i * $j * 0.5 } } $s }
sub d1 { my $a = $_[0]; my $b = $_[1]; my $q = $a / $b; $q }
sub p1 { my $x = $_[0]; my $y = $x; $y++; my $z = $y--; $z + $y * 0.5 }
sub ov { use integer; my $big = $_[0] * $_[0] * $_[0]; $big + $_[0] ** 3 }
sub cmp3 { my $a = $_[0]; my $b = $_[1]; ($a <=> $b) * 2 }
sub rng { my $a = $_[0]; my $b = $_[1]; my $s = 0; for my $i ($a .. $b) { $s += $i } $s }
sub dw { my $n = $_[0]; my $s = 0.5; do { $s += $n; $n-- } while ($n > 0); $s }
sub lb { my $n = $_[0]; my $s = 0.5; O: for my $i (1 .. $n) { for my $j (1 .. $n) { next O if $j > $i; $s += $j } } $s }
sub rd { my $n = $_[0]; my $s = 0.5; my $once = 0; for my $i (1 .. $n) { $s += $i; if ($i == 2 and !$once) { $once = 1; redo } } $s }
sub fact { my $n = $_[0]; $n < 2 ? 1 : $n * fact($n - 1) }
sub strs { my $n = $_[0]; my $s = $n . "0"; $s + 0.5 }
sub alias { my ($c, $x, $y) = @_; ($c ? $x : $y) + ($x = 3.5) }
sub nancmp { my ($a, $b) = @_; my $c = $a <=> $b; defined $c ? $c + 0.5 : -9.5 }
sub tri { use integer; my $s = $_[0] + $_[1]; ($s ** 2 + $s) / 2 }
sub twice { $_[0] * 2 }
sub half { $_[0] / 2 }
sub len { $_[0] . "" }
sub bump { $_ = 2.5 }
sub rows { my $n = $_[0]; my @r = map { my ($i, $t) = ($_, 0); $t += tri($i, $_) for 0 .. 2; $t } 0 .. $n; "@r" }
sub first { my $n = $_[0]; my @r = grep { my $k = $_; tri($k, 1) % 2 } 1 .. $n; "@r" }
sub clob { my $t = 0; for (1 .. 2) { bump(); $t += twice($_) } $t }
sub assigned { my $t = 0; for (1 .. 2) { $_ = $_ * 1.5; $t += half($_) } $t }
sub redone { my $t = 0; for (1 .. 2) { my $x = $_; if (!$done) { $done = 1; $_ = "7.5"; redo } $t += twice($x) } $t }
sub strrange { my $t = ""; for ('a' .. 'c') { $t .= len($_) } $t }
sub arr { my @a = (1.5, "2x", 3); my $t = ""; for (@a) { $t .= len($_) } $t }
sub numrange { my $t = 0; my $from = 1.5; for ($from .. 3.5) { $t += twice($_) } $t }
sub err { $@ =~ /^(.*) at .* line (\d+)\.$/ ? "$1 $2" : $@ }
print join(" ", w1(5), f1(9), e1(4), c1(1.5, 2.0), c1(2.0, 2.0), c1(5.5, 2.0), c2(-1.5), c2(2.5), u1(3), u1(0)), "\n";
print join(" ", i1(5, 3), i1(-7, 2), m1(7, 3), m1(-7, 3), m1(7, -3), l1(1.5, 2.0), l1(0.0, 2.5), l1(-1.5, 2.0), g1(9), n1(3, 4), d1(1.0, 4.0), p1(3)), "\n";
print join(" ", ov(3000000), ov(-5), cmp3(1, 2), cmp3(2, 2), cmp3(3, 2), rng(1, 4), rng(-2, 2), rng(3, 1)), "\n";
print join(" ", dw(3), lb(3), rd(3), fact(5), strs(2), alias(1, 1.5, 2.5), alias(0, 1.5, 2.5), nancmp(1.5, 2.5), nancmp(9**9**9 - 9**9**9, 1.5)), "\n";
print join(" ", rows(2), first(6), clob(), assigned(), redone(), strrange(), arr(), numrange()), "\n";
sub idiv { use integer; my $a = $_[0]; my $q = $a / $_[1]; $q + $a % $_[1] }
print join(", ", idiv(7, 2), (eval { idiv(1, 0) } // err()), (eval { m1(1, 0) } // err()), (eval { i1(1, 0); "ok" } // err())), "\n";
EOF
my $control_out = <<'EOF';
5.5 17 5.5 0.5 0 7 1.5 2.5 12 5.5
-18 26 50 51 47 4.5 2.5 -1.5 20 21.5 0.25 5.5
8553255926290448383 -250 -2 0 2 10 0 0
6.5 10.5 8.5 120 20.5 7 6 -0.5 -9.5
4 10 19 1 4 5 10 2.25 19 abc 1.52x3 12
4, Illegal division by zero 45, Illegal modulus zero 10, ok
EOF
chomp $control_out;
ctest(8, '^'.quotemeta($control_out).'$', "CC,-O2", $base,
      $control, "direct subs with branches, loops and integers");

# Recursive direct subs, also two which call each other. Not with a call as
# argument of a call, which is a list, or with a string as return value,
# and then not its callers.
my $recursive = <<'EOF';
sub rfib { my $n = shift; my $r = 0; $r = $n < 2 ? $n : rfib($n - 1) + rfib($n - 2); $r }
sub fact { my $n = $_[0]; return 1 if $n <= 1; return $n * fact($n - 1) }
sub even { my $n = $_[0]; return 1 if $n == 0; return odd($n - 1) }
sub odd { my $n = $_[0]; return 0 if $n == 0; return even($n - 1) }
sub gcd { use integer; my $a = $_[0]; my $b = $_[1]; return $a if $b == 0; return gcd($b, $a % $b) }
sub ack { my ($m, $n) = @_; return $n + 1 if $m == 0; return ack($m - 1, 1) if $n == 0; return ack($m - 1, ack($m, $n - 1)) }
sub bad { my $n = $_[0]; return "s" if $n == 0; return bad($n - 1) }
sub callsbad { my $n = $_[0]; my $x = 0; $x = $n + 1; bad(1); return $x }
sub isq { use integer; my $n = $_[0]; return 0 if $n < 0; return $n / ($n - 3) + isq($n - 1) }
print join(" ", rfib(20), fact(10), even(10), odd(7), gcd(48, 18), ack(2, 3), bad(2), callsbad(2)), " ",
  (eval { isq(5) } // ($@ =~ /^(.*) at .* line (\d+)\.$/ ? "$1 $2" : $@)), "\n";
EOF
ctest(9, '^'.quotemeta("6765 3628800 1 1 6 9 s 3 Illegal division by zero 9").'$', "CC,-O2", $base,
      $recursive, "recursive direct subs");

# A sub called with integers, numbers and strings has a variant for each
# combination of IV and NV arguments. A call with a string uses none.
my $variants = <<'EOF';
use strict;
sub sq { my $x = $_[0]; $x * $x }
sub half { my $x = $_[0]; $x / 2 }
sub imod { use integer; my $a = $_[0]; my $b = $_[1]; $a % $b + $a / $b }
sub pick { my $c = $_[0]; my $v = $_[1]; return $v if $c > 0; return $v + 1 }
sub twice { my $x = $_[0]; sq($x) + sq($x) }
sub fib { my $n = $_[0]; return $n if $n < 2; return fib($n - 1) + fib($n - 2) }
sub big { use integer; my $n = $_[0]; $n * 3 + 1 }
my $s = "7";
my $i = 3; my $f = 1.5;
my $a = sq($i); my $b = sq($f); my $c = sq($s); my $d = sq("abc" x 0);
my $e = half(9); my $g = half("12");
my $h = imod(17, 5); my $k = imod($s, 2);
my $p = pick(1, 2); my $q = pick(0, 2.5); my $r = pick(1, "str");
my $t = twice(3); my $u = twice(1.5);
print "$a $b $c $d $e $g $h $k $p $q $r $t $u ", fib(15), " ", fib("10"), " ",
  big(3074457345618258602), " ", big(2.5), "\n";
EOF
ctest(10, '^'.quotemeta("9 2.25 49 0 4.5 6 5 4 2 3.5 str 18 4.5 610 55 9223372036854775807 7").'$', "CC,-O2", $base,
      $variants, "variants of a direct sub for its argument types");

# Native arrays which are filled at run-time, by push and list assignments,
# with any index, $#array and their size. An element outside of the array
# is undef, as the ones between after a store beyond its end.
my $dynamic = <<'EOF';
use strict; no warnings;
my (@xs, @ys, @cnt, @fix, @h, @p, @q); my $n = 5; my $i = 1;
BEGIN { @fix = (1.5, 2.5, 3.5) }
my @zs = (1.5, 2, $n);
@ys = (0) x $n;
push @xs, 1.5, $n;
$xs[$i] = $ys[$i] + 1; $xs[$i + 1] += 2; $xs[$i]++; $xs[2] = 3;
my $l = $#xs; my $c = @xs;
my $s = 0;
for my $j (0 .. $#xs) { $s += $xs[$j] }
$s += $zs[$_] for 0 .. $#zs;
$cnt[$_ % 3]++ for 1 .. 10;
my $u = $xs[10]; my $neg = $xs[-1];
my $f = 0; $f += $fix[$_] for 0 .. 2; $f += $fix[$i] + $fix[7];
print "$l $c $s ", (defined $u ? "d" : "u"), " $neg ", scalar(@zs), " $cnt[0] $cnt[1] $cnt[2] $f $ys[4] $xs[1]",
  ($i < @xs ? " lt" : ""), "\n";
$i = 4; $h[$i] = 1.5;                       # with the undefined elements 0 .. 3
my $d = join ",", map { defined $h[$_] ? $h[$_] : "u" } 0 .. $#h;
$s = 0; $s += $h[$_] for 0 .. $#h;
$h[1] += 2; $h[2]++;
my $x = $h[0]; my $y = $h[9]; my $z = $h[-1];
push @p, 1, 2; push @p, 3.5;
my $e = join ",", map { defined $p[$_] ? $p[$_] : "u" } 0 .. 4;
@q = (7) x 3; $q[$_] += $_ for 0 .. $#q;
my $pushed = push @q, 1;
sub tot { my $t = 0; for my $j (0 .. $#p) { $t += $p[$j] } $t }
sub get { my $k = $_[0]; $p[$k] * 2 }
print "$d|$s|", (defined $x ? "d" : "u"), (defined $y ? "d" : "u"), "|$z|$h[1] $h[2]|$e|$q[0] $q[2] $q[3]|$pushed|",
  tot(), "|", get(1), " ", get(7), "|$#h $#p $#q ", scalar(@h), "|",
  (eval { $h[-9] = 1; 1 } ? "ok" : $@ =~ /^(.*) at .* line (\d+)\.$/ ? "$1 $2" : $@), "\n";
EOF
my $dynamic_out = <<'EOF';
2 3 15 u 3 3 3 4 3 10 0 2 lt
u,u,u,u,1.5|1.5|uu|1.5|2 1|1,2,3.5,u,u|7 9 1|4|6.5|4 0|4 2 3 5|Modification of non-creatable array value attempted, subscript -9 30
EOF
chomp $dynamic_out;
ctest(11, '^'.quotemeta($dynamic_out).'$', "CC,-O2", $base,
      $dynamic, "native arrays filled at run-time");

# An index is only proven to be in its array with a loop variable which no
# other code modifies, and an array which is not made shorter. No native
# arrays: with a string, an element modified by its alias, filled by a sub
# argument, as lexical of a sub or of a block which is run twice.
my $unproven = <<'EOF';
use strict; no warnings;
my (@a, @s, @m, @sh, @arg, @both, @ys, @ints);
our $out = "";
sub inc { $_[0]++ }
sub rd { my $v = $_[0]; $v * 2 }
sub fill { push @m, $_[0]; scalar @m }
sub loc { my @l; push @l, $_[0]; push @l, 2; $l[0] + $#l }
push @a, 1.5, 2.5, 3.5;
for my $i (0 .. $#a) { my $f = sub { $i = 7 }; $f->() if $i == 1; $out .= defined $a[$i] ? "d" : "u" }
push @sh, 1, 2, 3;
for my $i (0 .. $#sh) { @sh = (9) if $i == 0; $out .= defined $sh[$i] ? "d" : "u" }
push @s, 1.5; push @s, "x"; $out .= " $s[1]" . ($s[0] + 1);
push @arg, 1, 2; my $k = 1; inc($arg[$k]); inc($arg[5]); $out .= " $arg[1]," . scalar(@arg);
fill(1.5); fill(2); $out .= " " . ($m[1] + $#m) . " " . loc(4) . " " . loc(5) . " ";
for my $r (1 .. 2) { my @t; push @t, $r; my @u = ($r, $r); $out .= scalar(@t) . scalar(@u) }
push @both, 1.5, 2.5; push @ys, 4;
my $t = 0;
for my $i (0 .. $#both) { $t += rd($both[$i]) + $both[$i] * $ys[$i] }
push @ints, 3, 4, 5;
my ($n, $last, $neg) = (scalar(@ints), $#ints, $ints[-1]);
my $sum = 0; $sum += $ints[$_] for 0 .. $#ints;
my $j = 0; while ($j < @ints) { $ints[$j] = $ints[$j] * 2; $j++ }
print "$out $t $n $last $neg $sum $ints[0] $ints[2] ", (defined $ints[3] ? "d" : "u"), "\n";
EOF
ctest(12, '^'.quotemeta("dudduu x2.5 3,6 3 5 6 1212 14 3 2 5 12 6 10 u").'$', "CC,-O2", $base,
      $unproven, "checked indices, and arrays which are not native");

# for my $i ($from .. $to) as C loop: with next, last, redo, labels, an
# eval, and the range errors of perl. Not with a variable which is assigned
# to or captured, or with a range of strings.
my $cloops = <<'EOF';
use strict;
our @log;
sub note { push @log, join(",", @_); scalar @log }
sub sum { my $n = shift; my $s = 0; for my $i (1 .. $n) { $s += $i } $s }
sub ctl { my $s = 0; for my $i (0 .. 9) { next if $i == 2; last if $i == 7; if ($i == 4 and !$s) { $s = 100; redo } $s += $i } $s }
sub nest { my $c = 0; for my $i (0 .. 3) { for my $j ($i + 1 .. 3) { $c += $i * 10 + $j } } $c }
sub str { my $o = ""; for my $i (1 .. 3) { $o .= "<$i>"; note($i) } $o }
sub flt { my $s = 0; for my $i (1.5 .. 3.9) { $s += $i } $s }
sub empty { my $s = 0; my $hi = 1; for my $i (5 .. $hi) { $s++ } $s }
sub ret { for my $i (1 .. 10) { return $i * 2 if $i * $i > 20 } -1 }
sub lab { my $c = 0; OUTER: for my $i (1 .. 4) { for my $j (1 .. 4) { next OUTER if $j > $i; last OUTER if $i == 4; $c += $j } } $c }
sub evl { my $s = 0; for my $i (1 .. 5) { eval { die "x\n" if $i == 3; $s += $i }; } $s }
sub mod { my $s = 0; for my $i (1 .. 3) { $i = $i * 2; $s += $i } $s }
sub strrange { my $o = ""; for my $c ('a' .. 'c') { $o .= $c } $o }
sub clos { my @f; for my $i (1 .. 3) { push @f, sub { $i } } join ",", map { $_->() } @f }
sub big { my $s = 0; for my $i (9223372036854775805 .. 9223372036854775807) { $s++ } $s }
sub lv { my ($a, $b) = (1, 3); my $s = 0; for my $i ($a .. $b) { my $t = $i * 0.5; $s += $t } $s }
print sum(100), " ", ctl(), " ", nest(), " ", str(), " ", flt(), " ", empty(), " ", ret(), " ", lab(), "\n";
print evl(), " ", mod(), " ", strrange(), " ", clos(), " ", big(), " ", lv(), " @log\n";
my $t = 0; for my $k (1 .. 4) { $t += $k * $k } print "$t\n";
print eval { my $x = 0; for my $i (1 .. 1e30) { $x++ } $x } // ($@ =~ /^(.*) at .* line (\d+)\.$/ ? "$1 $2" : $@), "\n";
EOF
my $cloops_out = <<'EOF';
5050 19 54 <1><2><3> 6 0 10 10
12 12 abc 1,2,3 3 3 1 2 3
30
Range iterator outside integer range 21
EOF
chomp $cloops_out;
ctest(13, '^'.quotemeta($cloops_out).'$', "CC,-O2", $base,
      $cloops, "foreach over a range as C loop");

# After a ?: the following ops are compiled once for each of its branches,
# up to the next leader of a basic block: a C loop, and a store into an
# element whose assignment operator is such a leader.
my $branches = <<'EOF';
my $x = 0; my $i = 2; my (@a, @b);
my $n = @ARGV ? $ARGV[0] + 0 : 4;
$a[$i] += ($x || 5);
$a[$i + 1] = $x ? 1 : 2.5;
push @b, 1.5, 2.5;
my $s = 0;
for my $j (0 .. $n) { $s += $j; $b[$j] += ($j || 0.5) }
print "$a[2] $a[3] $s $b[0] $b[4] ", scalar(@b), "\n";
EOF
ctest(14, '^'.quotemeta("5 2.5 10 2 4 5").'$', "CC,-O2", $base,
      $branches, "C loop and native store after a ?:");

# The lexical arrays of a sub are native with a new array for each call, of
# a recursive sub too, and for each run of the block with the declaration,
# also with an eval. Not if a closure captures it, in a sort block, as
# return value, with a string, with a conditional declaration, or in a
# closure, whose prototype has no pad values.
my $locals = <<'EOF';
use strict; no warnings;
our $out = "";
sub sieve { my $n = $_[0]; my $count = 0; my @flags = (1) x ($n + 1);
  for my $i (2 .. $n) { next unless $flags[$i]; for (my $k = $i + $i; $k <= $n; $k += $i) { $flags[$k] = 0 } $count++ }
  $count }
sub sums { my @a; my (@b, $x); push @a, $_[0], 2.5; push @b, 1; $x = 0;
  for my $i (0 .. $#a) { $x += $a[$i] * 2 } $b[3] = 7; "$x " . scalar(@b) . (defined $b[1] ? "d" : "u") . $#a }
sub rec { my $d = $_[0]; my @s; push @s, $d; my $r = $d > 0 ? rec($d - 1) : 0; $r + $s[0] + @s }
sub blocks { my $t = 0; for my $r (1 .. 3) { my @e; push @e, $r; push @e, $r * 2 if $r > 1; $t += @e + $e[-1] } $t }
sub tryit { my @v = (1.5, 2.5); my $s = 0; for my $i (0 .. 3) { eval { push @v, $i; die "x\n" if $i == 2; $s += $v[$i] }; } "$s " . scalar(@v) }
sub clo { my @c; push @c, 1.5; my $f = sub { push @c, "s"; scalar @c }; $f->() . "$c[1]" }
sub srt { my @k; push @k, 3, 1, 2; my @o = sort { $k[$a] <=> $k[$b] } 0 .. 2; "@o" }
sub ret { my @r; push @r, 1, 2; return @r }
sub strs { my @w; push @w, "a"; push @w, 2; "$w[0]$w[1]" }
sub cond { my $c = $_[0]; my @z = (4, 5) if $c; push @z, 1; scalar @z }
sub early { my @q; push @q, 9; return $q[0] + 1 if $_[0]; push @q, 2; $q[0] + $q[1] }
print join(" ", sieve(100), sieve(30), sums(1.5), rec(4), blocks(), tryit(), clo(), srt(), scalar(my @l = ret()), strs(), cond(1), cond(0), early(1), early(0)), "\n";
my $mk = sub { my $k = $_[0]; sub { my (@b, $t); push @b, $k, 1.5; $t = 0; $t += $b[$_] for 0 .. $#b; $t } };
my $f = $mk->(3); my $g = $mk->(4);
print $f->(), " ", $g->(), " ", $f->(), "\n";
EOF
ctest(15, '^'.quotemeta("25 10 8 4u1 15 16 5 6 2s 1 2 0 2 a2 3 1 10 11\n4.5 5.5 4.5").'$', "CC,-O2", $base,
      $locals, "native arrays which are local to a sub");

# Direct subs with their own native arrays: each call has its arrays, a
# declaration in a loop a new empty one.
my $dlocals = <<'EOF';
use strict; no warnings;
sub sieve { my $n = $_[0]; my $count = 0; my @flags = (1) x ($n + 1);
  for my $i (2 .. $n) { next unless $flags[$i]; for (my $k = $i + $i; $k <= $n; $k += $i) { $flags[$k] = 0 } $count++ }
  $count }
sub dot { my $n = $_[0]; my (@x, @y); my $s = 0.0;
  for my $i (0 .. $n) { push @x, $i * 0.5; push @y, $i + 1 }
  for my $i (0 .. $#x) { $s += $x[$i] * $y[$i] }
  $s }
sub rsum { my $d = $_[0]; my @s; push @s, $d, $d * 2; return $s[0] if $d < 1; return $s[1] + rsum($d - 1) + @s }
sub lits { my $a = $_[0]; my @v = ($a, 2.5, $a * 2); $v[1] += 1; $v[5] = 4; my $t = 0; for my $i (0 .. $#v) { $t += $v[$i] } $t + @v }
sub reuse { my $n = $_[0]; my $t = 0; for my $r (1 .. $n) { my @e; push @e, $r; push @e, $r * 2 if $r > 1; $t += @e + $e[0] } $t }
sub oob { my $i = $_[0]; my @a = (1.5, 2.5); $a[$i] * 2 }
sub neg { my $i = $_[0]; my @a = (1.5, 2.5); $a[$i] = 1; $a[0] }
print join(" ", sieve(100), sieve(1000), dot(4), rsum(5), lits(1.5), reuse(4), oob(1), oob(7),
  (eval { neg(-5) } // ($@ =~ /^(.*) at .* line (\d+)\.$/ ? "$1 $2" : $@))), "\n";
EOF
ctest(16, '^'.quotemeta("25 168 20 40 18 17 5 0 Modification of non-creatable array value attempted, subscript -5 13").'$', "CC,-O2", $base,
      $dlocals, "direct subs with native arrays");

# A lexical of the main program which a named sub modifies has any type
my $named = <<'EOF';
my $shared = 0;
sub bump { $shared = "7abc" }
sub g { my $v = $_[0]; $v }
$shared = $shared + 1.5;
bump();
my $r = g($shared);
print "$r\n";
EOF
ctest(17, '^7abc$', "CC,-O2", $base, $named, "lexical modified by a named sub");

# $_[$i], $_[$_] and $_[const] are inlined: with an undefined index or a
# reference as index, beyond the arguments, from the end, with strings and
# with a tied argument.
my $argelems = <<'EOF';
use strict; use warnings;
$SIG{__WARN__} = sub { my $w = $_[0]; $w =~ s/\(0x[0-9a-f]+\)/(0x)/; $w =~ s/ at .*//s; print "W: $w\n" };
sub dotp { my $s = 0; $s += $_[$_] * $_[$_ + 0] for 0 .. $#_; $s }
sub at { my $i = $_[0]; my $j = $i + 1; $_[$j] }
sub third { my $k = 3; my $x = $_[$k]; defined $x ? $x : "u" }
sub neg { $_[-1] . $_[0] }
sub idx { my $r = $_[0]; my $e = $_[$r]; $e }
sub strs { my $t = ""; $t .= $_[$_] for 1, 0; $t }
sub mul { my $n = 0; for my $i (0 .. $#_) { $n += $_[$i] * 2 } $n }
{ package T; sub TIESCALAR { bless [0] } sub FETCH { ++$_[0][0] } }
tie my $t, 'T';
my @r = (1);
print join(" ", dotp(1.5, 2, 3), at(0, "a", "b"), at(1, "a", "b"), third(1, 2), third(1, 2, 3, 4), neg("x", "y"),
  idx(0, 5), strs("p", "q"), mul(1, 2.5, "3"), dotp($t), dotp()), "\n";
print defined idx(undef, 5) ? "d" : "u", "\n";
print idx(\@r, 6) // "u", "\n";
EOF
ctest(18, '^'.quotemeta("15.25 a b u 4 yx 0 qp 13 2 0\nW: Use of uninitialized value \$r in array element\nu\nW: Use of reference \"ARRAY(0x)\" as array index\nu").'$',
      "CC,-O2", $base, $argelems, "elements of \@_");

# for (1 .. $n) over $_: the loop context of perl with a C iteration. $_ is
# seen by a called sub, modified, referenced, captured, and restored.
my $defloops = <<'EOF';
use strict; no warnings;
sub see { $_ * 2 }
sub tot { my $s = 0; $s += $_ for 1 .. $_[0]; $s }
sub nest { my $s = ""; for (1 .. 2) { my $o = $_; $s .= "$o$_" for 3 .. 4; $s .= $_ } $s }
sub refs { my @r; push @r, \$_ for 1 .. 3; join ",", map { $$_ } @r }
sub clos { my @c; for (1 .. 3) { my $v = \$_; push @c, sub { $$v } } join ",", map { $_->() } @c }
sub modi { my $s = 0; for (1 .. 3) { $_ *= 2; $s += $_ } $s }
sub ctl { my $s = ""; for (1 .. 9) { next if $_ == 2; last if $_ > 4; $s .= $_ } $s }
sub call { my $s = 0; $s += see() for 1 .. 3; $s }
sub strv { my $s = ""; for (2 .. 3) { $_ .= "x"; $s .= $_ } $s }
sub ev { my $s = 0; for (1 .. 4) { eval { die "x\n" if $_ == 2; $s += $_ } } $s }
sub empty { my $s = "e"; $s .= $_ for 5 .. $_[0]; $s }
sub num { my $n = $_[0]; my $s = 0; $s += $_ for 0.5 + $n .. $n * 2; $s }
sub ret { for (1 .. 5) { return $_ * 10 if $_ == 3 } 0 }
sub big { my $c = 0; for (9223372036854775806 .. 9223372036854775807) { $c++ } $c }
$_ = "keep";
print join(" ", tot(100), nest(), refs(), clos(), modi(), ctl(), call(), strv(), ev(), empty(4), empty(6), num(2.5), ret(), big(), $_,
  (eval { tot(1e30) } // ($@ =~ /^(.*) at /)[0])), "\n";
EOF
ctest(19, '^'.quotemeta("5050 1314123242 1,2,3 1,2,3 12 134 12 2x3x 8 e e56 12 30 2 keep Range iterator outside integer range").'$',
      "CC,-O2", $base, $defloops, "C iteration over \$_");

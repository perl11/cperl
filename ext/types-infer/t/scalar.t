#!./perl
# types::infer: the inferred scalars are compiled to the native ops, and
# nothing changes: the same values, warnings and errors as without.

use strict;
use warnings;
use Test::More;
BEGIN { require './t/common.pl' }

my $imax = ~0 >> 1;
my $imin = -$imax - 1;

# ---- int ----

same('counting loop',
     'my $n = 1000; my $s = 0;
      for (my $i = 0; $i < $n; $i++) { $s++ if $i % 3 == 0 } $s',
     typed => { '$n' => 'int', '$i' => 'int' },
     ops => [qw(int_lt int_preinc)], is => [334]);
same('range loop',
     'my $c = 0; for my $j (1 .. 100) { $c = $j if $j > $c } $c',
     typed => { '$c' => 'int', '$j' => 'int' },
     ops => [qw(int_gt int_sassign)], is => [100]);
same('arithmetic in the range of a loop',
     'my $s = 0; my $t = 0;
      for my $i (0 .. 9) { $s = $i * 2 + 1; $t = $s - $i }
      "$s $t"',
     typed => { '$s' => 'int', '$t' => 'int', '$i' => 'int' },
     ops => [qw(int_multiply int_add int_subtract)],
     is => ['19 10']);
same('use integer',
     'use integer; my $h = 0;
      for my $i (1 .. 1000) { $h = ($h * 31 + $i) % 1000003 } $h',
     typed => { '$h' => 'int', '$i' => 'int' },
     ops => [qw(int_multiply int_add int_modulo)], is => [630221]);
same('use integer wraps around',
     "use integer; my \$x = $imax; my \$y = 2; my \$z = \$x + \$y;
      my \$w = \$x * \$y; \$x += \$y; my \$d = \$z / \$y; my \$n = -\$z;
      \"\$x \$z \$w \$d \$n\"",
     typed => { '$x' => 'int', '$z' => 'int', '$w' => 'int' },
     ops => [qw(int_add int_multiply int_divide)]);
same('use integer division by zero',
     'use integer; my $x = 7; my $y = 0; my $z = $x / $y; $z',
     ops => [qw(int_divide)]);
same('use integer modulus zero',
     'use integer; my $x = 7; my $y = 0; my $z = $x % $y; $z',
     ops => [qw(int_modulo)]);
same('decrementing loop',
     'my $i = 10; my $s = 0; while ($i > 0) { $s = $i; $i--; } "$s $i"',
     typed => { '$i' => 'int', '$s' => 'int' }, ops => [qw(int_predec)],
     is => ['1 0']);
same('loop with a step',
     'my $n = 20; my $c = 0; my $k;
      for ($k = 0; $k <= $n; $k += 3) { $c = $k } "$c $k"',
     typed => { '$k' => 'int' }, is => ['18 21']);
same('loop with a step which may be negative',
     'my $n = 20; my $c = 0; my $s = $_[0] ? 3 : -3;
      for (my $k = 0; $k <= $n; $k += $s) { $c = $k; last if $k < -5 } $c',
     args => [0], typed => { '$k' => '' }, is => [-6]);
same('step loop with a declared counter',
     'my $n = 20; my $c = 0;
      for (my $k = 0; $k <= $n; $k += 3) { $c = $k } $c',
     typed => { '$k' => 'int', '$c' => 'int' }, ops => [qw(int_add)],
     is => [18]);
same('while as statement modifier',
     'my $n = 10; my $k = 0; $k += 2 while $k <= $n; my $j = 0;
      $j++ while $j < $n; "$k $j"',
     typed => { '$k' => 'int', '$j' => 'int' }, is => ['12 10']);
same('comparisons',
     'my $a = 3; my $b = 5; my @r;
      push @r, $a < $b, $a > $b, $a <= $b, $a >= $b, $a == $b, $a != $b, !$a;
      join(",", map { $_ ? 1 : 0 } @r)',
     typed => { '$a' => 'int', '$b' => 'int' },
     ops => [qw(int_lt int_gt int_le int_ge int_eq int_ne int_not)],
     is => ['1,0,1,0,0,1,0']);
same('the boolean of a comparison is not an int',
     'my $a = 3; my $t = $a < 5; my $f = $a > 5; "[$t][$f]" . ($t + 1) . ($f + 1)',
     typed => { '$t' => '', '$f' => '' }, is => ['[1][]21']);
same('negate and abs',
     'my $a = 17; my $n = -$a; my $b = abs($n); my $z = 0; my $m = -$z;
      "$n $b $m"',
     typed => { '$n' => 'int', '$b' => 'int' },
     ops => [qw(int_negate int_abs)], is => ['-17 17 0']);
same('post increment',
     'my $s = 0; my $o = 0; for my $i (1 .. 3) { $o = $i } my $j = 0;
      while ($j < 5) { $s = $j++ } "$s $o $j"',
     typed => { '$j' => 'int', '$s' => 'int' }, ops => [qw(int_postinc)],
     is => ['4 3 5']);
same('length and index',
     'my $s = "hello world"; my $l = length($s); my $i = index($s, "o");
      my $c = $s cmp "help"; my $n = 0; $n = $l - 1 if $i < $l; "$l $i $c $n"',
     typed => { '$l' => 'int', '$i' => 'int', '$n' => 'int' },
     ops => [qw(str_length)], is => ['11 4 -1 10']);

# overflow: perl continues with an unsigned integer or a float

same('++ at IV_MAX',
     "my \$i = $imax - 1; my \@r; for (my \$k = 0; \$k < 3; \$k++) {
      \$i++; push \@r, \$i } \"\@r\"",
     typed => { '$i' => '', '$k' => 'int' }, noops => qr/\bint_preinc .*\bint_preinc\b/);
same('-- at IV_MIN',
     "my \$i = $imin + 1; my \@r; for my \$k (1 .. 3) { \$i--; push \@r, \$i }
      \"\@r\"",
     typed => { '$i' => '' });
same('<= IV_MAX in a loop',
     "my \$n = $imax; my \$c = 0;
      for (my \$i = $imax - 2; \$i <= \$n; \$i++) { \$c++; last if \$c > 5 } \$c",
     typed => { '$i' => '' }, is => [3]);
same('>= IV_MIN in a loop',
     "my \$n = $imin; my \$c = 0;
      for (my \$i = $imin + 2; \$i >= \$n; \$i--) { \$c++; last if \$c > 5 } \$c",
     typed => { '$i' => '' });
same('< IV_MAX in a loop',
     "my \$n = $imax; my \$c = 0; my \$l = 0;
      for (my \$i = $imax - 2; \$i < \$n; \$i++) { \$c++; \$l = \$i } \"\$c \$l\"",
     typed => { '$i' => 'int' }, ops => [qw(int_preinc)]);
same('+ and * at the limits',
     "my \$x = 4611686018427387904; my \$y = \$x + \$x; my \$z = \$x * 2;
      my \$w = \$x + \$x - 1; my \$m = $imin; my \$n = -\$m; my \$a = abs(\$m);
      my \$s = \$m - 1; \"\$y \$z \$w \$n \$a \$s\"",
     typed => { '$y' => '', '$z' => '', '$n' => '', '$a' => '', '$s' => '' },
     noops => qr/\bint_(?:add|multiply|negate|abs|subtract)\b/);
same('a sum which may overflow',
     'my $s = 0; for my $i (1 .. 10) { $s += $i } my $p = 1;
      for my $i (1 .. 30) { $p *= $i } "$s $p"',
     typed => { '$s' => '', '$p' => '' }, noops => qr/\bint_(?:add|multiply)\b/);
same('a loop bound from outside',
     'my $n = $_[0]; my $s = 0; for (my $i = 0; $i < $n; $i++) { $s = $i }
      $s',
     args => [5.5], typed => { '$i' => '' }, noops => qr/\bint_/, is => [5]);
same('counter changed twice in the loop',
     'my $i = 0; my $c = 0; while ($i < 10) { $i++; $i++ if $c; $c = $i }
      my $j = 0; while ($j < 10) { for my $k (1 .. 3) { $j++ } } "$i $j"',
     typed => { '$i' => '', '$j' => '' });
same('counter with redo',
     'my $i = 0; my $c = 0; while ($i < 3) { $i++; $c++; redo if $c == 2 }
      "$i $c"',
     typed => { '$i' => '' });
same('do while runs the body first',
     "my \$i = $imax; do { \$i++ } while (\$i < 3); my \$r = \$i > 0 ? 1 : 0; \$r",
     typed => { '$i' => '' }, is => [1]);
same('int / int and int % int',
     'my $a = 7; my $b = -2; my $d = $a / $b; my $m = $a % $b; my $e = 6 / 3;
      my $p = $a ** 2; "$d $m $e $p"',
     typed => { '$d' => 'num', '$m' => 'int', '$p' => '' },
     noops => qr/\bint_(?:divide|modulo)\b/,
     is => ['-3.5 -1 2 49']);

# ---- undef ----

same('read of an undefined lexical warns the same',
     'my $x; my $y = 1; $y = $x + 1; $x = 5; $y',
     typed => { '$x' => '' });
same('conditional declaration',
     'my $x = 5 if $_[0]; my $y = 0; { no warnings; $y = $x + 1; } $y',
     args => [0], typed => { '$x' => '' }, is => [1]);
same('my $x; assigned first',
     'my ($a, $b); my $c; $a = 3; $b = $a * 2; $c = $b - $a; "$a $b $c"',
     typed => { '$a' => 'int', '$b' => 'int', '$c' => 'int' },
     ops => [qw(int_multiply)], is => ['3 6 3']);
same('my $x; assigned in a branch',
     'my $x; $x = 1 if $_[0]; my $y = defined $x ? $x : -1; $y',
     args => [0], typed => { '$x' => '' }, is => [-1]);
same('my $x; in a loop',
     'my $s = 0; for my $i (1 .. 3) { my $t; $t = $i * 2; $s = $t } $s',
     typed => { '$t' => 'int' }, is => [6]);
same('undef assigned',
     'my $x = 1; $x = undef if $_[0]; my $y = defined $x ? 1 : 0; $y',
     args => [1], typed => { '$x' => '' }, is => [0]);

# ---- num ----

same('float functions',
     'my $x = 2.0; my $r = sqrt($x); my $s = sin($r); my $c = cos($r);
      my $e = exp($s); my $l = log($e); my $n = -$r; "$r $s $c $e $l $n"',
     typed => { '$r' => 'num', '$s' => 'num', '$e' => 'num' },
     ops => [qw(num_sin num_cos num_exp num_log)]);
same('arithmetic with a fraction',
     'my $x = sqrt(2.0); my $y = $x * 0.5; my $z = $y + 0.25; my $w = 1.5 - $z;
      my $v = $w / 2.5; my $u = $v ** 0.5; my $c = $u < 0.75 ? "lt" : "ge";
      "$y $z $w $v $u $c"',
     typed => { '$y' => 'num', '$z' => 'num', '$w' => 'num', '$v' => 'num',
                '$u' => 'num' },
     ops => [qw(num_multiply num_add num_subtract num_divide num_pow num_lt)]);
same('sqrt and log of a negative number',
     'my $x = -2.5; my $y = $x * 1.5; my $r = $_[0] ? sqrt($y) : log($y); $r',
     args => [1], ops => [qw(num_sqrt)]);
same('log of a negative number',
     'my $x = -2.5; my $y = $x * 1.5; my $r = $_[0] ? sqrt($y) : log($y); $r',
     args => [0], ops => [qw(num_log)]);
same('float division by zero',
     'my $x = 2.5; my $z = $x * 0.5; my $y = $z - 1.25; my $q = $z / $y; $q',
     typed => { '$z' => 'num', '$y' => 'num' });
same('floats with integer values are added as integers',
     'my $x = 2.0; my $y = 3.0; my $p = $x * $y; my $s = $x + $y;
      my $d = $x - $y; "$p $s $d"',
     typed => { '$p' => '', '$s' => '', '$d' => '' },
     noops => qr/\bnum_(?:add|subtract|multiply)\b/, is => ['6 5 -1']);
same('large integer values of floats',
     'my $x = 1e15; my $y = $x + 1.0; my $z = $x * 10 + 1; my $w = $x * 3.0;
      "$y $z $w"',
     noops => qr/\bnum_(?:add|multiply)\b/,
     is => ['1000000000000001 10000000000000001 3000000000000000']);
same('a comparison caches the integer of a float',
     'my $x = sqrt(4e30); my $c = $x < 3e15; my $s = "$x"; my $n = -$x;
      "$c $s $n"',
     noops => qr/\bnum_(?:lt|negate)\b/,
     is => ['1 2000000000000000 -2000000000000000']);
same('a comparison of floats which are not printed',
     'my $x = sqrt(2.0); my $y = sqrt(3.0); my $r = 0;
      $r = 1 if $x < $y; $r = $r + 1 if $y > 1.5; $r',
     typed => { '$x' => 'num', '$y' => 'num' }, ops => [qw(num_lt)],
     is => [2]);
same('a float without a cached integer is negated as float',
     'my $x = sqrt(4.0); my $n = -$x; my $s = sqrt($x); "$n $s"',
     typed => { '$x' => 'num' }, ops => [qw(num_negate)]);
same('a division of floats',
     'my $x = sqrt(4.0); my $y = sqrt(16.0); my $q = $y / $x; my $r = 0.5;
      $r = $r / $x; "$q $r"',
     typed => { '$q' => 'num', '$r' => 'num' }, is => ['2 0.25']);
same('mixed int and num stay untyped',
     'my $x = 1; $x = 2.5 if $_[0]; my $y = $x * 2; "$x $y"',
     args => [1], typed => { '$x' => '', '$y' => '' }, noops => qr/\b(?:int|num)_multiply\b/);
same('float increment',
     'my $x = 1.5; $x++; $x += 0.5; $x *= 1.5; my $y = 2.5; $y -= 0.25; "$x $y"',
     typed => { '$x' => 'num', '$y' => 'num' }, is => ['4.5 2.25']);
same('-0.0',
     'my $x = 0.5; my $y = $x - 0.5; my $z = -$y; my $w = $z * 1.5;
      sprintf("%s %s %g %g", $z, $w, $z, $w)',
     typed => { '$y' => 'num' });
same('NaN and Inf',
     'my $i = 9**9**9; my $x = $i * 0.5; my $n = $x - $x * 1.5;
      my $c = $n < 0.5 ? 1 : 0; my $d = $x > 0.5 ? 1 : 0; my $s = sqrt($x);
      "$c $d " . ($n != $n ? "nan" : "num") . " $s"',
     is => ['0 1 nan Inf']);

# ---- the option float ----

my $float = 'use types::infer "float";';
same('float: arithmetic as declared num',
     'my $x = 0.5; my $y = 0.25; my $s = 0.0;
      for my $i (1 .. 100) { $x = $x * 0.999 + $y * 0.001;
        $y = sqrt($x * $x + 0.5) * 0.5; $s += $x * $y } sprintf("%.9f", $s)',
     use => $float,
     typed => { '$x' => 'num', '$y' => 'num', '$s' => 'num' },
     ops => [qw(num_multiply num_add num_sqrt)]);
same('float: integers and floats are a num',
     'my $s = 0; my $n = 3; for my $i (1 .. $n) { $s = $s + $i * 0.5 }
      my $q = $s / $n; sprintf("%.3f %.3f", $s, $q)',
     use => $float, typed => { '$s' => 'num', '$n' => 'int' },
     is => ['3.000 1.000']);
same('float: integers stay int',
     'my $c = 0; my $x = 1.5; for my $i (1 .. 5) { $c = $i; $x = $x * 1.5 }
      my $big = 9007199254740993; my $y = $big; "$c $y"',
     use => $float, typed => { '$c' => 'int', '$y' => 'int' },
     is => ['5 9007199254740993']);
SKIP: {
    skip "no native num", 2 unless has_num();
    # with float an integer result is a float
    my ($with) = compile('my $x = 1e15; my $y = $x * 1.0 + 1.0; "$y"',
                         $float);
    my ($without) = compile('my $x = 1e15; my $y = $x * 1.0 + 1.0; "$y"',
                            'no types::infer;');
    is($without->(), '1000000000000001', 'perl adds floats as integers');
    is($with->(), '1e+15', 'float: but not with the option float');
}

# ---- str ----

same('string comparisons',
     'my $s = "abc"; my $t = "abd"; my @r;
      push @r, $s eq $t, $s ne $t, $s lt $t, $s gt $t, $s le $t, $s ge $t;
      my $c = $s cmp $t; my $l = length($s) + length($t); my $o = ord($t);
      join(",", (map { $_ ? 1 : 0 } @r), $c, $l, $o)',
     typed => { '$s' => 'str', '$t' => 'str' },
     ops => [qw(str_eq str_ne str_lt str_cmp str_length str_ord)],
     is => ['0,1,1,0,1,0,-1,6,97']);
same('string assignments',
     'my $s = "a"; my $t = $s . "b"; my $u = $t; $u = uc($u) if $u eq "ab";
      my $v = ""; $v .= $u for 1 .. 2; "$t $u $v"',
     typed => { '$s' => 'str', '$u' => 'str' }, ops => [qw(str_eq)],
     is => ['ab AB ABAB']);
same('utf8 and bytes',
     'my $s = "\x{263a}ab"; my $t = "\xe9"; my $l = length($s); my $c = $s gt $t;
      my $b = do { use bytes; length($s) }; "$l $b " . ($c ? 1 : 0) . " " . ord($s)',
     typed => { '$s' => 'str' }, is => ['3 5 1 9786']);
same('a string used as number',
     'my $s = "12"; my $n = $s + 1; my $t = $s; my $o = $t | "1"; my $u = "a9";
      my $z = 0; { no warnings; $z = $u + 0; } $u++; "$n $o $u"',
     is => ['13 13 1']);
same('the copy of a numeric string is a string',
     'my $s = "12"; my $t = $s; my $o = $t | "1"; my $p = $s | "1"; "$o $p"',
     typed => { '$s' => 'str', '$t' => '' }, is => ['12 12']);
same('the copy of a string',
     'my $s = "12"; my $t = $s; my $u = $t . "3"; my $r = $t lt $u ? "lt" : "ge";
      "$u $r"',
     typed => { '$s' => 'str', '$t' => 'str', '$u' => 'str' },
     ops => [qw(str_sassign str_lt)], is => ['123 lt']);
same('undef string',
     'my $s; my $r = 0; $s .= "a"; $r = 1 if $s eq "a"; my $t = substr($s, 5);
      my $q = defined $t ? 1 : 0; "$r $q"',
     typed => { '$s' => '', '$t' => '' });
same('string of a number',
     'my $n = 15; my $s = "$n"; my $t = $n . ""; my $l = length($n);
      ($s eq $t ? "eq" : "ne") . $l',
     typed => { '$s' => 'str', '$t' => 'str' }, ops => [qw(str_eq)],
     is => ['eq2']);
same('magic string increment',
     'my $s = "az"; $s++; my $t = "Zz"; $t++; "$s $t"',
     typed => { '$s' => '', '$t' => '' }, is => ['ba AAa']);

# ---- copies and constants ----

same('the constants of constant subs are shared',
     'use constant { TEN => 10.0, HALF => 0.5, S => "12" };
      my $x = TEN; my $c = TEN < 11; my $n = -$x; my $h = HALF; my $y = $h * 2.5;
      my $s = S; my $m = S + 1; my $o = $s | "1"; "$n $y $o"',
     typed => { '$x' => '', '$h' => 'num' });
same('lexicals of an inlined sub',
     'sub sq { my $t = $_[0]; my $r = 2; $r = 3 if $t; $r + 1 }
      my $s = 0; for my $i (1 .. 3) { $s = sq($i) } $s',
     is => [4]);

done_testing;

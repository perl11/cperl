#!./perl
# The type sets of types::infer, and why a lexical is any.

use strict;
use warnings;
use Test::More;
BEGIN { require './t/common.pl' }

# [ name, code, { lexical => type set, or reason for any } ]
my @tests = (
    [ 'constants',
      'my $i = 1; my $n = 1.5; my $s = "a"; my $u = undef; my $b = !1;
       my $big = 18446744073709551615; ($i, $n, $s, $u, $b, $big)',
      { '$i' => '{int}', '$n' => '{num}', '$s' => '{str}', '$u' => '{undef}',
        '$b' => '{bool}', '$big' => 'any' } ],
    [ 'all assignments',
      'my $x = 1; $x = 2.5 if $_[0]; my $y = "a"; $y = 3 if $_[0];
       my $z = 1; $z = undef if $_[0]; ($x, $y, $z)',
      { '$x' => '{int,num}', '$y' => '{int,str}', '$z' => '{undef,int}' } ],
    [ 'copies',
      'my $a = 5; my $b = $a; my $c = $b; my $d = $c > 1 ? $a : "s"; $d',
      { '$a' => '{int}', '$b' => '{int}', '$c' => '{int}',
        '$d' => '{int,str}' } ],
    [ 'chained assignment',
      'my $p = 0; my $q = 0; $p = $q = 7; $p + $q',
      { '$p' => '{int}', '$q' => '{int}' } ],
    [ 'comparisons and logic',
      'my $a = 3; my $c = $a < 4; my $e = $a == 3; my $n = !$a;
       my $o = $a || 2.5; my $d = defined $a; ($c, $e, $n, $o, $d)',
      { '$c' => '{bool}', '$e' => '{bool}', '$n' => '{bool}',
        '$o' => '{int,num}', '$d' => '{bool}' } ],
    [ 'integer arithmetic in range',
      'my $a = 100; my $b = $a + 1; my $c = $a * $a; my $d = $a - 200;
       my $e = -$a; my $f = abs($d); my $g = $a % 7; ($b, $c, $d, $e, $f, $g)',
      { '$b' => '{int}', '$c' => '{int}', '$d' => '{int}', '$e' => '{int}',
        '$f' => '{int}', '$g' => '{int}' } ],
    [ 'integer overflow',
      'my $a = 4611686018427387904; my $b = $a + $a; my $c = $a * 4;
       my $m = -9223372036854775807 - 1; my $n = -$m; my $o = abs($m);
       ($b, $c, $n, $o)',
      { '$a' => '{int}', '$b' => 'may overflow in add',
        '$c' => 'may overflow in multiply', '$m' => '{int}',
        '$n' => 'any', '$o' => 'any' } ],
    [ 'the same lexical on both sides',
      'my $n = 1; $n = $n + 1; my $m = 1; $m = $m * 2; ($n, $m)',
      { '$n' => 'may overflow in add', '$m' => 'may overflow in multiply' } ],
    [ 'use integer wraps',
      'use integer; my $h = 7; $h = $h * 31 + $_[0]; my $d = $h / 3;
       my $m = $h % 5; my $n = -$h; ($h, $d, $m, $n)',
      { '$h' => 'any', '$d' => 'any', '$m' => 'any', '$n' => 'any' } ],
    [ 'use integer with integers',
      'use integer; my $h = 7; my $k = 3; $h = $h * 31 + $k;
       my $d = $h / $k; my $m = $h % 5; ($h, $d, $m)',
      { '$h' => '{int}', '$d' => '{int}', '$m' => '{int}' } ],
    [ 'float ops',
      'my $x = sqrt(2.0); my $y = sin($x); my $z = $x / $y; my $w = 1 / 3;
       my $e = exp(1); my $l = log($e); my $r = rand(1); my $t = atan2(1, 2);
       ($x, $y, $z, $w, $l, $r, $t)',
      { '$x' => '{num}', '$y' => '{num}', '$z' => '{num}', '$w' => '{num}',
        '$e' => '{num}', '$l' => '{num}', '$r' => '{num}', '$t' => '{num}' } ],
    [ 'float arithmetic is integer arithmetic for integers',
      'my $x = 2.0; my $y = 3.0; my $p = $x * $y; my $s = $x + $y;
       my $h = $x * 0.5; my $q = $x + 0.25; my $m = 0.5 - $y; ($p, $s, $h, $q, $m)',
      { '$p' => '{int,num}', '$s' => '{int,num}', '$h' => '{num}',
        '$q' => '{num}', '$m' => '{num}' } ],
    [ 'a float with a cached integer',
      'my $x = sqrt(4.0); my $c = $x < 3; my $y = $x; my $z = -$x;
       ($c, $y, $z)',
      { '$x' => '{num}', '$y' => '{num+}', '$z' => '{int,num}' } ],
    [ 'division of large integers',
      'my $a = 9007199254740993; my $b = 3; my $c = $a / $b; my $d = $b / 2;
       ($c, $d)',
      # a long double holds all integers
      { (has_num() ? ('$c' => 'any') : ()), '$d' => '{num}' } ],
    [ 'string ops',
      'my $s = "ab"; my $t = $s . "c"; my $u = uc($t); my $j = join(",", 1, 2);
       my $f = sprintf("%d", 3); my $l = length($s); my $o = ord($s);
       my $i = index($t, "b"); my $c = $s cmp $t; my $e = $s eq $t;
       my $x = substr($s, 0, 1); my $q = "$l"; ($u, $j, $f, $o, $i, $c, $e, $x, $q)',
      { '$s' => '{str}', '$t' => '{str}', '$u' => '{str}', '$j' => '{str}',
        '$f' => '{str}', '$l' => '{int}', '$o' => '{int}', '$i' => '{int}',
        '$c' => '{int}', '$e' => '{bool}', '$x' => '{undef,str}',
        '$q' => '{str}' } ],
    [ 'a string with a cached number',
      'my $s = "12"; my $n = $s + 1; my $t = $s; ($n, $t)',
      { '$s' => '{str}', '$t' => '{str+}', '$n' => 'any' } ],
    [ 'length of undef',
      'my $l = length($_[0]); my $m = length("abc"); ($l, $m)',
      { '$l' => '{undef,int}', '$m' => '{int}' } ],
    [ 'increments',
      'my $i = 0; $i++; my $u; $u++; my $s = "az"; $s++; my $n = 1.5; $n++;
       ($i, $u, $s, $n)',
      { '$i' => 'may overflow in', '$u' => 'may overflow in', '$s' => 'any',
        '$n' => '{num}' } ],
    [ 'my $x; is not undef when it is assigned first',
      'my ($dx, $dy); my $e; $dx = 1.5 * 0.5; $e = $dx; $dy = $e; $dy',
      { '$dx' => '{num}', '$dy' => '{num}', '$e' => '{num}' } ],
    [ 'my $x; is undef when it is read first',
      'my $r; $r = $r + 1 if @_; $r = 2.5; my $u; my $d = defined $u ? 1 : 0;
       $u = 1.5; my $w; for (1 .. 2) { $w = 1.5 } my $z; { $z = 2.5 }
       my $c; $c = 1 if @_; ($r, $u, $w, $z, $c)',
      { '$r' => 'any', '$u' => '{undef,num}', '$w' => '{undef,num}',
        '$z' => '{undef,num}', '$c' => '{undef,int}' } ],
    [ 'a conditional declaration is undef',
      'my $x = 1 if $_[0]; my $y = 2; ($x, $y)',
      { '$x' => '{undef,int}', '$y' => '{int}' } ],
    [ 'declarations in loops',
      'my $s = 0.5; for my $i (1 .. 3) { my ($t, $u); $t = $i * 0.5;
       $u = $t * 1.5; $s = $u } $s',
      { '$t' => '{num}', '$u' => '{num}', '$s' => '{num}', '$i' => '{int}' } ],
    [ 'list assignment of scalars',
      'my ($p, $q, $r) = (3, 4.5); my ($s) = ($p); my ($t, $u) = @_;
       my ($v) = (f()); sub f { 1 } ($p, $q, $r, $s, $t, $v)',
      { '$p' => '{int}', '$q' => '{num}', '$r' => '{undef}', '$s' => '{int}',
        '$t' => 'aassign', '$u' => 'aassign', '$v' => 'aassign' } ],
    [ 'range loop variables',
      'my $n = 10; my $s = "";
       for my $i (1 .. $n) { $s .= $i } for my $j ($_[0] .. 5) { $s .= $j }
       for my $k ("a" .. "c") { $s .= $k } for my $l ($_[0] .. $_[1]) { $s .= $l }
       for my $m (1, 2) { $s .= $m } $s',
      { '$i' => '{int}', '$j' => '{int}', '$k' => 'foreach alias',
        '$l' => 'foreach alias', '$m' => 'foreach alias' } ],
    [ 'a counter with an integer bound',
      'my $n = 10; my $s = 0; for (my $i = 0; $i < $n; $i++) { $s = $i }
       my $j = 5; while ($j > 0) { $j-- } my $k = 0; $k += 2 while $k <= $n;
       ($s, $j, $k)',
      { '$i' => '{int}', '$s' => '{int}', '$j' => '{int}', '$k' => '{int}' } ],
    [ 'a counter with an unknown bound',
      'my $n = $_[0]; my $s = 0; for (my $i = 0; $i < $n; $i++) { $s = $i }
       my $m = 9223372036854775807; for (my $j = 0; $j <= $m; $j++) { last }
       my $l = 0; do { $l++ } while ($l < 3);
       my $r = 0; while ($r < 3) { $r++; redo if $_[1] } ($s, $l, $r)',
      { '$i' => 'may overflow in', '$j' => 'may overflow in',
        '$l' => 'may overflow in', '$r' => 'may overflow in' } ],
    [ 'a counter which is also assigned to in the loop',
      'my $i = 0; while ($i < 10) { $i = $i * 2 if $_[0]; $i++ }
       my $j = 0; while ($j < 10) { for (1 .. 3) { $j++ } } ($i, $j)',
      { '$i' => 'may overflow in', '$j' => 'may overflow in' } ],
    [ 'array sizes',
      'my @a = @_; my $n = @a; my $l = $#a; my $m = $#a + 1;
       my $p = push @a, 1; ($n, $l, $m, $p)',
      { '$n' => '{int}', '$l' => '{int}', '$m' => '{int}', '$p' => '{int}' } ],
    [ 'references',
      'my $a = [1]; my $h = {}; my $c = sub { 1 }; my $x = 1; my $r = \$x;
       ($a, $h, $c, $r)',
      { '$a' => '{aref}', '$h' => '{href}', '$c' => '{code}', '$r' => '{ref}',
        '$x' => 'srefgen' } ],
    [ 'unknown ops',
      'our %h; my $a = $_[0]; my $b = shift; my $c = f(); my $d = $h{x};
       my $e = $a + 1; my $f = "$a" . $b; sub f { 1 } ($c, $d, $e, $f)',
      { '$a' => 'aelem', '$b' => 'shift', '$c' => 'entersub', '$d' => 'helem',
        '$e' => 'add', '$f' => 'concat' } ],
);

for my $t (@tests) {
    my ($name, $code, $sets) = @$t;
    my (undef, $trace) = compile($code, 'use types::infer;');
    for my $var (sort keys %$sets) {
        my $set = $sets->{$var};
        my $re = $set =~ /^\{/
            ? qr/^flow type \Q$var\E: \Q$set\E(?: |$)/m
            : qr/^flow type \Q$var\E: \{any\}.*\Q$set\E/m;
        $re = qr/^flow type \Q$var\E: \{any\}/m if $set eq 'any';
        like($trace, $re, "$name: $var is $set") or diag($trace);
    }
}

# nothing is inferred
for my $t ([ 'string eval', 'my $x = 1; eval "1"; $x' ],
           [ 'string eval in an inner sub',
             'my $x = 1; my $c = sub { eval $_[0] }; $x' ],
           [ 'goto', 'my $x = 1; goto L; L: $x' ],
           [ "use re 'eval'", 'use re "eval"; my $x = 1; my $r = $_[0];
                               "a" =~ /$r/; $x' ]) {
    my ($name, $code) = @$t;
    my (undef, $trace) = compile($code, 'use types::infer;');
    like($trace, qr/^sub __ANON__: not inferred: /m, "not inferred with $name");
    unlike($trace, qr/^flow type \$x:/m, "no types with $name");
}

# the pragma is lexical
{
    my (undef, $trace) = compile('my $x = 1; $x', 'no types::infer;');
    is($trace, '', 'nothing without the pragma');
    (undef, $trace) = compile('my $x = 1; { no types::infer; my $y = 2;
                               my $z = $y + $x; } $x',
                              'use types::infer;');
    like($trace, qr/^flow type \$y: \{int\} \(declared without the pragma\)/m,
         'no types::infer in a block');
    like($trace, qr/^flow type \$x: \{int\}/m, 'and on outside of it');
    ok(!eval "use types::infer 'nix'; 1", 'unknown option');
    like($@, qr/^Unknown types::infer option 'nix'/, 'with an error');
}

done_testing;

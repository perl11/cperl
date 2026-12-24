#!./perl
# types::infer 'arrays': lexical arrays of only integers or only floats,
# with all their indices proven to be in range, become native arrays.

use strict;
use warnings;
use Test::More;
BEGIN { require './t/common.pl' }

my $arrays = 'use types::infer;';
my $float  = 'use types::infer "float";';

sub arrays {
    my ($name, $code, %opt) = @_;
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    same($name, $code, use => $arrays, %opt);
}

# ---- native arrays ----

arrays('filled and summed up by index',
       'my @a = (0) x 10; for my $i (0 .. $#a) { $a[$i] = $i * 2 }
        my $m = 0; for my $i (0 .. $#a) { $m = $a[$i] if $a[$i] > $m } "$m @a"',
       typed => { '@a' => 'int', '$i' => 'int', '$m' => 'int' },
       ops => [qw(int_aelem int_gt)],
       is => ['18 0 2 4 6 8 10 12 14 16 18']);
arrays('constant indices',
       'my @a = (1, 2, 3); my $x = $a[0]; my $y = $a[2]; $a[1] = $y; $a[2] = $x;
        my $k = 1; $a[$k] = $a[-1] if $a[-3] < $a[$k]; "@a"',
       typed => { '@a' => 'int', '$x' => 'int' }, ops => [qw(int_aelem)],
       is => ['1 1 1']);
arrays('arithmetic with elements may overflow',
       'my @a = (1, 2, 3); my $x = $a[0]; my $y = $a[2]; $a[1] = $x - $y;
        my @b = (1, 2, 3); my $s = 0; $s = $b[0] + $b[1]; "@a $s"',
       typed => { '@a' => '', '@b' => 'int', '$s' => 'int' }, is => ['1 -2 3 3']);
arrays('a C-style loop',
       'my @a = (3, 1, 2); my $n = @a; my $s = 0;
        for (my $i = 0; $i < $n; $i++) { $s = $a[$i] if $a[$i] < 3 } $s',
       typed => { '@a' => 'int', '$i' => 'int' }, is => [2]);
arrays('a while loop below the size',
       'my @a = (1, 2, 3); my $i = 0; my $s = 0;
        while ($i < @a) { $s = $a[$i]; $i++ } "$s $i"',
       typed => { '@a' => 'int', '$i' => 'int' }, is => ['3 3']);
arrays('a loop up to $#a',
       'my @a = (1, 2, 3, 4); my $s = 0;
        for (my $i = 0; $i <= $#a; $i++) { $s = $a[$i] } $s',
       typed => { '@a' => 'int' }, is => [4]);
arrays('a loop from 1',
       'my @a = (5, 4, 3, 2); my $c = 0;
        for my $i (1 .. $#a) { $c = $i if $a[$i] < 4; $a[$i] = $c } "@a"',
       typed => { '@a' => 'int' }, is => ['5 0 2 3']);
arrays('a loop to a copy of the size',
       'my @a = (5, 4, 3, 2); my $n = @a; my $l = $#a; my $c = 0;
        for (my $i = 0; $i < $n; $i++) { $c = $a[$i] }
        for (my $i = 0; $i <= $l; $i++) { $a[$i] = $c }
        for my $i (0 .. $n - 1) { $c = $a[$i] } for my $i (0 .. scalar(@a) - 2) { $a[$i] = 7 }
        "@a"',
       typed => { '@a' => 'int', '$n' => 'int' }, is => ['7 7 7 2']);
arrays('the size of another array',
       'my @b = (1, 2); my $c = 0; no warnings;
        for my $r (1 .. 2) { my @a = (1) x ($r == 1 ? 4 : 2);
          for (my $i = 0; $i < @b + 1; $i++) { $c++ if defined $a[$i] } }
        $c',
       typed => { '@a' => '' }, is => [5]);
arrays('the size of the array of the previous loop',
       'my $n = 0; my $c = 0; no warnings;
        for my $r (1 .. 2) { my @a = (1) x ($r == 1 ? 4 : 2);
          for (my $i = 0; $i < $n; $i++) { $c++ if defined $a[$i] }
          $n = @a }
        $c',
       typed => { '@a' => '' }, is => [2]);
arrays('a bound which is changed',
       'my @a = (1, 2, 3); my $n = @a; my $c = 0; no warnings; $n = 5 if $_[0];
        for (my $i = 0; $i < $n; $i++) { $c++ if defined $a[$i] } my $m = @a; $m++;
        for (my $i = 0; $i < $m; $i++) { $c++ if defined $a[$i] } $c',
       args => [1], typed => { '@a' => '' }, is => [6]);
arrays('the size of an array',
       'my @a = (1, 2, 3); my $n = @a; my $l = $#a; my $m = scalar(@a) + 1;
        my $e = @a ? 1 : 0; "$n $l $m $e"',
       typed => { '@a' => '', '$n' => 'int', '$l' => 'int' }, is => ['3 2 4 1']);
arrays('two arrays of the same size',
       'my @a = (0) x 5; my @b = (1) x 5; my $n = 5;
        for my $i (0 .. 4) { $a[$i] = $i * 2; $b[$i] = $a[$i] if $i > 2 }
        for my $i (0 .. $n - 1) { $a[$i] = $b[$i] if $a[$i] > 2 } "@a @b"',
       typed => { '@a' => 'int', '@b' => 'int' },
       is => ['0 2 1 6 8 1 1 1 6 8']);
arrays('the list of the array',
       'my @a = (4, 5, 6); my $j = join("-", @a); my $r = [ @a ]; my @c = (@a, 7);
        my $s = sprintf("%d %d %d", @a); my $q = "@a"; $a[0] = 1;
        my $t = sprintf("%d-%s", $a[1], $a[2]); "$j @$r @c $s $q $a[0] $t"',
       typed => { '@a' => 'int' },
       is => ['4-5-6 4 5 6 4 5 6 7 4 5 6 4 5 6 1 5-6']);
arrays('returned as a list',
       'my @a = (4, 5, 6); $a[1] = $a[0] if $a[0] < $a[2]; return @a',
       typed => { '@a' => 'int' }, is => [4, 4, 6]);
arrays('use integer with elements',
       'use integer; my @a = (1, 2, 3); my $s = 0;
        for my $i (0 .. $#a) { $s += $a[$i] * 3; $a[$i] = $s } "$s @a"',
       typed => { '@a' => 'int', '$s' => 'int' }, is => ['18 3 9 18']);
arrays('float elements',
       'my @v = (0.5, 1.5, 2.5); my $m = 0.0;
        for my $i (0 .. $#v) { $v[$i] = sqrt($v[$i]) * 0.5 }
        for my $i (0 .. $#v) { $m = $v[$i] * 1.5 } $m',
       typed => { '@v' => 'num', '$m' => 'num' }, ops => [qw(num_aelem)]);
arrays('float elements which are compared and printed',
       'my @v = (0.5, 1.5, 4e15); my $m = 0.0;
        for my $i (0 .. $#v) { $m = $v[$i] if $v[$i] > $m }
        sprintf("%s %s", $m, $v[2])',
       typed => { '@v' => '' }, is => ['4e+15 4e+15'], double => 1);
same('float: float arithmetic with elements',
     'my @x = (0.0) x 8; my @v = (1.0) x 8; my $dt = 0.01; my $e = 0.0;
      for my $s (1 .. 50) { for my $i (0 .. $#x) {
        $v[$i] = $v[$i] - $x[$i] * $dt; $x[$i] = $x[$i] + $v[$i] * $dt } }
      for my $i (0 .. 7) { $e += $v[$i] * $v[$i] + $x[$i] * $x[$i] }
      sprintf("%.9f", $e)',
     use => $float, typed => { '@x' => 'num', '@v' => 'num', '$e' => 'num' },
     ops => [qw(num_aelem num_multiply num_subtract)]);
same('float: integers in a float array',
     'my @v = (1, 2.5, 3); my $s = 0.0; for my $i (0 .. 2) { $s += $v[$i] }
      sprintf("%.2f", $s)',
     use => $float, typed => { '@v' => 'num' }, is => ['6.50']);
arrays('push to a native array',
       'my @a = (1); my $n = 5; for my $i (1 .. $n) { push @a, $i * 2 }
        my $s = 0; for my $i (0 .. $#a) { $s = $a[$i] } "$s " . scalar(@a)',
       typed => { '@a' => 'int' }, is => ['10 6']);
arrays('an empty array which is filled',
       'my @a; for my $i (1 .. 4) { push @a, $i } my $s = 0;
        for my $i (0 .. $#a) { $s = $a[$i] if $a[$i] > 2 } "$s @a"',
       typed => { '@a' => 'int' }, is => ['4 1 2 3 4']);
arrays('in a sub called twice',
       'my $f = sub { my @a = (1, 2, 3); $a[0] = $_[0]; my $s = 0;
          for my $i (0 .. $#a) { $s = $a[$i] if $a[$i] > $s }
          push @a, 9; return $s + @a };
        $f->(7) . " " . $f->(1)',
       is => ['11 7']);

# ---- kept as perl arrays ----

arrays('without the option arrays',
       'my @a = (1, 2, 3); my $s = 0; for my $i (0 .. $#a) { $s = $a[$i] } $s',
       use => 'use types::infer; no types::infer "arrays";',
       typed => { '@a' => '' }, noops => qr/_aelem\b/, is => [3]);
arrays('the size of an array of the same size',
       'my @a = (1, 2, 3); my @b = (4, 5, 6); my @c = (7, 8); my $s = 0;
        for my $i (0 .. $#a) { $s = $b[$i] if $a[$i] < $b[$i] }
        for (my $i = 0; $i < @c; $i++) { $a[$i] = $c[$i] } "$s @a"',
       typed => { '@a' => 'int', '@b' => 'int', '@c' => 'int' },
       is => ['6 7 8 3']);
arrays('the size of an array which grows',
       'my @a = (1, 2, 3); my @b = (4, 5, 6); my $s = 0; no warnings;
        push @a, 4 if $_[0];
        for my $i (0 .. $#a) { $s++ if defined $b[$i] }
        my @c = (1, 2, 3); my @d = (4, 5, 6); $c[$_[1]] = 0;
        for my $i (0 .. $#c) { $s++ if defined $d[$i] } "$s " . scalar(@c)',
       args => [ 1, 4 ], typed => { '@b' => '', '@d' => '' },
       is => ['6 5']);
arrays('an index past the end',
       'my @a = (1, 2, 3); my $x = $a[5]; my $y = defined $x ? 1 : 0; $a[4] = 7;
        "$y " . scalar(@a)',
       typed => { '@a' => '' }, is => ['0 5']);
arrays('a negative index',
       'my @a = (1, 2, 3); my $x = $a[-1]; $a[-2] = 5; my $i = -3; my $y = $a[$i];
        "$x $y @a"',
       typed => { '@a' => '' }, is => ['3 1 1 5 3']);
arrays('a negative index past the start',
       'my @a = (1, 2, 3); my $i = -5; my $x = $a[$i]; $a[$i] = 1; "not reached"',
       typed => { '@a' => '' });
arrays('an index which is not proven',
       'my @a = (1, 2, 3); my $i = $_[0]; my $x = $a[$i]; my $j = 1; my $y = $a[$j + 1];
        my $z = $a[$j + 2]; defined $z ? "$x $y $z" : "$x $y undef"',
       args => [1], typed => { '@a' => '' }, is => ['2 3 undef']);
arrays('a loop past the end',
       'my @a = (1, 2, 3); my $c = 0; no warnings;
        for my $i (0 .. 4) { $c++ if defined $a[$i] }
        for (my $i = 0; $i <= @a; $i++) { $c += 10 if !defined $a[$i] } $c',
       typed => { '@a' => '' }, is => [13]);
arrays('the index is changed before the element',
       'my @a = (1, 2, 3); my $i = 0; my $s = 0; no warnings;
        while ($i < @a) { $i++; $s = $a[$i] } defined $s ? $s : "undef"',
       typed => { '@a' => '' }, is => ['undef']);
arrays('the array shrinks in the loop',
       'my @a = (1, 2, 3, 4); my $c = 0; no warnings;
        for my $i (0 .. $#a) { pop @a; $c++ if defined $a[$i] } $c',
       typed => { '@a' => '' }, is => [2]);
arrays('mixed elements',
       'my @a = (1, 2.5, 3); my @b = (1, "s"); my @c = (1, undef); my @d = (1, [2]);
        $a[0] = $a[1]; "@a @b $d[1][0]"',
       typed => { '@a' => '', '@b' => '', '@c' => '', '@d' => '' },
       is => ['2.5 2.5 3 1 s 2']);
arrays('a string is stored',
       'my @a = (1, 2, 3); $a[1] = "two"; my $n = 5.5; my @b = (1, 2); $b[0] = $n;
        "@a @b"',
       typed => { '@a' => '', '@b' => '' }, is => ['1 two 3 5.5 2']);
arrays('strings',
       'my @s = ("a", "b"); my $r = $s[0] lt $s[1] ? "lt" : "ge"; $s[0] = "c"; "$r @s"',
       typed => { '@s' => '' }, is => ['lt c b']);
arrays('an element which may overflow',
       'my @a = (1, 2, 3); for my $i (0 .. $#a) { $a[$i] = $a[$i] * $a[$i] + 1 }
        for my $i (0 .. $#a) { $a[$i] *= 4611686018427387904 } "@a"',
       typed => { '@a' => '' });
arrays('elements from outside',
       'my @a = @_; my $s = 0; for my $i (0 .. $#a) { $s = $a[$i] } my @b = (1, 2);
        $b[0] = $_[0]; "$s @b"',
       args => [ 1, "x" ], typed => { '@a' => '', '@b' => '' }, is => ['x 1 2']);
arrays('a reference to the array',
       'my @a = (1, 2, 3); my $r = \@a; $r->[1] = "r"; push @$r, 2.5;
        my @b = (1, 2); my $q = \$b[0]; $$q = "q"; "@a @b"',
       typed => { '@a' => '', '@b' => '' }, is => ['1 r 3 2.5 q 2']);
arrays('passed to a sub',
       'my @a = (1, 2, 3); my $f = sub { $_[0] = "f" }; $f->(@a); my @b = (1, 2);
        $f->($b[1]); "@a @b"',
       typed => { '@a' => '', '@b' => '' }, is => ['f 2 3 1 f']);
arrays('in a closure',
       'my @a = (1, 2, 3); my $f = sub { $a[0] = "c"; $a[1] }; my $x = $f->();
        "@a $x"',
       typed => { '@a' => '' }, is => ['c 2 3 2']);
arrays('foreach aliases the elements',
       'my @a = (1, 2, 3); for my $e (@a) { $e = "e$e" } my @b = (1, 2);
        $_ .= "!" for @b; "@a @b"',
       typed => { '@a' => '', '@b' => '' }, is => ['e1 e2 e3 1! 2!']);
arrays('map and grep alias the elements',
       'my @a = (1, 2, 3); my @m = map { $_ * 2 } @a; my @b = (1, 2);
        my @g = grep { $_ .= "g" } @b; my @c = (3, 1, 2); my @s = sort { $a <=> $b } @c;
        "@m @b @s"',
       typed => { '@b' => '' }, is => ['2 4 6 1g 2g 1 2 3']);
arrays('reassigned',
       'my @a = (1, 2, 3); @a = ("a", "b"); my @b = (1, 2); @b = (); my @c = (1, 2);
        @c = (5) x 1; my $x = $c[0]; "@a @b $x " . scalar(@c)',
       typed => { '@a' => '', '@b' => '' }, is => ['a b  5 1']);
arrays('shift, pop and splice',
       'my @a = (1, 2, 3); my $x = shift @a; my @b = (1, 2, 3); my $y = pop @b;
        my @c = (1, 2, 3); splice(@c, 1, 1, "s"); my @d = (1, 2); unshift @d, "u";
        "$x $y @a @b @c @d"',
       typed => { '@a' => '', '@b' => '', '@c' => '', '@d' => '' },
       is => ['1 3 2 3 1 2 1 s 3 u 1 2']);
arrays('delete, exists and $#a',
       'my @a = (1, 2, 3); delete $a[2]; my @b = (1, 2, 3); my $e = exists $b[5] ? 1 : 0;
        my @c = (1, 2, 3); $#c = 0; my @d = (1, 2, 3); $#d = 5;
        scalar(@a) . " $e @c " . scalar(@d)',
       typed => { '@a' => '', '@c' => '', '@d' => '' }, is => ['2 0 1 6']);
arrays('slices',
       'my @a = (1, 2, 3); my @s = @a[0, 1]; my @b = (1, 2, 3); @b[0, 1] = ("x", "y");
        my @c = (1, 2, 3); my ($p, $q) = @c; "@s @b $p $q"',
       typed => { '@a' => '', '@b' => '' }, is => ['1 2 x y 3 1 2']);
arrays('local on an element',
       'my @a = (1, 2, 3); my $s = 0; { local $a[0] = "x"; $s = "@a" } "$s @a"',
       typed => { '@a' => '' }, is => ['x 2 3 1 2 3']);
arrays('each, keys and reverse',
       'my @a = (1, 2, 3); my @k = keys @a; my @b = (1, 2, 3); my @r = reverse @b;
        my @c = (1, 2); my $w = wantarray ? 1 : 0; "@k @r " . scalar(@c)',
       is => ['0 1 2 3 2 1 2']);
arrays('undef elements',
       'my @a = (1, 2, 3); $a[1] = undef; my @b; $b[2] = 1; my @c = (1, 2);
        undef $c[0]; my @d = (1, 2); undef @d; no warnings;
        join(",", map { defined $_ ? $_ : "u" } @a, @b, @c, @d)',
       typed => { '@a' => '', '@b' => '', '@c' => '', '@d' => '' },
       is => ['1,u,3,u,u,1,u,2']);
arrays('the cached integer of a float element',
       'my @v = (1e15, 2.5); my $c = 0; $c++ if $v[0] > 3;
        my $s = "$v[0]"; $v[1] = $v[0] * 3.0; "$s $v[1]"',
       typed => { '@v' => '' }, is => ['1000000000000000 3000000000000000']);
arrays('a state array',
       'use feature "state"; state @a = (1, 2, 3); $a[0]++; push @a, 4;
        my $s = 0; for my $i (0 .. $#a) { $s = $a[$i] } "$s @a"',
       typed => { '@a' => '' }, is => ['4 2 2 3 4']);
arrays('our array',
       'our @g = (1, 2, 3); my $s = 0; for my $i (0 .. $#g) { $s = $g[$i] } $s',
       noops => qr/\bint_aelem\b/, is => [3]);
arrays('an array with a string eval',
       'my @a = (1, 2, 3); eval q($a[1] = "e"); "@a"',
       typed => { '@a' => '' }, is => ['1 e 3']);
arrays('recursion with an array',
       'my $f; $f = sub { my $d = $_[0]; my @a = (1, 2, 3); my $s = 0;
          for my $i (0 .. $#a) { $a[$i] = $d; $s = $a[$i] }
          my $r = $d < 5 ? $f->($d + 1) : 0; undef $f if $d == 0;
          return $s + $r + $a[0] }; $f->(0)',
       is => [30]);

# ---- whole programs ----

same_prog('file scoped arrays',
          'my @a = (0) x 8; my $s = 0;
           for my $i (0 .. 7) { $a[$i] = $i * $i }
           for my $i (0 .. $#a) { $s = $a[$i] if $a[$i] > $s }
           print "$s @a\n";',
          use => $arrays, typed => { '@a' => 'int' },
          is => "49 0 1 4 9 16 25 36 49\n");
same_prog('a file scoped array used in a sub',
          'my @a = (1, 2, 3); my $s = 0; sub set { $a[$_[0]] = $_[1] }
           set(1, "s"); set(5, 2.5); for my $i (0 .. $#a) { $s++ if defined $a[$i] }
           print "$s ", scalar(@a), "\n";',
          use => $arrays, typed => { '@a' => '' }, is => "4 6\n");
same_prog('a sieve',
          'my $n = 100; my @f = (1) x 101; my $c = 0;
           for my $i (2 .. $n) { next if $f[$i] == 0; $c++;
             for (my $k = $i + $i; $k <= $n; $k += $i) { $f[$k] = 0 } }
           print "$c\n";',
          use => $arrays, is => "25\n");
same_prog('a matrix as arrays of arrays',
          'my @m = ([1, 2], [3, 4]); my @v = (1, 1); my @r = (0, 0);
           for my $i (0 .. 1) { for my $j (0 .. 1) { $r[$i] += $m[$i][$j] * $v[$j] } }
           print "@r\n";',
          use => $arrays, typed => { '@m' => '' }, is => "3 7\n");

done_testing;

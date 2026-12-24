#!./perl
# types::infer: a lexical which escapes the analysis is not typed, and
# the code behaves the same as without the pragma.

use strict;
use warnings;
use Test::More;
BEGIN { require './t/common.pl' }

{
    package Counter;
    sub TIESCALAR { my $c = $_[1]; bless \$c, $_[0] }
    sub FETCH     { ${ $_[0] }++ }
    sub STORE     { ${ $_[0] } = $_[1] * 10 }
    package Ov;
    use overload
        '+'   => sub { Ov->new("(" . $_[0]->[0] . "+" . (ref $_[1] ? $_[1]->[0] : $_[1]) . ")") },
        '*'   => sub { Ov->new("(" . $_[0]->[0] . "*" . (ref $_[1] ? $_[1]->[0] : $_[1]) . ")") },
        '<'   => sub { 1 },
        '=='  => sub { 0 },
        'eq'  => sub { 1 },
        'neg' => sub { Ov->new("-" . $_[0]->[0]) },
        '""'  => sub { $_[0]->[0] },
        'bool' => sub { 1 },
        '++'  => sub { $_[0]->[0] .= "+"; $_[0] },
        '='   => sub { Ov->new($_[0]->[0]) };
    sub new { bless [ $_[1] ], $_[0] }
}
sub bump   { $_[0]++ }
sub strfy  { $_[0] = "s$_[0]" }
sub alias  { for (@_) { $_ .= "!" } }

# ---- references and aliases ----

same('a sub argument is an alias',
     'my $x = 1; my $y = 2; main::strfy($x); my $z = $y + 1; "$x $z"',
     typed => { '$x' => '', '$y' => 'int' }, is => ['s1 3']);
same('method arguments',
     'my $x = 1; my $o = "main"; $o->can("bump")->($x); main->can("alias")->($x);
      $x',
     typed => { '$x' => '' }, is => ['2!']);
same('a reference',
     'my $x = 1; my $y = 1; my $r = \$x; $$r = "str"; my $z = $y + 1;
      "$x $z"',
     typed => { '$x' => '', '$y' => 'int' }, is => ['str 2']);
same('a reference in a list',
     'my $x = 1; my $y = 2; my @r = \($x, $y); ${ $r[1] } = 2.5; ${ $r[0] }++;
      "$x $y"',
     typed => { '$x' => '', '$y' => '' }, is => ['2 2.5']);
same('a tied scalar',
     'my $x = 0; tie $x, "Counter", 5; my $y = $x + $x; $x = 2; my $z = $x;
      untie $x; "$y $z"',
     typed => { '$x' => '' }, is => ['11 20']);
same('tied through a reference',
     'my $x = 0; my $r = \$x; tie $$r, "Counter", 1; my $y = $x + $x; $y',
     typed => { '$x' => '' }, is => [3]);
same('foreach aliases its list',
     'my @l = (1, 2); my $s = 0; for my $e (@l) { $e = $e * 2; $s = $e }
      my $x = 1; my $y = 2; for my $e ($x, $y) { $e = "s$e" } "@l $s $x $y"',
     typed => { '$e' => '', '$x' => '', '$y' => '' }, is => ['2 4 4 s1 s2']);
same('foreach with an outer loop variable',
     'my $i = 5; my $s = 0; for $i (1 .. 3) { $s = $i } "$i $s"',
     typed => { '$i' => '' }, is => ['5 3']);
same('foreach with $_',
     'my $x = 1; my $y = 2; $_ *= 2.5 for $x, $y; "$x $y"',
     typed => { '$x' => '', '$y' => '' }, is => ['2.5 5']);
same('the range of a foreach is changed in the loop',
     'my $n = 3; my $s = 0; for my $i (1 .. $n) { $n = 10; $s = $i } "$n $s"',
     is => ['10 3']);
same('foreach variable assigned to',
     'my $s = 0; for my $i (1 .. 3) { $i = $i * 1.5; $s = $i } $s',
     typed => { '$i' => '' }, is => [4.5]);
same('map and grep alias',
     'my $x = 1; my $y = 2; my @m = map { $_ = "m$_" } $x; my @g = grep { $_ .= "g" } $y;
      "$x $y"',
     typed => { '$x' => '', '$y' => '' }, is => ['m1 2g']);
same('sort aliases',
     'my $x = 2; my $y = 1; $_ = "s$_" for sort { $a <=> $b } $x, $y; "$x $y"',
     typed => { '$x' => '', '$y' => '' }, is => ['s2 s1']);
same('a sort block',
     'my $n = 0; my @s = sort { $n = "n$a"; $a <=> $b } 3, 1; "@s " . length($n)',
     typed => { '$n' => '' });
same('a regex code block',
     'my $x = 1; "ab" =~ /a(?{ $x = "re" })b/; $x',
     typed => { '$x' => '' }, is => ['re']);
same('@_ aliases',
     'my $x = 1; my $y = 2; @_ = ($x, 5); &main::strfy; &main::alias($y);
      "$x $y $_[0]"',
     typed => { '$y' => '' }, is => ['1 2! s1']);
same('local on an element',
     'my @a = (1, 2, 3); my $s = 0; { local $a[0] = "x"; $s = "@a" } "$s @a"',
     typed => { '@a' => '' }, is => ['x 2 3 1 2 3']);
same('our and local',
     'our $g = 1; my $x = $g; { local $g = "str"; $x = $g } my $y = 2; $y = $g; "$x $y"',
     typed => { '$x' => '', '$y' => '' }, is => ['str 1']);

# ---- closures and evals ----

same('a closure',
     'my $x = 1; my $y = 1; my $c = sub { $x = "s$x" }; $x = $x + 1; $c->();
      my $z = $y + 1; "$x $z"',
     typed => { '$x' => '', '$y' => 'int' }, is => ['s2 2']);
same('a closure which only reads',
     'my $x = 1; my $c = sub { $x + 1 }; $x = 5; $c->()',
     typed => { '$x' => '' }, is => [6]);
same('a nested closure',
     'my $x = 1; my $c = sub { my $t = 2; sub { $x .= "c"; $t = "t$t"; $t } };
      my $r = $c->()->(); "$x $r"',
     typed => { '$x' => '', '$t' => '' }, is => ['1c t2']);
same('a signal handler',
     'my $c = 0; local $SIG{__WARN__} = sub { $c = "w$c" }; warn "a\n"; $c',
     typed => { '$c' => '' }, is => ['w0']);
same('a string eval',
     'my $x = 1; my $y = 2; eval q($x = "s$y"); "$x $y"',
     trace => qr/not inferred: string eval/, is => ['s2 2']);
same('a string eval in an inner sub',
     'my $x = 1; my $c = sub { eval q($x = "e") }; $c->(); $x',
     trace => qr/not inferred: string eval/, is => ['e']);
same('an eval block',
     'my $n = 0; eval { $n = 5; die "x\n" if $_[0]; $n = 6 };
      my $m = $n > 5 ? 1 : 0; "$n $m $@"',
     args => [1], typed => { '$n' => 'int' }, is => ["5 0 x\n"]);
same('goto',
     'my $x = 1; my $n = 0; L: $n++; $x = $x * 2; goto L if $n < 3; "$x $n"',
     trace => qr/not inferred: goto/, is => ['8 3']);
same('last, next and redo',
     'my $s = 0; my $c = 0;
      OUTER: for my $i (1 .. 10) { for my $j (1 .. 10) {
        next OUTER if $j > $i; last OUTER if $i > 5; $s = $i * $j; $c++ } }
      "$s $c"',
     typed => { '$s' => 'int', '$i' => 'int', '$j' => 'int' }, is => ['25 15']);
same('die in a loop',
     'my $l = 0; eval { for my $i (1 .. 10) { $l = $i; die "stop\n" if $i > 3 } };
      "$l $@"',
     typed => { '$l' => 'int' }, is => ["4 stop\n"]);

# ---- overloading ----

same('overloaded arguments',
     'my $v = $_[0]; my $w = $v * 2; my $x = $w + 1; my $c = $w < 3 ? "lt" : "ge";
      my $n = -$x; my $e = $v == 1 ? "eq" : "ne"; my $s = $v eq "x" ? "seq" : "sne";
      "$w $x $c $n $e $s"',
     args => [ Ov->new("v") ],
     typed => { '$v' => '', '$w' => '', '$x' => '' },
     noops => qr/\b(?:int|num)_|\bstr_(?!sassign)/,
     is => ['(v*2) ((v*2)+1) lt -((v*2)+1) ne seq']);
same('an overloaded object',
     'my $o = Ov->new("o"); my $x = $o + 1; my $y = $x; $y++; my $i = 1;
      my $z = $i + $o; "$x $y $z"',
     typed => { '$x' => '', '$y' => '', '$z' => '' },
     is => ['(o+1) (o+1)+ (o+1)']);
same('overloaded elements',
     'my @a = (1, 2); $a[0] = Ov->new("e"); my $s = $a[0] + $a[1]; "$s"',
     typed => { '@a' => '' }, is => ['(e+2)']);
same('a blessed loop bound',
     'my $n = $_[0]; my $c = 0; for (my $i = 0; $i < $n; $i++) { $c++; last if $c > 3 }
      $c',
     args => [ Ov->new("n") ], typed => { '$i' => '' }, is => [4]);

# ---- lvalues ----

same('list assignment',
     'my $x = 1; my $y = 2; ($x, $y) = ($y, "s"); my ($p, $q) = (1, "q");
      "$x $y $p $q"',
     typed => { '$x' => '', '$y' => '' }, is => ['2 s 1 q']);
same('list assignment in a condition',
     'my $x = 1; my $n = 0; $n++ while (($x) = splice(@_, 0, 1)) && $n < 9;
      defined $x ? $x : "undef"',
     args => [ "a", 2.5 ], typed => { '$x' => '' }, is => ['undef']);
same('modifying ops',
     'my $s = "abc"; chop($s); my $t = "abc\n"; chomp($t); my $u = "abc";
      $u =~ s/b/1/; (my $v = $u) =~ tr/a-c/A-C/; my $w = "abc";
      substr($w, 0, 1) = "X"; my $x = "abc"; substr($x, 1, 1, 7);
      my $y = ""; vec($y, 0, 8) = 65; "$s $t $u $v $w $x $y"',
     is => ['ab abc a1c A1C Xbc a7c A']);
same('assignment ops',
     'my $n = 1; $n .= "2"; my $m = 0; $m ||= "s"; my $o; $o //= 2.5;
      my $p = 3; $p x= 2; my $q = 1; $q &&= "t"; my $r = 7; $r **= 2;
      my $i = 9; $i /= 2; my $j = 9; $j %= 4; my $k = 1; $k <<= 3;
      "$n $m $o $p $q $r $i $j $k"',
     typed => { '$n' => '', '$m' => '', '$o' => '', '$p' => '', '$q' => '',
                '$i' => '' },
     is => ['12 s 2.5 33 t 49 4.5 1 8']);
same('read into a lexical',
     'my $buf = ""; my $data = "abcdef"; open(my $fh, "<", \$data) or die;
      read($fh, $buf, 2); my $l = <$fh>; close $fh; "$buf $l"',
     typed => { '$buf' => '', '$l' => '' }, is => ['ab cdef']);
same('a format which is not constant',
     'my $f = "%d-%s"; my $x = 5; my $y = 6; my $r = sprintf($f, $x, $y);
      my $s = sprintf("%d-%s", $x, $y); "$r $s"',
     typed => { '$x' => '', '$y' => '' }, is => ['5-6 5-6']);
same('a constant format',
     'my $x = 5; my $y = 6; $y = $x - 1; my $s = sprintf("%d-%s %%n", $x, $y); $s',
     typed => { '$x' => 'int', '$y' => 'int' }, is => ['5-4 %n']);
same('state',
     'use feature "state"; state $c = 0; state $s; $s .= "a"; $c++; "$c $s"',
     typed => { '$c' => '', '$s' => '' }, is => ['1 a']);
same('signatures',
     'my $f = sub ($x, $y = 2) { my $n = 1; $n = 2 if $x > $y; $x++; "$n $x $y" };
      $f->(5) . " " . $f->("3", 4.5)',
     typed => { '$x' => '', '$y' => '' }, is => ['2 6 2 1 4 4.5']);
same('wantarray and returns',
     'my $f = sub { my $n = 3; my $s = "s"; return wantarray ? ($n, $s) : $n };
      my @l = $f->(); my $c = $f->(); my $d = 0; $d = $c + 1; "@l $c $d"',
     typed => { '$n' => 'int' }, is => ['3 s 3 4']);
same('the return value is modified by the caller',
     'my $f = sub { my $n = 3; $n }; my $g = sub { my $n = 4; return $n };
      my $s = 0; $_++ for $f->(), $g->(); for my $e ($f->()) { $e = "x"; $s = $e }
      $s . $f->() . $g->()',
     is => ['x34']);
same('lexical subs',
     'use feature "lexical_subs"; no warnings;
      my $x = 1; my sub inc { $x = "s$x" } my $y = 2; my sub two { my $t = 2; $t = $t * $_[0]; $t }
      inc(); my $z = two($y); "$x $z"',
     typed => { '$x' => '' }, is => ['s1 4']);

# ---- whole programs ----

same_prog('file scoped lexicals of named subs',
          'my $x = 1; my $y = 2; my $z = 0; my $w = 0;
           sub setx { $x = "s$x" } sub gety { $y }
           setx(); $z = gety() + 1; $w = $z > 2 ? 1 : 0; print "$x $y $z $w\n";',
          typed => { '$x' => '', '$y' => '', '$z' => '', '$w' => 'int' },
          trace => qr/captured by an inner sub/, is => "s1 2 3 1\n");
same_prog('set in BEGIN',
          'my $x = 1; my $y; BEGIN { $y = "begin" } my $n = 2;
           $n = $x + 1; print defined $y ? $y : "undef", " $n\n";',
          typed => { '$y' => '', '$n' => 'int' }, is => "begin 2\n");
same_prog('use sets a lexical',
          'my $c = 1; use constant C => 5; my @l; BEGIN { @l = (1, "b") }
           my $d = 0; $d = $c + C; print "$d @l\n";',
          typed => { '@l' => '', '$d' => 'int' }, is => "6 1 b\n");
same_prog('recursion',
          'sub fib { my $n = $_[0]; my $r = 1; $r = fib($n - 1) + fib($n - 2) if $n > 1; $r }
           sub count { my $n = shift; my $d = 0; $d = $n - 1; return $n > 0 ? count($d) + 1 : 0 }
           print fib(15), " ", count(50), "\n";',
          typed => { '$d' => '' }, is => "987 50\n");
same_prog('a typed lexical in a recursion',
          'sub depth { my $l = $_[0]; my $max = 30; my $c = 0;
             for (my $i = 0; $i < $max; $i++) { $c = $i }
             my $r = $l < 5 ? depth($l + 1) : 0; return $c + $r }
           print depth(0), "\n";',
          typed => { '$c' => 'int', '$i' => 'int' }, is => "174\n");
same_prog('strict vars errors',
          'my $x = 1; $y = $x + 1; print "not reached\n";',
          use => 'use strict; use types::infer;');
same_prog('runtime errors',
          'my $x = 5; my $y = 0; my $z = 1; $z = $x % $y; print "not reached\n";');
same_prog('warnings',
          'use warnings; my $x; my $s = "abc"; my $n = 0; $n = $x + 1;
           my $m = $s + 1; my $u; my $l = length($u); my $t = $s . $u;
           print "$n $m ", defined $l ? $l : "undef", " $t\n";');
same_prog('declared types are kept',
          'my int $i = 1; my num $n = 1.5; my str $s = "s"; my $j = 2;
           my $k = 0; $k = $i + $j; $n = $n * 2.5; print "$i $n $s $k\n";',
          typed => { '$j' => 'int' }, trace => qr/declared type/,
          is => "1 3.75 s 3\n");
same_prog('no types::infer in a block',
          'my $x = 1; { no types::infer; my $y = 2; $x = $y + 1 } my $z = 3;
           $z = $x - 1; print "$x $z\n";',
          typed => { '$y' => '', '$z' => 'int' }, is => "3 2\n");
same_prog('use types::infer in a block only',
          'my $x = 1; { use types::infer; my $y = 2; $y = $x + 1; $x = $y }
           print "$x\n";',
          use => 'no types::infer;', typed => { '$x' => '' }, is => "2\n");
same_prog('a sub without the pragma',
          'my $r = 0; { no types::infer; sub plain { my $n = 5; $n = $n * 2; $n } }
           sub inferred { my $n = 5; my $m = 0; $m = $n * 2; $m }
           $r = plain() + inferred(); print "$r\n";',
          typed => { '$m' => 'int' }, is => "20\n");

# ---- threads ----

SKIP: {
    require Config;
    skip "no threads", 3 unless $Config::Config{useithreads};
    require threads;
    my $code = 'my @a = (1, 2, 3); my $s = 0;
                for my $i (0 .. $#a) { $s = $a[$i] if $a[$i] > $s }
                my $x = 2.5; $x = sqrt($x) * 0.5; push @a, 7; "$s $x @a"';
    my ($sub, $trace) = compile($code, 'use types::infer;');
    my $here = $sub->();
    is(threads->create($sub)->join, $here, 'a sub with native types in a thread');
    # the inferer of the new interpreter
    my ($there, $ttrace) = threads->create({ context => 'list' }, sub {
        my ($tsub, $ttrace) = compile($code, 'use types::infer;');
        return ($tsub->(), $ttrace);
    })->join;
    is($there, $here, 'compiled in a thread');
    is($ttrace, $trace, 'with the same types');
}

done_testing;

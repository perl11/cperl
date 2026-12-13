#!./perl

# This file is for concatenation tests that require test.pl.
#
# t/opbasic/concat.t cannot use test.pl as
# it needs to avoid using concatenation in
# its ok() function.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

plan 33;

SKIP: {
skip("no encoding pragma in EBCDIC", 1) if $::IS_EBCDIC;
skip_if_miniperl("no dynamic loading on miniperl, no Encode", 1);
fresh_perl_is <<'end', "ok\n", {},
    no warnings 'deprecated';
    use encoding 'utf8';
    map { "a" . $a } ((1)x5000);
    print "ok\n";
end
 "concat does not lose its stack pointer after utf8 upgrade [perl #78674]";
}

# This test is in the file because overload.pm uses concatenation.
{ package o; use overload '""' => sub { $_[0][0] } }
$x = bless[chr 256],o::;
"$x";
$x->[0] = "\xff";
$x.= chr 257;
$x.= chr 257;
is $x, "\xff\x{101}\x{101}", '.= is not confused by changing utf8ness';

# RT #132385
# in multiconcat, each const TEMP used for overloading should be distinct

package RT132385 {
    my @a;
    use overload '.' => sub { push @a, \$_[1]; $_[0] };
    my $o = bless [];
    my $x = $o . "A" . $o . 'B';
    ::is "${$a[0]}${$a[2]}", "AB", "RT #132385";
}



# Ops should not share the same TARG between recursion levels.  This may
# affect other ops, too, but concat seems more susceptible to this than
# others, since it can call itself recursively.  (Where else would I put
# this test, anyway?)
fresh_perl_is <<'end', "tmp\ntmp\n", {},
 sub canonpath {
     my ($path) = @_;
     my $node = '';
     $path =~ s|/\z||;
     return "$node$path";
 }
 
 {
  package Path::Class::Dir;
  use overload q[""] => sub { ::canonpath("tmp") };
 }
 
 print canonpath("tmp"), "\n";
 print canonpath(bless {},"Path::Class::Dir"), "\n";
end
 "recursive concat does not share TARGs";

# don't include the assign as part of the multiconcat if the target
# includes 'local'. This used to screw up on magic vars because the
# 'local $~' was done (thus emptying the var) before multiconcat was
# called.


{
    local $~ = 'FOO';
    my $s;
    {
        local $~ = "$~X";
        $s = $~;
    }
    is($s, 'FOOX', 'local $magic_var = "...."');
}

# [perl #101640] "$a$b$c" returns the result of the concat overloading,
# also when assigned to a lexical: $lex = "$a$b$c" stringified it
package RT101640 {
    use feature 'state';
    use overload q/""/ => sub { join "", @{$_[0]} },
                 q/./  => sub { my ($s, $o, $swap) = @_;
                                bless [$swap ? ($o, @$s) : (@$s, $o)] };
    my $o = bless ["o"];
    my ($a, $b) = ("a", "b");
    our ($pkg, %h);
    for my $t (
        [ 'my $x = "A $o B"; $x',            'A o B'  ],
        [ 'my $x; $x = "A $o B"; $x',        'A o B'  ],
        [ 'my $x; $x = "A $o"; $x',          'A o'    ],
        [ 'my $x; $x = "$o$a$b"; $x',        'oab'    ],
        [ 'my $x; $x = "$a-$b$o"; $x',       'a-bo'   ],
        [ '$pkg = "A $o B"; $pkg',           'A o B'  ],
        [ '$h{x} = "A $o B"; $h{x}',         'A o B'  ],
        [ 'my $x = "p"; $x .= "A $o B"; $x', 'pA o B' ],
        [ 'state $x = "A $o B"; $x',         'A o B'  ],
    ) {
        my ($code, $exp) = @$t;
        my $x = eval $code or die $@;
        ::is(ref $x, __PACKAGE__, "$code: object [perl #101640]");
        ::is("$x", $exp, "$code: value");
    }
    my $x;
    $x = "$o";
    ::is(ref \$x, 'SCALAR', '$lex = "$o" stringifies');
    # a new object for each iteration
    my @r;
    for my $i (1..3) { my $y; $y = "A$o$i"; push @r, $y }
    ::is(join(",", map ref, @r), join(",", (__PACKAGE__) x 3),
         '$lex = "A$o$i" in a loop: objects');
    ::is("@r", "Ao1 Ao2 Ao3", '$lex = "A$o$i" in a loop: values');
}

# without multiconcat
SKIP: {
skip("no encoding pragma in EBCDIC", 1) if $::IS_EBCDIC;
skip_if_miniperl("no dynamic loading on miniperl, no Encode", 1);
fresh_perl_is <<'end', "RT101640 RT101640 RT101640\n", {},
    package RT101640;
    use overload q/""/ => sub { join "", @{$_[0]} },
                 q/./  => sub { my ($s, $o, $swap) = @_;
                                bless [$swap ? ($o, @$s) : (@$s, $o)] };
    no warnings 'deprecated';
    use encoding 'latin1', STDIN => undef, STDOUT => undef;
    my $o = bless ["o"];
    my $x; $x = "A $o B";
    my $y = "A $o B";
    my $z; $z = "A $o";
    print join(" ", ref $x, ref $y, ref $z), "\n";
end
 '$lex = "A $o B" under use encoding: object [perl #101640]';
}

# [perl #49594] a qq string without interpolation is a constant, also
# with escapes. Keep the object returned by an overload::constant q
# handler.
package RT49594 {
    use overload q/""/ => sub { "str(${$_[0]})" };
    my ($v1, $v2, $v3, $v4, $j);
    {
        BEGIN { overload::constant(q => sub { my $s = $_[1]; bless \$s }) }
        $v1 = "foo";
        $v2 = "foo\tbar";
        $v3 = "\x41";
        $v4 = qq{a\n};
        $j  = join "-", "x\ty";
    }
    ::is(ref $v1, __PACKAGE__, '"foo" with a q constant handler');
    ::is(ref $v2, __PACKAGE__, '"foo\tbar" with a q constant handler');
    ::is(ref $v3, __PACKAGE__, '"\x41" with a q constant handler');
    ::is(ref $v4, __PACKAGE__, 'qq{a\n} with a q constant handler');
    ::is("$v2", "str(foo\tbar)", '"foo\tbar" with a q constant handler: value');
    ::is(ref \$j, 'SCALAR', 'join($sep, "x\ty") with a q constant handler stringifies');
}

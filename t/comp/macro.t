#!./perl
# cperl macros, ported from roast S06-macros and the perl11-p2
# test/p5/macro-*.p2 tests. The perl6 specific tests, AST introspection, the
# AST matcher of perl11-p2, and :circumfix are not supported.

BEGIN {
    chdir 't' if -d 't';
    @INC = qw(. ../lib);
}

BEGIN { # use experimental 'macros'; use feature 'state'; t/comp has no use
    $^H |= 0x1c000000; # the custom feature bundle
    $^H{feature_macros} = $^H{feature_state} = 1;
}
print "1..54\n";

my $test = 0;
sub ok {
    my ($ok, $name) = @_;
    $test++;
    print $ok ? "ok $test - $name\n" : "not ok $test - $name\n";
    $ok;
}
sub is {
    my ($got, $want, $name) = @_;
    my $ok = ok(defined $got && $got eq $want, $name);
    print "# got '", $got // 'undef', "', expected '$want'\n" unless $ok;
    $ok;
}
sub like {
    my ($got, $re, $name) = @_;
    my $ok = ok($got =~ $re, $name);
    print "# got '$got', expected $re\n" unless $ok;
    $ok;
}

{   # the expansion of a macro, compiled once, runs many times
    macro checkpoint {
        state $n;
        my $i = ++$n;
        quasi { "checkpoint $i" }
    }
    is checkpoint, "checkpoint 1", "macro expanded at compile-time";
    my @c = map { checkpoint } 0..1;
    is "@c", "checkpoint 2 checkpoint 2", "expanded once, run twice";
}

{
    sub LOGGING () { 1 }
    my $log = "";
    macro LOG($message) {
        if (LOGGING) {
            quasi { $log .= `$message` };
        }
    }
    LOG("logged");
    is $log, "logged", "macro with a condition";
}

{
    macro moo() {
        my $x = "inside macro";
        return quasi { $x };
    }
    my $x = "outside macro";
    is moo(), "inside macro", "the lexicals of the macro are captured";
}

{   # macro called like a sub
    my $macro_visits;

    macro dasher() {
        $macro_visits++;
        quasi {}
    }

    dasher();
    is $macro_visits, 2, "calls to macro are at parse time";
    dasher();

    my $total_args;
    macro dancer($a, $b?) {
        $total_args++ if defined $a;
        $total_args++ if defined $b;
        quasi {}
    }

    dancer(17);
    is $total_args, 3, "macro call with arguments works";
    dancer(15, 10);
}

{   # macro called like a list prefix
    my $macro_visits;

    macro prancer() {
        $macro_visits++;
        quasi {}
    }

    prancer;
    is $macro_visits, 2, "macro calls without parens work";
    prancer;

    my $total_args;
    macro vixen($a, $b?) {
        $total_args++ if defined $a;
        $total_args++ if defined $b;
        quasi {}
    }

    vixen 17;
    is $total_args, 3, "macro call with arguments works";
    vixen 15, 10;
}

{
    macro comet :infix ($rhs, $lhs) {
        quasi { "comet!" }
    }

    my $result = 1 comet 2;
    is $result, "comet!", "can define an entirely new operator";
}

{
    macro '+' :infix ($rhs, $lhs) {
        quasi { "chickpeas" }
    }

    my $result = "grasshopper" + "motor oil";
    is $result, "chickpeas", "can shadow an existing operator";
}
is 1 + 2, 3, "the shadowed operator is lexical";

{
    macro cupid {
        my $a = "I'm cupid!";
        quasi { $a }
    }

    my $result = cupid;
    is $result, "I'm cupid!", "lexical lookup from quasi to macro works";
}

{
    my $counter = 0;

    macro donner {
        quasi { ++$counter }
    }

    is donner, 1, "lexical lookup from quasi to outside macro works";
    is donner, 2, "...twice";
}

{
    macro blitzen($param) {
        quasi { $param }
    }

    is blitzen("onwards"), "onwards",
        "lexical lookup from quasi to macro params works";
}

{
    macro id($param) { $param };
    is id('x'), 'x', 'macro can return its param';
}

{
    macro funny_nil { quasi { } }
    my @r = (funny_nil());
    is scalar(@r), 0, 'an empty quasi turns into no code';
}

{   # RT #115500
    macro rt115500v1() {
        my $q1 = quasi { 6 };
        my $q2 = quasi { 6 * 10 };
        quasi { `$q1` + `$q2` }
    };
    is rt115500v1(), 66,
        'addition of two quasis with arithmetical expressions works (1)';
    macro rt115500v2() {
        my $q1 = quasi { 5 + 1 };
        my $q2 = quasi { 6 * 10 };
        quasi { `$q1` + `$q2` }
    };
    is rt115500v2(), 66,
        'addition of two quasis with arithmetical expressions works (2)';
}

{   # simplest possible unquote splicing
    my $unquote_splicings;
    BEGIN { $unquote_splicings = 0 };

    macro planck($x) {
        quasi { `$unquote_splicings++; $x` }
    }

    planck "length";
    is $unquote_splicings, 1, "spliced code runs at parse time";
}

{   # building an AST from smaller ones
    macro bohr() {
        my $q1 = quasi { 6 };
        my $q2 = quasi { 6 * 10 };
        my $q3 = quasi { 100 + 200 + 300 };
        quasi { `$q1` + `$q2` + `$q3` }
    }

    is bohr(), 666, "building quasis from smaller quasis works";
}

{   # building an AST incrementally
    macro einstein() {
        my $q = quasi { 2 };
        $q = quasi { 1 + `$q` };
        $q = quasi { 1 + `$q` };
        $q;
    }

    is einstein(), 4, "can build ASTs incrementally";
}

{   # building an AST incrementally in a for loop
    macro podolsky() {
        my $q = quasi { 2 };
        $q = quasi { 1 + `$q` } for 0..1;
        $q;
    }

    is podolsky(), 4, "can build ASTs in a for loop";
}

{   # using the mainline context from an unquote
    macro rosen($code) {
        my $paradox = "this shouldn't happen";
        quasi {
            `$code`->();
        }
    }

    my $paradox = "EPR";
    is rosen(sub { $paradox }), "EPR", "unquotes retain their lexical context";
}

{   # unquotes of plain values are spliced as literals, but no references
    macro bohm() { quasi { `"not an AST"` } }
    is bohm(), "not an AST", "a string is spliced as literal";
    eval 'macro heisenberg() { quasi { `[]` } }; heisenberg()';
    like $@, qr/^Can't splice a reference into a quasi/,
        "a reference can not be spliced";
}

{   # RT #122746
    macro '!!' :postfix ($o) {
        quasi {
            die "Null check failed\n" unless defined `$o`;
            `$o`;
        }
    };
    my $cookies;
    eval { $cookies!!; };
    is $@, "Null check failed\n", "postfix macro";
    $cookies = 5;
    is eval { $cookies!! }, 5, "postfix macro uses its arg twice";
}

# Tests for macros which return quasi but do not do splicing

macro four () { quasi { 2+2 } }
is(four, 4, "macro returning quasi");

{
    my $s;
    macro hi () { quasi :COMPILING { "hello $s" } }

    $s="world";
    is(hi(),"hello world","macros can bind in caller's lexical env");

    $s="paradise";
    is(hi(),"hello paradise","macros but it's a binding only");
}

{
    my $x;
    macro noop ()  { $x = "Nothing happened"; quasi { } }
    noop();

    is($x,"Nothing happened", "Macros can return noops");
}

{
    macro hygienic ($ast) {
        my $x = 3;
        quasi { $x + `$ast` }
    }
    my $x = 4;
    is hygienic($x), 7, 'lexical vars in macros are not visible to the AST vars';
}

{
    macro greeting ($who) {
        my $hi = "hello";
        quasi { "$hi, " . `$who` }
    }
    is greeting("world"), "hello, world", "captured lexical in a string";
}

# perl11-p2 test/p5/macro-infix.p2, macro-infix2.p2 and macro-userop.p2

{
    macro '*' :infix ($l, $r) { quasi { `$l` + `$r` } }
    is 3 * 4, 7, "infix macro for a builtin operator";
    is 9 - 4, 5, "other operators unchanged";
    is 2 * 5 - 1, 6, "with precedence";
}
is 3 * 4, 12, "infix macro out of scope";

{
    macro '.' :infix ($l, $r) { quasi { `$l` . "-" . `$r` } }
    macro '==' :infix ($l, $r) { quasi { "same" } }
    macro '<' :infix ($l, $r) { quasi { "less" } }
    is "a" . "b", "a-b",
        "infix macro for the string operator, not in its own expansion";
    is 1 == 2, "same", "infix macro for ==";
    is 1 < 2, "less", "infix macro for <";
    is 3 > 2 ? "gt" : "le", "gt", "other comparisons unchanged";
    is 1 <= 2 <= 3 ? "ok" : "not", "ok",
        "chained comparison without a macro";
    eval '1 < 2 < 3';
    like $@, qr/^Can't use an infix macro for numeric lt \(<\) in a chained comparison/,
        "no infix macro in a chained comparison";
}

{
    macro '!!' :prefix ($o) { quasi { "pre(" . `$o` . ")" } }
    macro '??' :postfix ($o) { quasi { "post(" . `$o` . ")" } }
    macro comet :infix ($l, $r) { quasi { `$l` . "<>" . `$r` } }
    is !! "a", "pre(a)", "prefix user operator";
    is "b" ??, "post(b)", "postfix user operator";
    is "x" comet "y", "x<>y", "infix user operator word";
    is 1 + 2, 3, "builtin operators unchanged";
}

# cperl specific

{
    macro sq($x) { quasi { `$x` * `$x` } }
    is sq(sq(2)), 16, "nested macro calls";
    is eval('sq(5)'), 25, "macro call in a string eval";
    my @a = (2, 3);
    is sq(shift @a), 6, "an arg used twice is evaluated twice";

    macro boom() { die "kaputt\n" }
    eval 'boom()';
    is $@, "macro boom failed: kaputt\n", "a dying macro";
    macro again() { quasi { again() } }
    eval 'again()';
    like $@, qr/^Recursive macro again/, "a macro is not expanded in itself";
    eval 'macro around :circumfix ($a) { quasi { 1 } }';
    like $@, qr/^macro :circumfix is not supported/, ":circumfix";
}

#!./perl

# The contiguous op layout, -Duseoplinear (PERL_OP_LINEAR): the ops of a
# sub are copied into one op slab in execution order. The layout tests
# need it, the others check that the relocated ops still work.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_without_dynamic_extension('B');
}

use strict;
use warnings;
use Config;
use B ();

my $linear = ($Config{useoplinear} || '') eq 'define'
    && !(defined $ENV{PERL_OP_LINEAR} && $ENV{PERL_OP_LINEAR} =~ /^0/);
my $debugging = $Config{ccflags} =~ /-DDEBUGGING\b/;

# the ops of the op_next chain from the start, until a seen op
sub exec_chain {
    my $op = shift;
    my (@ops, %seen);
    while ($$op && !$seen{$$op}++) {
        push @ops, $op;
        $op = $op->next;
    }
    @ops;
}

# all ops of the tree
sub tree_ops {
    my $op = shift;
    my @ops = ($op);
    if ($op->flags & B::OPf_KIDS) {
        for (my $kid = $op->first; $$kid; $kid = $kid->sibling) {
            push @ops, tree_ops($kid);
        }
    }
    @ops;
}

# The op_next chain from the start is sequential in memory, the ops are
# adjacent, and the whole tree is in one block
sub check_layout {
    my ($start, $root, $name) = @_;
    SKIP: {
        skip "no -Duseoplinear", 3 unless $linear;
        my @chain = exec_chain($start);
        my $bad = 0;
        for my $i (1 .. $#chain) {
            my $d = ${$chain[$i]} - ${$chain[$i-1]};
            $bad++ if $d <= 0 || $d > 256;
        }
        is($bad, 0, "$name: the op_next chain of "
                     . scalar(@chain) . " ops is sequential");
        my @tree = tree_ops($root);
        my @addr = sort { $a <=> $b } map $$_, @tree;
        cmp_ok($addr[-1] - $addr[0], '<', 256 * @tree,
               "$name: the ".scalar(@tree)." ops of the tree are in one block");
        cmp_ok(${$chain[0]}, '<=', $addr[0] + 256,
               "$name: the start is at the beginning");
    }
}

sub check_cv {
    my ($cv, $name) = @_;
    my $b = B::svref_2object($cv);
    check_layout($b->START, $b->ROOT, $name);
}

# a sub with branches and loops
sub loops {
    my ($n) = @_;
    my $s = 0;
    for my $i (1 .. $n) {
        next if $i % 3 == 0;
        $s += $i;
        last if $s > 1000;
    }
    my $j = 0;
    while ($j < $n) { $j += 2 }
    $s = $s > 100 ? $s - 1 : $s + 1;
    return $s + $j;
}
is(loops(10), 48, 'loops');
is(loops(100), 1126, 'loops, last');
check_cv(\&loops, 'loops');

check_layout(B::main_start(), B::main_root(), 'main program');

# closures
sub counter {
    my $n = shift;
    return sub { return $n++ };
}
my $c1 = counter(5);
my $c2 = counter(10);
$c1->() for 1..3;
is($c1->(), 8, 'closure 1');
is($c2->(), 10, 'closure 2');
check_cv($c1, 'closure');
{
    my @subs;
    for my $i (1..3) {
        push @subs, sub { my $x = shift; sub { $i * $x * shift } };
    }
    is($subs[2]->(2)->(5), 30, 'nested closures');
}

# string evals: the evals are not linearized, their subs are
{
    my $f = eval 'sub { my $x = shift; $x =~ tr/a-z/A-Z/; $x }';
    is($f->("abc"), "ABC", 'anon sub of a string eval');
    check_cv($f, 'anon sub of a string eval');
    eval 'sub evaled { return join ",", map { $_ * 2 } @_ } 1' or die $@;
    is(evaled(1, 2, 3), "2,4,6", 'named sub of a string eval');
    check_cv(\&evaled, 'named sub of a string eval');
    is(eval 'my $s = 0; $s += $_ for 1..10; $s', 55, 'string eval');
}

# sort blocks
sub by_num { $a <=> $b }
sub sorts {
    my @a = (10, 2, 33, 4);
    my @r = sort { $b <=> $a } @a;
    my @n = sort by_num @a;
    my @s = sort { my $x = $a; my $y = $b; lc($x) cmp lc($y) } qw(b A c);
    join(" ", @r) . "|" . join(" ", @n) . "|" . join(" ", @s);
}
is(sorts(), "33 10 4 2|2 4 10 33|A b c", 'sort blocks');
check_cv(\&sorts, 'sort blocks');

# regex code blocks
our $count;
sub code_blocks {
    my $s = shift;
    my @seen;
    local $count = 0;
    $s =~ /(\w)(?{ push @seen, $1; $count++ })x/;
    my $re = qr/(\d)(?{ $count += $1 })/;
    "a1b2c3" =~ /^(?:\D$re)+$/;
    my $n = 2;
    my $m = "z" x $n;
    use re 'eval';
    my $rt = "zz" =~ /^$m(?{ $count += 100 })$/;
    my $d = "ab" =~ /^(??{ "a" . "b" })$/;
    join(",", @seen) . "|$count|$rt|$d";
}
is(code_blocks("abcx"), "c|107|1|1", 'regex code blocks');
is(code_blocks("abcx"), "c|107|1|1", 'regex code blocks again');
check_cv(\&code_blocks, 'regex code blocks');
{
    my $v = 0;
    my $qr = qr/a(?{ $v++ })/;
    "aaa" =~ /^(?:$qr)+$/;
    is($v, 3, 'qr// with a code block');
    my $x = "b";
    my $rqr = qr/$x(?{ $v += 10 })/;
    "bb" =~ /^$rqr$rqr$/;
    is($v, 23, 'runtime qr// with a code block');
    my @qrs = map { my $i = $_; qr/(?{ $v += $i })$i/ } 1..3;
    "123" =~ /^$qrs[0]$qrs[1]$qrs[2]$/;
    is($v, 29, 'closure qr// with code blocks');
}

# s///e, s///ee
sub subst {
    my $s = "a1b2c3";
    (my $t = $s) =~ s/(\d)/$1 * 2/ge;
    my $u = 'x$y';
    my $y = 5;
    (my $w = '$y') =~ s/(\$y)/$1/ee;
    $s =~ s/(\w)(\d)/my $c = uc $1; "$c" . ($2 + 1)/ge;
    "$t|$w|$s";
}
is(subst(), "a2b4c6|5|A2B3C4", 's///e');
check_cv(\&subst, 's///e');

# m?? and reset, the ?? ops are in a list of the stash
sub once { my @r; for (1..3) { push @r, "x" =~ m?x? ? 1 : 0 } join "", @r }
is(once(), "100", 'm?pat?');
reset;
is(once(), "100", 'm?pat? after reset');

# formats
our ($fa, $fb) = ("left", 42);
format OPLINEAR =
@<<<<< @>>>
$fa,   $fb
.
{
    my $out = '';
    open my $fh, '>', \$out or die;
    my $old = select $fh;
    $~ = 'OPLINEAR';
    write;
    ($fa, $fb) = ("next", 7);
    write;
    select $old;
    close $fh;
    is($out, "left     42\nnext      7\n", 'format');
    check_cv(*OPLINEAR{FORMAT}, 'format');
}

# inlined subs: the guard falls back to the call after a redefinition
sub small { $_[0] + 1 }
sub caller_of_small { my $x = shift; return small($x) * 2 }
is(caller_of_small(3), 8, 'inlined sub');
check_cv(\&caller_of_small, 'caller of an inlined sub');
{
    no warnings 'redefine';
    eval 'sub small { $_[0] + 10 } 1' or die $@;
}
is(caller_of_small(3), 26, 'inlined sub redefined');

# redefinition and undef
sub redef { "one" }
is(redef(), "one", 'sub');
{
    no warnings 'redefine';
    *redef = sub { "two" };
    is(redef(), "two", 'sub redefined by glob assignment');
    eval 'sub redef { "three" } 1' or die $@;
    is(redef(), "three", 'sub redefined by eval');
}
undef &redef;
ok(!defined &redef, 'undef &sub');
ok(!eval { redef(); 1 }, 'call of an undefined sub dies');
{
    no warnings 'redefine';
    eval 'sub redef { "four" } 1' or die $@;
}
is(redef(), "four", 'sub defined again');

# signatures: the call checker reads the relocated signature op
{
    eval q{
        use feature 'signatures';
        no warnings;
        sub sig ($p, $q = 2) { $p * $q }
        1;
    } or die $@;
    is(sig(3), 6, 'signature with default');
    is(eval 'sig(3, 4)', 12, 'signature, compile-time arg check');
    ok(!defined eval 'sig(1, 2, 3); 1', 'too many arguments');
    like($@, qr/Too many arguments/, 'too many arguments error');
}

# goto, labels, redo
sub jumps {
    my $n = 0;
  OUTER: for my $i (1..3) {
        for my $j (1..3) {
            next OUTER if $j == 2;
            $n += $i * $j;
        }
    }
    my $k = 0;
    { $k++; redo if $k < 3 }
    goto END_ if $n;
    $n = -1;
  END_:
    return "$n,$k";
}
is(jumps(), "6,3", 'next LABEL, redo, goto');
sub target { "target:@_" }
sub goto_sub { goto &target }
is(goto_sub(1, 2), "target:1 2", 'goto &sub');

# B::Deparse sees the same optrees, with and without the linear layout
SKIP: {
    skip "no -Duseoplinear", 2 unless $linear;
    my $prog = <<'EOP';
use B::Deparse;
sub f1 { my ($x, $y) = @_; for my $i (1..$x) { $y .= $i if $i & 1 } $y }
sub f2 { my $s = shift; $s =~ s/(\w)/uc $1/ge; my @r = sort { $b cmp $a } split //, $s; "@r" }
sub f3 { my %h = @_; return join ",", map { "$_=$h{$_}" } sort keys %h }
sub f4 { local $_ = shift; /a(?{ 1 })b/ && return 1; while (my $x = shift) { last unless $x } 0 }
my $d = B::Deparse->new;
print $d->coderef2text($_), "\n" for \&f1, \&f2, \&f3, \&f4;
EOP
    my $tmp = tempfile();
    open my $fh, ">", $tmp or die "$tmp: $!";
    print $fh $prog;
    close $fh;
    local $ENV{PERL_OP_LINEAR} = 0;
    my $off = runperl(progfile => $tmp, stderr => 1);
    delete $ENV{PERL_OP_LINEAR};
    my $on = runperl(progfile => $tmp, stderr => 1);
    like($on, qr/^\{/, "B::Deparse works");
    is($on, $off, 'B::Deparse output is the same');
}

# a sub larger than one slab of 64K pointers
{
    my $n = 30000;
    my $code = 'sub big { my $x = 0; ' . ('$x++; ' x $n) . '$x } 1';
    eval $code or die $@;
    is(big(), $n, 'sub larger than one op slab');
}

# the -Dk trace of DEBUGGING perls
SKIP: {
    skip "no -Duseoplinear", 2 unless $linear;
    skip "no DEBUGGING", 2 unless $debugging;
    my $out = runperl(prog => 'sub foo { my $x = shift; $x + 1 } print foo(1)',
                      switches => ['-Dk'], stderr => 1);
    like($out, qr/linear: foo \d+ ops, \d+ executed/, '-Dk: sub linearized');
    like($out, qr/linear: main program \d+ ops/, '-Dk: main linearized');
}

# threads share the relocated optrees
SKIP: {
    skip_if_miniperl("no threads under miniperl", 3);
    skip "no threads", 3 unless $Config{useithreads};
    require threads;
    my $t = threads->create(sub {
        my $c = counter(3);
        $c->();
        my $v = 0;
        "aa" =~ /^(?:a(?{ $v++ }))+$/;
        join ",", $c->(), loops(10), sorts(), $v;
    });
    is($t->join, "4,48,33 10 4 2|2 4 10 33|A b c,2", 'ops in a thread');
    $t = threads->create(sub {
        eval 'sub in_thread { my $s = 0; $s += $_ for @_; $s } 1' or die $@;
        in_thread(1 .. 4);
    });
    is($t->join, 10, 'sub compiled in a thread');
    is(code_blocks("abcx"), "c|107|1|1", 'the parent after the threads');
}

done_testing();

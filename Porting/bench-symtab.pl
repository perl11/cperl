#!/usr/bin/perl
# Benchmark the symbol table of two or more perls, e.g. the stashes and
# the flat symbol table (-Dusesymtabflat, -DPERL_FLAT_SYMTAB) [cperl #127].
#
#   perl Porting/bench-symtab.pl [-r 7] [-o 1000000] [--icount wrapper]
#        ./perl-a ./perl-b ...
#
# Use optimized non-DEBUGGING builds. Every measurement runs in a new
# process of each perl. Reported are the medians of -r runs of the CPU
# time (CLOCK_PROCESS_CPUTIME_ID) of the measured part, in ns per
# operation, and the user-space instructions per operation: the
# instructions of the process minus the ones of the same process
# without the measured part, counted with "perf stat -e instructions:u"
# or with --icount WRAPPER, a program which runs its arguments and prints
# "instructions: N" to stderr, as Porting/icount-valgrind. The times are
# measured without the wrapper. Every case does -o operations (1e6),
# export and compile a tenth of it. Cases:
#   call        Foo::Bar::Baz::f() in a loop, resolved at compile-time
#   var         $A::B::C::D::x in a loop, resolved at compile-time
#   symsub      &{"Foo::Bar::Baz::f"}(), a symbolic sub reference
#   symvar      ${"A::B::C::D::x"}, a symbolic scalar reference
#   symvar1     ${"Foo::x"}, one package level
#   stash       $Foo::Bar::Baz::{f}, an entry of a stash
#   can         $class->can("f"), class "Foo::Bar::Baz"
#   method      $obj->m, inherited over 3 levels of deep classes
#   export      *{"Imp$i::f$j"} = \&{"Exp::f$j"}, as Exporter, new symbols
#   compile     eval 'Foo::Bar::Baz::f(); $A::B::C::D::x', compile and run
#   keys        keys %Many:: of a stash with 1000 symbols, per symbol
#   rss         the RSS growth of 1000 packages with 100 symbols each,
#               in bytes per symbol
#   require     perl -MPOSIX -MData::Dumper -MStorable -e1, ms per run
#   startup     perl -e1, ms per run
use strict;
use warnings;
use Getopt::Long;
use Time::HiRes qw(time);
use File::Basename qw(dirname);

my $runs = 7;
my $nops = 1e6;
my $icount;
GetOptions('r|runs=i' => \$runs, 'o|ops=i' => \$nops, 'icount=s' => \$icount)
  && @ARGV && $nops >= 1000
  or die "usage: $0 [-r runs] [-o ops, min. 1000] [--icount wrapper] perl...\n";
my @perls = @ARGV;
my $perf = !$icount && `perf --version 2>/dev/null` ? 1 : 0;
warn "no instruction counts: neither perf nor --icount\n" unless $perf or $icount;

my $setup = <<'EOS';
no strict; no warnings;
use Time::HiRes qw(clock_gettime CLOCK_PROCESS_CPUTIME_ID);
my ($prep_only, $n) = @ARGV;
my ($t, $ops) = (0, $n);
sub rss { open my $f, '<', '/proc/self/status' or return 0;
          while (<$f>) { return $1 if /^VmRSS:\s+(\d+)/ } 0 }
sub run { my $c = shift; return if $prep_only;
          $t = clock_gettime(CLOCK_PROCESS_CPUTIME_ID); $c->();
          $t = clock_gettime(CLOCK_PROCESS_CPUTIME_ID) - $t }
sub Foo::Bar::Baz::f { 1 }
$A::B::C::D::x = 1;
$Foo::x = 1;
@Deep::Class::L1::ISA = ('Deep::Class::L0');
@Deep::Class::L2::ISA = ('Deep::Class::L1');
@Deep::Class::L3::ISA = ('Deep::Class::L2');
sub Deep::Class::L0::m { 1 }
${"Many::v$_"} = $_ for 1 .. 1000;
EOS

# prep code; the measured part in run { }
my %case = (
    call    => 'my $s = 0; run(sub { $s += Foo::Bar::Baz::f() for 1 .. $n })',
    var     => 'my $s = 0; run(sub { $s += $A::B::C::D::x for 1 .. $n })',
    symsub  => 'my $s = 0; my $f = "Foo::Bar::Baz::f";
                run(sub { $s += &{$f}() for 1 .. $n })',
    symvar  => 'my $s = 0; my $v = "A::B::C::D::x";
                run(sub { $s += ${$v} for 1 .. $n })',
    symvar1 => 'my $s = 0; my $v = "Foo::x";
                run(sub { $s += ${$v} for 1 .. $n })',
    stash   => 'my $s = 0; run(sub { for (1 .. $n) { $s++ if $Foo::Bar::Baz::{f} } })',
    can     => 'my $s = 0; my $c = "Foo::Bar::Baz";
                run(sub { for (1 .. $n) { $s++ if $c->can("f") } })',
    method  => 'my $s = 0; my $o = bless {}, "Deep::Class::L3";
                run(sub { $s += $o->m for 1 .. $n })',
    export  => '$n = int($n / 1000) * 100; $ops = $n; my @f = map { "f$_" } 1 .. 100;
                *{"Exp::$_"} = sub { 1 } for @f;
                run(sub { for my $i (1 .. $n / 100) {
                    *{"Imp${i}::$_"} = \&{"Exp::$_"} for @f } })',
    compile => '$n = int($n / 10); $ops = $n; my $c = q{Foo::Bar::Baz::f(); $A::B::C::D::x};
                run(sub { eval $c for 1 .. $n })',
    keys    => '$n = int($n / 1000); my $s = 0; $ops = $n * 1000;
                run(sub { $s += keys %Many:: for 1 .. $n; for (1 .. $n) { $s++ for keys %Many:: } })',
    rss     => 'my $r0 = rss();
                for my $p (1 .. 1000) { ${"Pkg${p}::Sub::v$_"} = $_ for 1 .. 100 }
                $t = (rss() - $r0) * 1024 / 1e5; $ops = 1',
);
my @cases = qw(call var symsub symvar symvar1 stash can method export compile keys rss);

sub median { my @s = sort { $a <=> $b } @_; $s[$#s / 2] }

sub inc { my $perl = shift;
          -d dirname($perl) . '/lib' ? ('-I' . dirname($perl) . '/lib') : () }

# run perl with the case, returns (cpu seconds per op, instructions, ops),
# the instructions with the wrapper only with $count
sub measure {
    my ($perl, $case, $prep_only, $count) = @_;
    my @cmd = ($perl, inc($perl), '-e', "$setup $case{$case}; print qq{\$t \$ops\\n}",
               $prep_only ? 1 : 0, $nops);
    @cmd = (split(' ', $icount), @cmd) if $icount and $count;
    @cmd = (('perf', 'stat', '-x,', '-e', 'instructions:u'), @cmd) if $perf;
    my $cmd = join ' ', map { my $a = $_; $a =~ s/'/'\\''/g; "'$a'" } @cmd;
    my $out = `$cmd 2>&1`;
    die "$perl $case failed: $out\n" if $?;
    my ($ins) = $out =~ /^instructions: (\d+)/m;
    ($ins) = $out =~ /^(\d+),[^,]*,instructions/m unless defined $ins;
    my ($t, $ops) = $out =~ /^([-\d.e]+) ([\d.e+-]+)$/m;
    return ($t / $ops, $ins, $ops);
}

# ms and instructions of a whole perl run
sub whole {
    my ($perl, @args) = @_;
    my @t;
    for (1 .. $runs) {
        my $t = time;
        system($perl, inc($perl), @args) for 1 .. 10;
        push @t, (time - $t) / 10;
    }
    my $ins;
    if ($perf or $icount) {
        my @cmd = $icount ? (split(' ', $icount), $perl, inc($perl), @args)
          : (('perf', 'stat', '-x,', '-e', 'instructions:u'), $perl, inc($perl), @args);
        my @i;
        for (1 .. ($runs < 3 ? $runs : 3)) {
            my $out = `@cmd 2>&1`;
            my ($in) = $out =~ /instructions: (\d+)/;
            ($in) = $out =~ /^(\d+),[^,]*,instructions/m unless defined $in;
            push @i, $in;
        }
        $ins = median(@i);
    }
    return (median(@t), $ins);
}

my (%cpu, %ins);
for my $case (@cases) {
    for my $perl (@perls) {
        my (@t, @i, $ops);
        for (1 .. $runs) {
            my ($t, $in, $o) = measure($perl, $case, 0);
            push @t, $t;
            $ops = $o;
            if ($case ne 'rss' and ($perf or $icount) and @i < 3) {
                (undef, $in) = measure($perl, $case, 0, 1) if $icount;
                my (undef, $in0) = measure($perl, $case, 1, 1);
                push @i, ($in - $in0) / $ops;
            }
        }
        $cpu{$case}{$perl} = median(@t);
        $ins{$case}{$perl} = @i ? median(@i) : undef;
    }
}
for my $perl (@perls) {
    ($cpu{require}{$perl}, $ins{require}{$perl})
      = whole($perl, '-MPOSIX', '-MData::Dumper', '-MStorable', '-e1');
    ($cpu{startup}{$perl}, $ins{startup}{$perl}) = whole($perl, '-e1');
}

my @names = map { (my $p = $_) =~ s{/perl$}{}; $p =~ s{.*/}{}; $p } @perls;
print "| case | ", join(" | ", map { "$_ ns/op" } @names), " | ",
  join(" | ", map { "$_ instr/op" } @names), " |\n";
print "|---", "|---:" x (2 * @perls), "|\n";
for my $case (@cases, 'require', 'startup') {
    my $whole = $case eq 'require' || $case eq 'startup';
    my $base = $cpu{$case}{$perls[0]};
    my @c = map {
        my $v = $cpu{$case}{$_};
        my $s = $case eq 'rss' ? sprintf("%.0f B", $v)
              : $whole ? sprintf("%.2f ms", $v * 1e3)
              : sprintf("%.1f", $v * 1e9);
        $s .= sprintf(" (%+.0f%%)", ($v - $base) / $base * 100)
          if $_ ne $perls[0] and $base;
        $s } @perls;
    my $ibase = $ins{$case}{$perls[0]};
    my @i = map {
        my $v = $ins{$case}{$_};
        !defined $v ? '-' : do {
            my $s = $whole ? sprintf("%.2fM", $v / 1e6) : sprintf("%.0f", $v);
            $s .= sprintf(" (%+.0f%%)", ($v - $ibase) / $ibase * 100)
              if $_ ne $perls[0] and $ibase;
            $s } } @perls;
    printf "| %s | %s | %s |\n", $case, join(" | ", @c), join(" | ", @i);
}
printf "\nCPU time and user-space instructions per operation, medians of %d runs;"
     . " rss in bytes per symbol, require and startup per run.\n", $runs;

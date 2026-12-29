#!/usr/bin/perl
# Benchmark the hash tables of two or more perls, e.g. the chained and the
# SwissTable hashes (-Dusehashswiss) [cperl #378].
#
#   perl Porting/bench-hash.pl [-n 1000,100000,1000000] [-r 7]
#        [-c insert,churn] [-o 1000000] [--icount wrapper]
#        ./perl-chained ./perl-swiss ...
#
# Use optimized non-DEBUGGING builds. Every measurement runs in a new
# process of each perl. Reported are the medians of -r runs of the CPU
# time (CLOCK_PROCESS_CPUTIME_ID) of the measured part, in ns per
# operation, and the user-space instructions per operation: the
# instructions of the process minus the ones of the same process
# without the measured part. The instructions are counted with
# "perf stat -e instructions:u", or with --icount WRAPPER, a program
# which runs its arguments and prints "instructions: N" to stderr, as
# Porting/icount-valgrind. The times are measured without the wrapper.
# Every case does -o operations (1e6): with fewer keys it is repeated.
# Cases, with n keys "key1" .. "keyN":
#   insert      store n new keys into a new hash (incl. freeing it)
#   hit         fetch the n existing keys
#   miss        exists on n missing keys
#   delete      delete the n keys
#   churn       delete a key and insert a new one, in a hash of n keys
#   iterate     each() over the n keys
#   wordcount   $count{lc $word}++ over the words of the pods, 4 times
#   rss         the growth of the RSS by a hash of n keys, in bytes per key
#   startup     perl -e1, ms and instructions per run
use strict;
use warnings;
use Getopt::Long;
use Time::HiRes qw(time);
use File::Basename qw(dirname);
use Cwd qw(abs_path);

my $sizes = '1000,100000,1000000';
my $runs = 7;
my $nops = 1e6;
my ($icount, $only);
GetOptions('n=s' => \$sizes, 'r|runs=i' => \$runs, 'c|cases=s' => \$only,
           'o|ops=i' => \$nops, 'icount=s' => \$icount)
  && @ARGV or die "usage: $0 [-n sizes] [-r runs] [-c cases] [-o ops] [--icount wrapper] perl...\n";
my @perls = @ARGV;
my @sizes = split /,/, $sizes;
$ENV{BENCH_PODS} = dirname(abs_path($0)) . '/../pod/*.pod';
my $perf = !$icount && `perf --version 2>/dev/null` ? 1 : 0;
warn "no instruction counts: neither perf nor --icount\n" unless $perf or $icount;

my $setup = <<'EOS';
use strict; use Time::HiRes qw(clock_gettime CLOCK_PROCESS_CPUTIME_ID);
my ($n, $prep_only, $nops) = @ARGV;
my $reps = $n < $nops ? int($nops / $n) : 1;
my @k = map { "key$_" } 1 .. $n;
my ($t, $ops) = (0, $n * $reps);
sub rss { open my $f, '<', '/proc/self/status' or return 0;
          while (<$f>) { return $1 if /^VmRSS:\s+(\d+)/ } 0 }
sub run { my $c = shift; return if $prep_only;
          $t = clock_gettime(CLOCK_PROCESS_CPUTIME_ID); $c->();
          $t = clock_gettime(CLOCK_PROCESS_CPUTIME_ID) - $t }
EOS

# prep code; the measured part in run { }
my %case = (
    insert  => 'run(sub { for (1 .. $reps) { my %h; $h{$_} = 1 for @k } })',
    hit     => 'my %h; $h{$_} = 1 for @k; my $s = 0;
                run(sub { for (1 .. $reps) { $s += $h{$_} for @k } })',
    miss    => 'my %h; $h{$_} = 1 for @k; my @m = map { "miss$_" } 1 .. $n; my $s = 0;
                run(sub { for (1 .. $reps) { exists $h{$_} and $s++ for @m } })',
    delete  => 'my @hs = map { my %h; $h{$_} = 1 for @k; \%h } 1 .. $reps;
                run(sub { for my $h (@hs) { delete $h->{$_} for @k } })',
    churn   => 'my %h; $h{$_} = 1 for @k; my @m = map { "miss$_" } 1 .. $n; $ops *= 2;
                run(sub { for (1 .. $reps) {
                  for my $i (0 .. $#k) { delete $h{$k[$i]}; $h{$m[$i]} = 1 }
                  for my $i (0 .. $#k) { delete $h{$m[$i]}; $h{$k[$i]} = 1 } } })',
    iterate => 'my %h; $h{$_} = 1 for @k; my $c = 0;
                run(sub { for (1 .. $reps) { while (my ($k, $v) = each %h) { $c++ } } })',
    wordcount => 'my (@w, %h); for my $f (glob $ENV{BENCH_PODS}) { open my $fh, "<", $f or next;
                  local $/; push @w, split /\W+/, <$fh> } @w = (@w) x 4; $ops = @w;
                run(sub { $h{lc $_}++ for @w })',
    rss     => 'my $r0 = rss(); my %h; $h{$_} = $_ for 1 .. $n;
                $t = (rss() - $r0) * 1024 / $n; $ops = 1',
);
my @cases = qw(insert hit miss delete churn iterate wordcount rss);
if ($only) {
    my %only = map { $_ => 1 } split /,/, $only;
    @cases = grep { $only{$_} } @cases;
}

sub median { my @s = sort { $a <=> $b } @_; $s[$#s / 2] }

# run perl with the case, returns (cpu seconds per op, instructions, ops),
# the instructions with the wrapper only with $count
sub measure {
    my ($perl, $case, $n, $prep_only, $count) = @_;
    # an uninstalled perl needs its lib
    my @inc = -d dirname($perl) . '/lib' ? ('-I' . dirname($perl) . '/lib') : ();
    my @cmd = ($perl, @inc, '-e', "$setup $case{$case}; print qq{\$t \$ops\\n}",
               $n, $prep_only ? 1 : 0, $nops);
    @cmd = (split(' ', $icount), @cmd) if $icount and $count;
    @cmd = (('perf', 'stat', '-x,', '-e', 'instructions:u'), @cmd) if $perf;
    my $cmd = join ' ', map { my $a = $_; $a =~ s/'/'\\''/g; "'$a'" } @cmd;
    my $out = `$cmd 2>&1`;
    die "$perl $case $n failed: $out\n" if $?;
    my ($ins) = $out =~ /^instructions: (\d+)/m;
    ($ins) = $out =~ /^(\d+),[^,]*,instructions/m unless defined $ins;
    my ($t, $ops) = $out =~ /^([-\d.e]+) ([\d.e+-]+)$/m;
    return ($t / $ops, $ins, $ops);
}

my (%cpu, %ins);
for my $case (@cases) {
    for my $n ($case eq 'wordcount' ? (0) : @sizes) {
        for my $perl (@perls) {
            my (@t, @i, $ops);
            for (1 .. $runs) {
                my ($t, $in, $o) = measure($perl, $case, $n || 1000, 0);
                push @t, $t;
                $ops = $o;
                if ($case ne 'rss' and ($perf or $icount) and @i < 3) {
                    (undef, $in) = measure($perl, $case, $n || 1000, 0, 1) if $icount;
                    my (undef, $in0) = measure($perl, $case, $n || 1000, 1, 1);
                    push @i, ($in - $in0) / $ops;
                }
            }
            $cpu{$case}{$n}{$perl} = median(@t);
            $ins{$case}{$n}{$perl} = @i ? median(@i) : undef;
        }
    }
}
for my $perl (@perls) {
    my @t;
    for (1 .. $runs) {
        my $t = time;
        system($perl, '-e1') for 1 .. 20;
        push @t, (time - $t) / 20;
    }
    $cpu{startup}{0}{$perl} = median(@t);
    if ($perf or $icount) {
        my @cmd = $icount ? (split(' ', $icount), $perl, '-e1')
                          : (('perf', 'stat', '-x,', '-e', 'instructions:u'), $perl, '-e1');
        my @i;
        for (1 .. ($runs < 3 ? $runs : 3)) {
            my $out = `@cmd 2>&1`;
            my ($in) = $out =~ /instructions: (\d+)/;
            ($in) = $out =~ /^(\d+),[^,]*,instructions/m unless defined $in;
            push @i, $in;
        }
        $ins{startup}{0}{$perl} = median(@i);
    }
}

my @names = map { (my $p = $_) =~ s{/perl$}{}; $p =~ s{.*/}{}; $p } @perls;
print "| case | keys | ", join(" | ", map { "$_ ns/op" } @names), " | ",
  join(" | ", map { "$_ instr/op" } @names), " |\n";
print "|---|---:", "|---:" x (2 * @perls), "|\n";
for my $case (@cases, 'startup') {
    for my $n (sort { $a <=> $b } keys %{ $cpu{$case} }) {
        my $base = $cpu{$case}{$n}{$perls[0]};
        my @c = map {
            my $v = $cpu{$case}{$n}{$_};
            my $s = $case eq 'rss' ? sprintf("%.0f B", $v)
                  : $case eq 'startup' ? sprintf("%.2f ms", $v * 1e3)
                  : sprintf("%.1f", $v * 1e9);
            $s .= sprintf(" (%+.0f%%)", ($v - $base) / $base * 100)
              if $_ ne $perls[0] and $base;
            $s } @perls;
        my $ibase = $ins{$case}{$n}{$perls[0]};
        my @i = map {
            my $v = $ins{$case}{$n}{$_};
            !defined $v ? '-' : do {
                my $s = $case eq 'startup' ? sprintf("%.2fM", $v / 1e6)
                                           : sprintf("%.0f", $v);
                $s .= sprintf(" (%+.0f%%)", ($v - $ibase) / $ibase * 100)
                  if $_ ne $perls[0] and $ibase;
                $s } } @perls;
        printf "| %s | %s | %s | %s |\n", $case,
          ($case eq 'wordcount' || $case eq 'startup') ? '-' : $n,
          join(" | ", @c), join(" | ", @i);
    }
}
printf "\nCPU time and user-space instructions per operation, medians of %d runs;"
     . " rss in bytes per key, startup per perl -e1. wordcount: the words of %s, 4 times.\n",
  $runs, $ENV{BENCH_PODS};

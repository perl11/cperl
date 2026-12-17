#!/usr/bin/perl
# aggregate OPWALK report lines from stdin (possibly from many runs)
use strict; use warnings;
my (%class, %field, %tot, $sizes);
while (<>) {
    if (/^OPWALK sizeof (.*)/) { $sizes ||= $1; next; }
    if (/^OPWALK nops=(\d+) unslabbed=(\d+)/) { $tot{nops}+=$1; $tot{unslab}+=$2; next; }
    if (/^OPWALK CLASS (\w+) n=(\d+) bytes=(\d+) slotbytes=(\d+)/) {
        $class{$1}[0]+=$2; $class{$1}[1]+=$3; $class{$1}[2]+=$4; next;
    }
    if (/^OPWALK ESC (\w+) (.*)/) {
        my ($w, $rest) = ($1, $2);
        while ($rest =~ /(\w+)=(\d+)/g) {
            my ($k,$v)=($1,$2);
            if ($k eq 'max') { $tot{"esc_${w}_max"} = $v if $v > ($tot{"esc_${w}_max"}//0) }
            else { $tot{"esc_${w}_$k"} += $v }
        }
        next;
    }
    if (/^OPWALK FIELD (\w+) (.*)/) {
        my ($f, $rest) = ($1, $2);
        while ($rest =~ /(\w+)=(-?\d+)/g) {
            my ($k,$v)=($1,$2);
            if ($k eq 'min') { $field{$f}{min}=$v if !defined $field{$f}{min} || $v<$field{$f}{min} }
            elsif ($k eq 'max') { $field{$f}{max}=$v if !defined $field{$f}{max} || $v>$field{$f}{max} }
            else { $field{$f}{$k}+=$v }
        }
    }
}
print "sizeof: $sizes\n" if $sizes;
printf "total ops %d (unslabbed %d)\n", $tot{nops}||0, $tot{unslab}||0;
printf "%-9s %9s %12s %12s\n", 'class', 'n', 'bytes', 'slotbytes';
for (sort { $class{$b}[0] <=> $class{$a}[0] } keys %class) {
    printf "%-9s %9d %12d %12d\n", $_, @{$class{$_}};
}
printf "\n%-14s %9s %6s %6s %6s %7s %7s %7s %7s %7s %7s %7s %7s %7s\n",
  'field','total','null%','unsl%','xchn%','sphys%','schain%','fit8%','fit16%','fit32%','f512%','f128k%','sfit16%','minmax';
for my $f (sort { $field{$b}{total} <=> $field{$a}{total} } keys %field) {
    my $s = $field{$f};
    my $t = $s->{total} or next;
    my $nn = $s->{same_chain} + $s->{cross}; # slabbed-to-slabbed, non-null
    my $pc = sub { $t ? sprintf "%.2f", 100*$_[0]/($_[1]||$t) : 0 };
    printf "%-14s %9d %6s %6s %6s %7s %7s %7s %7s %7s %7s %7s %7s %s/%s\n", $f, $t,
      $pc->($s->{null}), $pc->($s->{src_unslab}+$s->{tgt_unslab}),
      $nn ? $pc->($s->{cross},$nn) : 0,
      $nn ? $pc->($s->{same_phys},$nn) : 0,
      $nn ? $pc->($s->{same_chain},$nn) : 0,
      ($t-$s->{null}) ? $pc->($s->{fit8},$t-$s->{null}) : 0,
      ($t-$s->{null}) ? $pc->($s->{fit16},$t-$s->{null}) : 0,
      ($t-$s->{null}) ? $pc->($s->{fit32},$t-$s->{null}) : 0,
      ($t-$s->{null}) ? $pc->($s->{fit512},$t-$s->{null}) : 0,
      ($t-$s->{null}) ? $pc->($s->{fit128k},$t-$s->{null}) : 0,
      $nn ? $pc->($s->{slotfit16},$nn) : 0,
      $s->{min}//0, $s->{max}//0;
}
for my $w (qw(I8 I16)) {
    next unless exists $tot{"esc_${w}_sum"};
    printf "escapes %-3s: slabs=%d sum=%d maxslab=%d over127=%d over32766=%d global=%d\n",
        $w, map { $tot{"esc_${w}_$_"}//0 } qw(slabs sum max over127 over32766 global);
}

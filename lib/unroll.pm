package unroll;
our $VERSION = "0.01";

sub import {
    delete $^H{'unroll'};
}

sub unimport {
    $^H{'unroll'} = 1;
}

1;
__END__

=head1 NAME

unroll - Perl pragma to disable loop unrolling

=head1 SYNOPSIS

    no unroll;
    for my $i (0..3) { ... }  # not unrolled

    use unroll;               # enable it again

=head1 DESCRIPTION

cperl unrolls small C<foreach> loops at compile-time per default:
loops over a constant integer range or a list of constants with max 8
elements, as C<for my $i (0..3)>, C<for (1, 2, 3)> or C<for my $x
(qw(a b c))>, whose body together with all its copies has max 200 ops
and is simple enough.  The body is then copied for each iteration, with
the uses of the lexical loop variable replaced by the constant value,
and the loop overhead (C<enteriter>, C<iter>, C<unstack>, C<leaveloop>)
is gone.  The semantics of the loop are kept: each iteration gets its
own lexicals, the elements of a list are aliased read-only, and C<$_>
or another global loop variable is restored after the loop.  Loops over
a range with C<$_> or a modified loop variable are not unrolled, as the
copies of the values are slower than the loop.

Not unrolled are loops with C<next>, C<last>, C<redo> or C<goto> in the
body, a label, a C<continue> block, nested loops (the inner loop is
unrolled), C<eval>, closures, C<state> variables, C<given>/C<when>,
sort blocks or regex ops in the body, and loops which are not a
statement on its own, as the last statement of a sub, whose value is
returned.

With C<no unroll> you can disable this lexically, e.g. when a sub called
in the body exits the loop with C<last> (deprecated, "Exiting subroutine
via last"), or to benchmark the difference.

C<perl -Dk> (with a C<-DDEBUGGING> perl) shows the decisions, as
C<unroll: not unrollable: E<lt>reasonE<gt>>.

See L<perlcperl/Unrolled loops>.

=cut

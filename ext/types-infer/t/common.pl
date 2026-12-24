# Helpers for the types::infer tests: compile and run the same code with
# and without the pragma, and compare the results, warnings and errors.
use strict;
use warnings;
use Test::More;
use types::infer ();
use B ();
use Config;

# The native num needs a NV which fits into a pointer: not with long
# doubles, quadmath or 32-bit pointers. Then no lexical is typed as num,
# and the code still has to behave the same.
sub has_num { $Config{nvsize} <= $Config{ptrsize} }

my $pkg = 0;

# Compiles the body of a sub, with the pragma or the given first line.
# Returns the sub and the trace of the inferer.
sub compile {
    my ($code, $use) = @_;
    $pkg++;
    types::infer::trace(1);
    my $sub = eval "package T$pkg; $use\n#line 1 \"code\"\nsub { $code\n}";
    my $err = $@;
    my @trace = types::infer::trace();
    types::infer::trace(0);
    die "compile failed: $err\n$code\n" unless $sub;
    return ($sub, join("\n", @trace));
}

# The return values, the warnings and the error of a call
sub call {
    my ($sub, @args) = @_;
    my @warn;
    local $SIG{__WARN__} = sub { push @warn, $_[0] };
    my @ret = eval { $sub->(@args) };
    return [ [ map { defined $_ ? "$_" : 'undef' } @ret ], \@warn, $@ ];
}

# The names of all ops of a sub
sub ops {
    my $sub = shift;
    my %seen;
    my @todo = (B::svref_2object($sub)->ROOT);
    my @names;
    while (my $op = shift @todo) {
        next if !$$op or $seen{$$op}++;
        push @names, $op->name;
        if ($op->flags & B::OPf_KIDS) {
            for (my $kid = $op->first; $$kid; $kid = $kid->sibling) {
                push @todo, $kid;
            }
        }
        if (ref $op eq 'B::PMOP') {
            my $repl = $op->pmreplroot;
            push @todo, $repl if ref $repl and $repl->isa('B::OP');
        }
    }
    return join(" ", @names);
}

# same($name, $code, %opt): the code, the body of a sub, behaves the same
# with and without the pragma.
#   args  => [ ... ]   the arguments of the calls
#   use   => '...'     instead of "use types::infer;"
#   typed => { '$x' => 'int', '@a' => 'int', '$y' => '' }
#                      the types of the lexicals, '' for none
#   ops   => [ ... ]   the sub with the pragma has these ops
#   noops => qr/.../   and do not match
#   is    => [ ... ]   the return values
#   double => 1        which are only these with a NV as double
# Returns the trace.
sub same {
    my ($name, $code, %opt) = @_;
    my $use = $opt{use} || 'use types::infer;';
    my @args = @{ $opt{args} || [] };
    my ($with, $trace) = compile($code, $use);
    my ($without) = compile($code, 'no types::infer;');
    my $got = call($with, @args);
    my $expect = call($without, @args);
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    my $ok = is_deeply($got, $expect, $name)
        or diag("with the pragma:\n$trace\n", explain($got));
    if ($opt{is} and !$opt{double} || has_num()) {
        is_deeply($got->[0], $opt{is}, "$name: result")
            or diag(explain($got));
    }
    my $names = ops($with);
    if (my $typed = $opt{typed}) {
        for my $var (sort keys %$typed) {
            my $type = $typed->{$var};
            next if $type eq 'num' and !has_num();
            my $what = $var =~ /^\@/ ? 'native array' : 'flow type';
            if ($type) {
                like($trace, qr/^\Q$what $var\E: \{[^}]*\} => \Q$type\E$/m,
                     "$name: $var is $type")
                    or diag($trace);
            }
            else {
                unlike($trace, qr/^\Q$what $var\E: .* => /m,
                       "$name: $var is not typed")
                    or diag($trace);
            }
        }
    }
    for my $op (@{ $opt{ops} || [] }) {
        next if $op =~ /^num_/ and !has_num();
        like($names, qr/\b\Q$op\E\b/, "$name: $op") or diag("$names\n$trace");
    }
    unlike($names, $opt{noops}, "$name: no native ops")
        or diag("$names\n$trace")
        if $opt{noops};
    return $trace;
}

# Evaluates the code as a compilation unit of its own, with its file
# scoped lexicals, subs and BEGIN blocks. Returns its output, warnings
# and error, and the trace.
sub run_prog {
    my ($code, $use) = @_;
    $pkg++;
    my $out = '';
    my @warn;
    open(my $fh, '>', \$out) or die "in-memory file: $!";
    my $old = select($fh);
    types::infer::trace(1);
    {
        local $SIG{__WARN__} = sub { push @warn, $_[0] };
        eval "package T$pkg; $use\n#line 1 \"code\"\n$code\n;1";
    }
    my $err = $@;
    my @trace = types::infer::trace();
    types::infer::trace(0);
    select($old);
    close $fh;
    return ([ $out, \@warn, $err ], join("\n", @trace));
}

# same_prog($name, $code, %opt): a whole program, which prints to the
# default filehandle, behaves the same with and without the pragma.
#   use, typed as for same()
#   is    => '...'     its output
#   trace => qr/.../   the trace matches
# Returns the trace.
sub same_prog {
    my ($name, $code, %opt) = @_;
    my ($got, $trace) = run_prog($code, $opt{use} || 'use types::infer;');
    my ($expect) = run_prog($code, 'no types::infer;');
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    is_deeply($got, $expect, $name)
        or diag("with the pragma:\n$trace\n", explain($got));
    is($got->[0], $opt{is}, "$name: output") if defined $opt{is};
    if (my $typed = $opt{typed}) {
        for my $var (sort keys %$typed) {
            my $type = $typed->{$var};
            next if $type eq 'num' and !has_num();
            my $what = $var =~ /^\@/ ? 'native array' : 'flow type';
            if ($type) {
                like($trace, qr/^\Q$what $var\E: \{[^}]*\} => \Q$type\E$/m,
                     "$name: $var is $type")
                    or diag($trace);
            }
            else {
                unlike($trace, qr/^\Q$what $var\E: .* => /m,
                       "$name: $var is not typed")
                    or diag($trace);
            }
        }
    }
    like($trace, $opt{trace}, "$name: trace") or diag($trace)
        if $opt{trace};
    return $trace;
}

# The output of a script, in a new perl, with its exit code
sub run_script {
    my ($file, @switches) = @_;
    my $inc = join(' ', map { qq("-I$_") } grep { !ref } @INC);
    my $out = `$^X $inc @switches $file 2>&1`;
    return $out . "exit " . ($? >> 8) . "\n";
}

# same_script($name, $file, @args): a script has the same output, errors
# and exit code with -Mtypes::infer.
sub same_script {
    my ($name, $file, @args) = @_;
    my $got = run_script("$file @args", '-Mtypes::infer');
    my $expect = run_script("$file @args");
    local $Test::Builder::Level = $Test::Builder::Level + 1;
    is($got, $expect, $name);
    return $got;
}

1;

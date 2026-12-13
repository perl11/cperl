#!./perl
# This test checks for RT #123878, keeping the die handler still
# disabled into goto'd function. And the other documented
# exceptions to enable dying from a die handler.
#
# perlvar %SIG:
# When a "__DIE__" hook routine returns, the exception processing
# continues as it would have in the absence of the hook,
# unless the hook routine itself exits via a "goto &sub",
# a loop exit, or a "die()".  The "__DIE__" handler is
# explicitly disabled during the call, so that you can
# die from a "__DIE__" handler.

print "1..8\n";

eval {
    sub f1 { die "ok 1\n" }
    $SIG{__DIE__} = \&f1;
    die;
};
print $@;

eval {
    no warnings 'exiting';
    sub loopexit { for (0..2) { next if $_ } }
    $SIG{__DIE__} = \&loopexit;
    die "ok 2\n";
};
print $@;

eval {
    sub foo1 { die "ok 3\n" }
    sub bar1 { foo1() }
    $SIG{__DIE__} = \&bar1;
    die;
};
print $@;

# RT #123878: Deep recursion on subroutine "main::foo2", SEGV
eval {
    sub foo2 { die "ok 4\n" }
    sub bar2 { goto &foo2 }
    $SIG{__DIE__} = \&bar2;
    die;
};
print $@;

# Any assignment to $SIG{__DIE__} in the hook re-armed it
eval {
    sub foo3 { die "ok 5\n" }
    sub bar3 { { local $SIG{__DIE__}; } goto &foo3 }
    $SIG{__DIE__} = \&bar3;
    die;
};
print $@;

eval {
    sub foo4 { die "ok 6\n" }
    sub bar4 { $SIG{__DIE__} = $SIG{__DIE__}; foo4() }
    $SIG{__DIE__} = \&bar4;
    die;
};
print $@;

# The hook is only disabled during its call as hook, not when it is
# called directly.
eval {
    my $called = 0;
    sub hybrid {
        $called++;
        die "$called\n";
    }
    $SIG{__DIE__} = \&hybrid;
    hybrid();
};
print $@ eq "2\n" ? "ok 7\n" : "not ok 7 # \$\@ = $@";

# The hook is enabled again after its call
{
    my $called = 0;
    local $SIG{__DIE__} = sub { $called++; goto &foo2 };
    eval { die "first\n" };
    eval { die "second\n" };
    print $called == 2 && $@ eq "ok 4\n" ? "ok 8\n" : "not ok 8 # $called $@";
}

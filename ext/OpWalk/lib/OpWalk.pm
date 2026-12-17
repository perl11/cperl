package OpWalk;
use strict;
our $VERSION = '0.01';
require XSLoader;
XSLoader::load('OpWalk', $VERSION);

my %seen_stash;
sub walk_stash {
    my ($name) = @_;
    return if $seen_stash{$name}++;
    no strict 'refs';
    my @subs;
    for my $key (keys %{$name}) {
        if ($key =~ /::\z/) {
            walk_stash("$name$key") unless $key eq 'main::';
            next;
        }
        next if $key =~ /[^\w:]/;
        my $cv = eval { *{"$name$key"}{CODE} };
        walk_cv($cv) if $cv;
        my $fmt = eval { *{"$name$key"}{FORMAT} };
        walk_cv($fmt) if $fmt;
    }
}

my $done;
sub run_report {
    return if $done++;
    walk_main();
    walk_stash('main::');
    report();
}

if ($ENV{OPWALK_CHECK}) {
    eval 'CHECK { OpWalk::run_report() }';
} else {
    eval 'END { OpWalk::run_report() }';
}
1;

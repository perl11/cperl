#!perl
# Call checkers (cv_set_call_checker) with ithreads. [cperl #221]
# The checker magic is cloned with each CV: the checker set in one
# interpreter must apply to the clones made after it, must not leak
# into other interpreters, and its ckobj must be owned by the
# interpreter of the CV, also after a join.
use strict;
use warnings;
use Config;
BEGIN {
    unless ($Config{useithreads}) {
        print "1..0 # SKIP needs ithreads\n";
        exit 0;
    }
}
use threads;
use Test::More tests => 13;
use XS::APItest;

our @b = qw(a b);
our @c = qw(a b c);
our $got;
sub foo ($@) { $got = [ @_ ]; "z" }
sub bar (\@$) { }
sub sca ($@) { $got = [ @_ ]; "z" }
sub pro ($@) { $got = [ @_ ]; "z" }

# compile a fresh call to name(@b, @c), run it and describe the args
sub call {
    my $name = shift;
    $got = undef;
    eval "$name(\@b, \@c); 1" or return "died: $@";
    join ",", map { ref $_ ? ref $_ : $_ } @$got;
}

# run the code in a new thread, return its result
sub in_thread { threads->create(shift)->join }

is call("foo"), "2,a,b,c", "default checker: proto (\$@)";

# 1. a checker set before the clone is inherited by the new thread
cv_set_call_checker_lists(\&foo);
cv_set_call_checker_proto(\&pro, \&bar);  # ckobj is another CV
is in_thread(sub { join "|", call("foo"), call("pro") }),
   "a,b,a,b,c|ARRAY,3", "checkers set in the parent apply in the thread";

# 2. a checker set in a thread stays in this thread
is in_thread(sub {
       cv_set_call_checker_scalars(\&sca);
       cv_set_call_checker_proto(\&foo, "\\\@\$");
       join "|", call("sca"), call("foo");
   }), "2,3|ARRAY,3", "checkers set in a thread apply in the thread";
is call("sca"), "2,a,b,c", "... but not in the parent";
is call("foo"), "a,b,a,b,c", "... and do not replace the parent's checker";

# 3. the ckobj of a thread is freed with the thread; the parent's
#    ckobj of the same CV is still valid after the join
is in_thread(sub {
       {
           my $proto = "\\\@\$";
           cv_set_call_checker_proto(\&pro, $proto);
       }
       call("pro");
   }), "ARRAY,3", "thread-local ckobj";
is call("pro"), "ARRAY,3", "parent ckobj intact after the join";

# 4. a CV with a checker and a thread-local ckobj returned by join is
#    cloned back with its own ckobj
{
    my $cv = in_thread(sub {
        no warnings 'redefine';
        *joined = sub ($@) { $got = [ @_ ]; "z" };
        cv_set_call_checker_proto(\&joined, "\\\@\$");
        \&joined;
    });
    no warnings 'once';
    *joined = $cv;
    undef $cv;
    is call("joined"), "ARRAY,3", "checker of a joined CV";
}

# 5. concurrent threads setting checkers and compiling calls
{
    my @thr = map {
        my $i = $_;
        threads->create(sub {
            my $err = "";
            for my $n (1 .. 50) {
                my $ckobj = ($n + $i) % 2 ? "\\\@\$" : \&bar;
                cv_set_call_checker_proto(\&pro, $ckobj);
                my $r = call("pro");
                $err .= "$n:$r " if $r ne "ARRAY,3";
                cv_set_call_checker_lists(\&pro);
                $r = call("pro");
                $err .= "$n:$r " if $r ne "a,b,a,b,c";
            }
            $err;
        })
    } 1 .. 3;
    is join("", map { $_->join } @thr), "", "concurrent checkers in threads";
}

# 6. nested threads inherit the checker of their creating thread
is in_thread(sub {
       cv_set_call_checker_scalars(\&foo);
       in_thread(sub { call("foo") });
   }), "2,3", "nested thread inherits the checker of its parent";
is call("foo"), "a,b,a,b,c", "parent checker still the original one";

# 7. a checker set by the BOOT of a module loaded only in threads,
#    in several threads at once, and later in the parent
{
    require B;
    sub opnames {
        my $op = shift;
        my @n;
        for (; $$op; $op = $op->sibling) {
            push @n, $op->name;
            push @n, opnames($op->first) if $op->flags & B::OPf_KIDS();
        }
        @n;
    }
    my $dump_op = sub {
        require Devel::Peek;
        my $cv = eval q{ sub { Devel::Peek::Dump($_[0]) } } or return $@;
        join ",", grep /Dump/, opnames(B::svref_2object($cv)->ROOT);
    };
    my @thr = map { threads->create($dump_op) } 1 .. 3;
    is join("|", map { $_->join } @thr),
       "Devel_Peek_Dump|Devel_Peek_Dump|Devel_Peek_Dump",
       "checker set by the BOOT of a module loaded in threads";
    is $dump_op->(), "Devel_Peek_Dump", "... and then in the parent";
}

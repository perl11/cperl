package ffi;

our $VERSION = '0.01c';
$VERSION =~ s/c$//;

%void::; %ptr::; %float::; %double::; %long::; %ulong::; %char::; %byte::;
%int8::; %int16::; %int64::; %uint8::; %uint16::; %uint32::; %uint64::;
%longlong::; %num32::; %num64::; %longdouble::; %bool::; %size_t::; %Pointer::;
%OpaquePointer::;

1;
__END__
# TODO: c-struct helpers, callback helpers

=head1 NAME

ffi - extern sub types and helpers

=head1 SYNOPSIS

    extern sub NAME () :CORETYPE;

    use ffi;
    extern sub NAME () :FFITYPE;

=head1 DESCRIPTION

Natively cperl defines the following L<perltypes/coretypes>, which are
valid ffi types:

    int, Int, num, Num, str, Str, uint, UInt.

TODO: C<Uni>, C<uni> for utf8-encoded strings, and C<wchar>.

Via B<use ffi> there are more types than coretypes supported:

    void, ptr, float, double, long, ulong, char, byte (U8), int8,
    int16, int64, uint8, uint16, uint32, uint64, longlong, num32,
    num64, longdouble, bool, size_t, Pointer,
    OpaquePointer (deprecated).

Matching the perl6
L<NativeCall|https://docs.perl6.org/language/nativecall> types.

=head1 COPY vs SHARE

The ffi arguments and return types default to :void.  If not void, the
declared types are matched to the given argument value and converted
to the declared C type. Numeric types need a number, str or Str a string,
other pointer types also accept an integer address or undef as NULL.

The primitive types create a new copy of the value.

The aggregate types, such as str or Str (Uni, wchar not yet) are
shared as argument: the C function gets a pointer to the string buffer
of the perl value, and may modify it.
As return type they are copied into a new value, which does not change
the arguments.
A NULL pointer is returned as undef.

E.g.

    extern sub strchr(str $s, int $i) :str;
    my $s = "abcd";
    print strchr($s, ord("c")); # "cd", $s is unchanged
    print strchr($s, ord("x")) // "not found";

The handling of native arrays and structs (i.e native classes) via ffi
is not implemented yet.

=cut

package ffi;

our $VERSION = '0.02c';
$VERSION =~ s/c$//;

%void::; %ptr::; %float::; %double::; %long::; %ulong::; %char::; %byte::;
%int8::; %int16::; %int64::; %uint8::; %uint16::; %uint32::; %uint64::;
%longlong::; %num32::; %num64::; %longdouble::; %bool::; %size_t::; %Pointer::;
%OpaquePointer::;

1;
__END__
# TODO: callback helpers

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

The handling of native arrays via ffi is not implemented yet.

=head1 NATIVE CLASSES

Classes declared with C<:native>, C<is repr(CStruct)> or
C<is repr(CUnion)> have the layout of a C struct or union. All their
fields must be scalars with one of the types above, or a
C<repr(CPointer)> class. See L<perlclass/CLASS>.

As argument such an object is passed as pointer to a C copy of its
fields, which is copied back into the object after the call, as the C
function may change it.  Undefined fields are passed as 0 or C<NULL>,
undef is passed as C<NULL>.  The object must be of the declared class.
C<str> fields point to the string buffer of the perl value. The C<str>
fields changed by the C function are copied.

As return type the returned C struct is copied into a new object,
C<NULL> is returned as undef.

A C<repr(CPointer)> class is an opaque C pointer, without fields. As
return value it creates an object which keeps the pointer, and it is
passed back as this pointer.

    use ffi;
    class Point :native { has int $x; has int $y; }
    class File is repr(CPointer) {}
    extern sub memset(Point $p, int $c, size_t $n) :ptr;
    extern sub fopen(str $path, str $mode) :File;
    extern sub fclose(File $f) :int;

    my $p = Point->new(1, 2);
    memset($p, 0, ffi::sizeof("Point"));   # $p->x == 0
    my $f = fopen("/etc/hosts", "r") or die;
    fclose($f);

=head1 FUNCTIONS

=over

=item ffi::sizeof CLASS

Returns the size in bytes of the C struct or union of a native class
or object, including the trailing padding. For a C<repr(CPointer)>
class the size of a pointer.

=item ffi::offsetof CLASS, FIELD

Returns the offset in bytes of the field in the C struct or union of a
native class or object, or undef if there is no such field.

=back

=cut

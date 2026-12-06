# cperl core Makefile.PL. The upstream one has author, release and README
# targets, the generated one by make_ext.pl would not link utf8_range.o
use ExtUtils::MakeMaker;

WriteMakefile(
  NAME          => "Cpanel::JSON::XS",
  VERSION_FROM  => "XS.pm",
  ABSTRACT_FROM => "XS.pm",
  # the SIMD utf8 validator is its own object so its inlining cannot affect
  # the parser's hot loops (GH #213)
  OBJECT        => 'XS$(OBJ_EXT) utf8_range$(OBJ_EXT)',
);

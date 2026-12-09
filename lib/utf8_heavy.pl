package utf8;
use strict;
use warnings;

# The cperl restrictions of scripts in identifiers, see utf8.pm.
# The swash loading of perl5 is gone, Unicode::UCD loads the tables.

our %SCRIPTS;

sub croak { require Carp; Carp::croak(@_) }

# All valid scripts for identifiers.
# The short forms are not permitted. (i.e. Tglg for Tagalog)
# Must not include the Table 7. Limited Use Scripts. http://www.unicode.org/reports/tr31/
# TODO: Not using the pre-processed Perl_SCX_ invmap tables yet.
# TODO: add to charclass_invlist.h as mph hash
our %VALID_SCRIPTS = map {$_ => !!1} qw(

  Ahom Anatolian_Hieroglyphs Arabic Armenian Avestan Bassa_Vah Bengali
  Bhaiksuki Bopomofo Brahmi Braille Buginese Buhid Carian
  Caucasian_Albanian Chorasmian Common Coptic Cuneiform Cypriot Cyrillic
  Deseret Devanagari Dives_Akuru Dogra Duployan Egyptian_Hieroglyphs
  Elbasan Elymaic Ethiopic
  Georgian Glagolitic Gothic Grantha Greek Gujarati Gunjala_Gondi Gurmukhi Han
  Hangul Hanunoo Hatran Hebrew Hiragana Imperial_Aramaic Inherited
  Inscriptional_Pahlavi Inscriptional_Parthian Kaithi Kannada Katakana
  Kharoshthi Khitan_Small_Script Khmer Khojki Khudawadi Lao Latin Linear_A
  Linear_B Lycian
  Lydian Mahajani Makasar Malayalam Manichaean Marchen Masaram_Gondi Medefaidrin
  Mende_Kikakui Meroitic_Cursive Meroitic_Hieroglyphs Modi Mongolian
  Mro Multani Myanmar Nabataean Nandinagari Nushu Ogham Old_Hungarian
  Old_Italic Old_North_Arabian Old_Permic Old_Persian Old_Sogdian
  Old_South_Arabian Old_Turkic Oriya Osmanya Pahawh_Hmong Palmyrene
  Pau_Cin_Hau Phags_Pa Phoenician Psalter_Pahlavi Qaai Rejang Runic
  Samaritan Sharada Shavian Siddham SignWriting Sinhala Sogdian Sora_Sompeng
  Soyombo Tagalog Tagbanwa Takri Tamil Tangut Telugu Thaana Thai
  Tibetan Tirhuta Ugaritic Warang_Citi Yezidi Zanabazar_Square

);

# These scripts need to be declared via use utf8 'Script',
# they are not automatically added on the first encounter.
# http://www.unicode.org/reports/tr31/#Table_Candidate_Characters_for_Exclusion_from_Identifiers
# plus Cyrillic and Greek to reach the Moderately Restrictive Level.
# TODO: add to charclass_invlist.h as mph hash
our %EXCLUDED_SCRIPTS = map {$_ => !!1} qw(

  Cyrillic Greek

  Ahom Anatolian_Hieroglyphs Avestan Bassa_Vah Bhaiksuki Brahmi
  Buginese Buhid Carian Caucasian_Albanian Chorasmian Coptic Cuneiform
  Cypriot Deseret Dives_Akuru Dogra Duployan Egyptian_Hieroglyphs Elbasan
  Elymaic
  Glagolitic Gothic Grantha Gunjala_Gondi Hanunoo Hatran
  Imperial_Aramaic Inscriptional_Pahlavi Inscriptional_Parthian Kaithi
  Kharoshthi Khitan_Small_Script Khojki Khudawadi Linear_A Linear_B Lycian
  Lydian Mahajani
  Makasar Manichaean Marchen Masaram_Gondi Medefaidrin Mende_Kikakui
  Meroitic_Cursive Meroitic_Hieroglyphs Modi Mongolian Mro Multani
  Nabataean Nandinagari Nushu Ogham Old_Hungarian Old_Italic
  Old_North_Arabian Old_Permic Old_Persian Old_Sogdian
  Old_South_Arabian Old_Turkic Osmanya Pahawh_Hmong Palmyrene
  Pau_Cin_Hau Phags_Pa Phoenician Psalter_Pahlavi Rejang Runic
  Samaritan Sharada Shavian Siddham SignWriting Sogdian Sora_Sompeng
  Soyombo Tagalog Tagbanwa Takri Tangut Tirhuta Ugaritic Warang_Citi
  Yezidi Zanabazar_Square

);

# These scripts are of limited use for Identifiers, and thereby forbidden.
# http://www.unicode.org/reports/tr31/#Table_Limited_Use_Scripts
# There are no Aspirational Use Scripts anymore since Unicode 10.
# Katakana_Or_Hiragana \p{script=Hrkt} is empty (used historically in Unicode,
# but no longer.)
# The Unknown script \p{script=Zzzz} is used for Unassigned characters.
# TODO: add to charclass_invlist.h as mph hash
our %LIMITED_SCRIPTS = map {$_ => !!1} qw(

  Adlam Balinese Bamum Batak Chakma Canadian_Aboriginal Cham Cherokee
  Hanifi_Rohingya Javanese Kayah_Li Lepcha Limbu Lisu Mandaic
  Meetei_Mayek Newa Nko Nyiakeng_Puachue_Hmong Ol_Chiki Osage Miao
  Saurashtra Sundanese Syloti_Nagri Syriac Tai_Le New_Tai_Lue Tai_Tham
  Tai_Viet Tifinagh Vai Wancho Yi

  Katakana_Or_Hiragana Unknown
);

Internals::SvREADONLY(%VALID_SCRIPTS);
Internals::SvREADONLY(%EXCLUDED_SCRIPTS);
Internals::SvREADONLY(%LIMITED_SCRIPTS);

# The UCD variant with new-style casing of the Script names.
sub charscript (int $cp) {
    require Unicode::UCD;
    $_ = Unicode::UCD::charscript($cp);
    s/_(\w)/_\U$1/g;  # Switch to new-style casing as in the UCD
    $_
}

# TODO: use Perl_SCX_invlist
sub valid_script (str $sc) {
    return exists $VALID_SCRIPTS{$sc};
}
sub excluded_script (str $sc) {
    return exists $EXCLUDED_SCRIPTS{$_[0]};
}

sub reset_scripts {
    %SCRIPTS = ('Common' => !!1, 'Latin' => !!1, 'Inherited' => !!1);
    #my %def = ('Common' => 1, 'Latin' => 1, 'Inherited' => 1);
    #for my $s (keys %SCRIPTS) {
    #    delete $SCRIPTS{$s} unless $def{$s};
    #}
}

our %SCRIPT_ALIAS =
  (':Japanese' => [qw(Katakana Hiragana Han)],
   ':Korean'   => [qw(Hangul Han)],
   ':Hanb'     => [qw(Han Bopomofo)],
  );

sub script_aliases {
    if (exists $SCRIPT_ALIAS{$_[0]}) {
        return @{$SCRIPT_ALIAS{$_[0]}};
    } else {
        return ();
    }
}

sub add_script_alias {
    my ($alias, @scripts) = @_;
    if (substr($alias, 0, 1) ne ':') {
        croak "Invalid script alias $alias. Must start with ':'";
    }
    my @invalid = grep { !valid_script($_) } @scripts;
    if (@invalid) {
        croak "Invalid script for alias $alias: ".join(", ", @invalid);
    }
    $SCRIPT_ALIAS{$alias} = [ @scripts ];
}

1;

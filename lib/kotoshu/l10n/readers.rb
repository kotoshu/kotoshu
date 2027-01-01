# frozen_string_literal: true

module Kotoshu
  module L10n
    # Catalog format readers. Each reader returns Array<Segment> with
    # ids, source/target text, locale, 1-based line and state preserved.
    module Readers
      autoload :Base, "kotoshu/l10n/readers/base"
      autoload :XliffReader, "kotoshu/l10n/readers/xliff_reader"
      autoload :PoReader, "kotoshu/l10n/readers/po_reader"
      autoload :JsonReader, "kotoshu/l10n/readers/json_reader"
      autoload :ArbReader, "kotoshu/l10n/readers/arb_reader"
      autoload :AndroidXmlReader, "kotoshu/l10n/readers/android_xml_reader"
      autoload :AppleStringsReader, "kotoshu/l10n/readers/apple_strings_reader"
      autoload :XcstringsReader, "kotoshu/l10n/readers/xcstrings_reader"
    end
  end
end

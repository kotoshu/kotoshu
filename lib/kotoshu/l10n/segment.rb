# frozen_string_literal: true

module Kotoshu
  module L10n
    # One translatable catalog segment (plain-data Struct).
    #
    # +source+ is nil when the catalog format carries only target text
    # (JSON i18n, ARB, Android XML); +target+ is "" when the catalog has
    # no translation yet. +state+ preserves the format's translation state
    # when it has one (XLIFF state, PO "fuzzy", .xcstrings stringUnit
    # state, "missing" for an absent .xcstrings localization).
    Segment = Struct.new(:id, :source, :target, :locale, :line, :state,
                         keyword_init: true)
  end
end

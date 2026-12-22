# frozen_string_literal: true

require "unicode_normalize/normalize"

module Kotoshu
  # Ractor-safe NFC/NFD normalization: the engine of
  # String#unicode_normalize with the stdlib's Ractor blockers removed.
  #
  # Ruby's UnicodeNormalize (stdlib) compiles its regexps without
  # freezing them and keeps its normalization memo in Hash default
  # procs — both raise Ractor::IsolationError from a non-main Ractor
  # (Ruby 4.0). The Unicode tables themselves are frozen, so this
  # wrapper only:
  #   * makes the stdlib regexps shareable in place (once, at load);
  #   * keeps the memo hashes in RactorLocal storage (one per Ractor).
  # Same algorithm as UnicodeNormalize.normalize: gsub over REGEXP_C/D
  # with the nfc_one/nfd_one result memoized per match.
  module UnicodeNormalization
    # Unicode-based encodings other than UTF-8 (mirrors the stdlib's
    # UNICODE_ENCODINGS, which is an unfrozen literal and so cannot be
    # read from a non-main Ractor).
    OTHER_UNICODE_ENCODINGS = [
      Encoding::UTF_16BE, Encoding::UTF_16LE, Encoding::UTF_32BE, Encoding::UTF_32LE,
      Encoding::GB18030, Encoding::UCS_2BE, Encoding::UCS_4BE
    ].freeze

    class << self
      # Unicode normalization form C (canonical composition).
      #
      # @param string [String] text to normalize
      # @return [String] the NFC form
      def nfc(string)
        normalize(string, :nfc)
      end

      # Unicode normalization form D (canonical decomposition).
      #
      # @param string [String] text to normalize
      # @return [String] the NFD form
      def nfd(string)
        normalize(string, :nfd)
      end

      # Normalize +string+ to the given Unicode form.
      #
      # @param string [String] text to normalize
      # @param form [Symbol] :nfc or :nfd
      # @return [String] the normalized text
      def normalize(string, form = :nfc)
        encoding = string.encoding
        case encoding
        when Encoding::UTF_8
          case form
          when :nfc then string.gsub(UnicodeNormalize::REGEXP_C, memo[:nfc])
          when :nfd then string.gsub(UnicodeNormalize::REGEXP_D, memo[:nfd])
          else
            raise ArgumentError, "Invalid normalization form #{form}."
          end
        when Encoding::US_ASCII
          string
        when *OTHER_UNICODE_ENCODINGS
          normalize(string.encode(Encoding::UTF_8), form).encode(encoding)
        else
          raise Encoding::CompatibilityError, "Unicode Normalization not appropriate for #{encoding}"
        end
      end

      private

      # Per-Ractor memo hashes: REGEXP_C/D match substrings, and the
      # hash computes the normalized form of each match once.
      #
      # @return [Hash{Symbol => Hash}] the :nfc and :nfd memo hashes
      def memo
        Kotoshu::RactorLocal.storage[Kotoshu::RactorLocal::UNICODE_MEMO] ||= {
          nfc: Hash.new { |hash, key| hash[key] = UnicodeNormalize.nfc_one(key) },
          nfd: Hash.new { |hash, key| hash[key] = UnicodeNormalize.nfd_one(key) }
        }
      end
    end
  end
end

# The stdlib regexps are compiled, not frozen; make them shareable so a
# non-main Ractor can read them (the tables are already frozen).
if defined?(Ractor)
  [UnicodeNormalize::REGEXP_C, UnicodeNormalize::REGEXP_D].each do |re|
    Ractor.make_shareable(re)
  end
end

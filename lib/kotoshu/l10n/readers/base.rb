# frozen_string_literal: true

require "moxml"
require "yeptris"

module Kotoshu
  module L10n
    module Readers
      # Shared helpers for catalog readers: file decoding, locale
      # inference from paths, XML node access and line indexing.
      class Base
        GENERIC_NAMES = %w[
          app application messages message main default locale locales
          strings localizable template index translations content base file texts
        ].freeze
        TWO_LETTER_LOCALE = /\A[a-z]{2}(?:[-_](?:[A-Za-z]{4}|[A-Za-z]{2}))*\z/
        THREE_LETTER_LOCALE = /\A[a-z]{3}(?:[-_](?:[A-Za-z]{4}|[A-Za-z]{2}))+\z/

        class << self
          # Read a file as UTF-8, honouring UTF-8/UTF-16 BOMs.
          #
          # @param path [String]
          # @return [String]
          def read_file(path)
            raw = File.binread(path)
            decode_bytes(raw, path)
          rescue SystemCallError => e
            raise ParseError, "Cannot read #{path}: #{e.message}"
          end

          private

          def decode_bytes(raw, path)
            if raw.start_with?("\xFF\xFE".b)
              raw[2..].force_encoding("UTF-16LE").encode("UTF-8")
            elsif raw.start_with?("\xFE\xFF".b)
              raw[2..].force_encoding("UTF-16BE").encode("UTF-8")
            else
              raw = raw[3..] if raw.start_with?("\xEF\xBB\xBF".b)
              text = raw.force_encoding("UTF-8")
              raise ParseError, "#{path} is not valid UTF-8" unless text.valid_encoding?

              text
            end
          rescue EncodingError => e
            raise ParseError, "Cannot decode #{path}: #{e.message}"
          end
        end

        attr_reader :content, :path, :locale

        def initialize(content, path: nil, locale: nil, skip_default_values: false)
          @content = content.to_s.delete_prefix('﻿')
          @path = path
          @locale = locale
          @skip_default_values = skip_default_values
        end

        def read
          raise NotImplementedError, "#{self.class.name} must implement #read"
        end

        private

        def effective_locale(declared)
          value = declared.to_s.strip
          value.empty? ? locale : value
        end

        # Whether a token looks like a BCP-47 locale code rather than a
        # filename stem ("messages", "app", ...).
        def locale_like?(token)
          return false if token.nil? || token.empty?

          down = token.downcase
          return false if GENERIC_NAMES.include?(down)

          first = down.split(/[-_]/).first
          return false if first != down && GENERIC_NAMES.include?(first)

          token.match?(TWO_LETTER_LOCALE) || token.match?(THREE_LETTER_LOCALE)
        end

        # Best-effort locale from conventional catalog paths:
        # de.lproj/Localizable.strings, locales/de/messages.po,
        # de/LC_MESSAGES/messages.po, app_de.arb, messages_de.po.
        def infer_locale_from_path(target = path)
          return nil if target.nil?

          lproj = target[%r{(?:^|/)([^/]+)\.lproj(?:/|\z)}, 1]
          return lproj if locale_like?(lproj)

          base = File.basename(target, File.extname(target))
          return base if locale_like?(base)

          parts = base.split(/[._-]/)
          (1..[parts.length, 3].min).each do |count|
            tail = parts.last(count).join("-")
            return tail if locale_like?(tail)
          end

          dir = File.dirname(target)
          parent = File.basename(dir)
          if parent.casecmp("LC_MESSAGES").zero?
            grand = File.basename(File.dirname(dir))
            return grand if locale_like?(grand)
          elsif locale_like?(parent)
            return parent
          end
          nil
        end

        def parse_xml
          Moxml.parse(content)
        rescue Moxml::ParseError => e
          raise ParseError, e.message
        end

        def parse_json
          Yeptris::JSON.load(content)
        rescue Yeptris::JSON::ParseError => e
          raise ParseError, "invalid JSON: #{e.message}"
        end

        def children_named(node, name)
          node.children.select { |child| child.element? && child.name == name }
        end

        def first_child(node, name)
          node.children.find { |child| child.element? && child.name == name }
        end

        def descendants(node, name, out = [])
          node.children.each do |child|
            next unless child.element?

            out << child if child.name == name
            descendants(child, name, out)
          end
          out
        end

        def element_text(node, preserve: false)
          return nil if node.nil?

          raw = node.text.to_s
          preserve || node["xml:space"] == "preserve" ? raw : raw.strip
        end
      end
    end
  end
end

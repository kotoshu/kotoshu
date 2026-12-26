#!/usr/bin/env ruby
# frozen_string_literal: true

# Smoke test for a precompiled platform gem: run AFTER `gem install`
# (not from the source tree). Proves the Rust extension loads on this
# host, the default backend is auto, and the native surface is complete.
require "kotoshu"

unless defined?(Kotoshu::Native) && Kotoshu::Native.available?
  abort "native extension did not load"
end
unless Kotoshu::Configuration::DEFAULTS[:backend] == "auto"
  abort "backend default is not auto"
end
%w[TypoModel TypoTier TypoEngine].each do |const|
  abort "native surface missing Kotoshu::Native::#{const}" unless
    Kotoshu::Native.const_defined?(const)
end
unless Kotoshu::Native::TypoEngine.respond_to?(:matrix)
  abort "TypoEngine.matrix binding missing"
end

# `--slice 4.1`: a platform gem carries one binary per Ruby under
# lib/kotoshu/<api>/; prove the loaded one is the slice for this Ruby.
if (index = ARGV.index("--slice"))
  expected = ARGV[index + 1]
  pattern = %r{kotoshu[/\\]#{Regexp.escape(expected)}[/\\]kotoshu_native\.}
  loaded = $LOADED_FEATURES.grep(pattern)
  abort "expected the #{expected} slice, loaded: #{$LOADED_FEATURES.grep(/kotoshu_native/).inspect}" if loaded.empty?
  puts "ruby #{expected} slice: OK"
end
puts "native engine: OK (auto default, native surface complete)"

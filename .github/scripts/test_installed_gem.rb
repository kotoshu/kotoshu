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
puts "native engine: OK (auto default, native surface complete)"

# frozen_string_literal: true

source "https://rubygems.org"

# Specify your gem's dependencies in kotoshu.gemspec
gemspec

gem "rubyzip", ">= 2.3", "< 4"
gem "irb"
gem "rake", "~> 13.0"
gem "thor", "~> 1.0"

# The precompiled-gem cross build (rb-sys-dock) runs `bundle install`
# inside the dock as the dock host Ruby 4.1.0-preview1, for the target
# platform. lutaml 0.12.48 caps its platform gems below 4.1, so there the
# resolver falls back to the lutaml SOURCE gem and compiles it under the
# cross target — rb-sys refuses ("Ruby was built for target_os=linux, but
# Cargo is ...") for every target but the host's own (the 1.0.16 release,
# run 51886475386: 8 of 10 platform gems failed). The cross build never
# loads lutaml, so resolve it to the local placeholder of the same
# version (kotoshu.gemspec floors lutaml at ~> 0.12.48).
# RUBY_CC_VERSION is only set inside the dock.
gem "lutaml", path: ".github/dock/lutaml-stub" if ENV["RUBY_CC_VERSION"]

# Optional runtime: enables semantic analysis. Declared here so the
# test suite and local dev exercise both paths; users install it
# separately (see README). NOT in kotoshu.gemspec.
gem "onnxruntime", "~> 0.10"

# Optional runtime: enables Japanese morphological analysis. Declared
# here so the test suite covers the ja path; users install it separately
# (`gem install suika`). NOT in kotoshu.gemspec — suika's native ext
# (dartsclone) would otherwise break slim/minimal installs.
gem "suika", "~> 0.3"

group :development, :test do
  # Soft test-only deps for the framework integrations (plan 89):
  # NOT in kotoshu.gemspec. Specs guard on load and skip when the
  # gem is absent.
  #
  # jekyll is NOT here any more. Every jekyll release pins liquid ~> 4.0
  # and lutaml 0.12 pins liquid ~> 5.14, and Bundler resolves every
  # Gemfile group even when it is installed without one — so jekyll in
  # any group, :doc included, fails resolution for the whole bundle.
  # Kotoshu::Jekyll therefore cannot be exercised in a bundle that also
  # carries kotoshu: spec/kotoshu/jekyll_generator_spec.rb skips, and the
  # integration needs a jekyll release on liquid 5 before it runs again.
  gem "activemodel"
  gem "asciidoctor", "~> 2.0"
  gem "benchmark", "~> 0.4"
  gem "benchmark-ips", "~> 2.12"
  # rake compile for the Rust extension ext/kotoshu_native (rb_sys; the
  # rb_sys runtime dependency itself comes from kotoshu.gemspec).
  gem "rake-compiler", "~> 1.2"
  gem "rspec", "~> 3.12"
  gem "rspec-mocks", "~> 3.12"
  gem "rspec-parameterized", "~> 1.0"
  gem "rubocop", "~> 1.21"
  gem "rubocop-performance", "~> 1.20"
  gem "rubocop-rake", "~> 0.6"
  gem "rubocop-rspec", "~> 3.0"
  gem "simplecov", "~> 0.22"
  gem "yard", "~> 0.9"
end

group :development do
  gem "rb_sys", "~> 0.9"
end

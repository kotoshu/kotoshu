# frozen_string_literal: true

# Placeholder for the rb-sys-dock cross build: the dock host Ruby cannot
# install the lutaml platform gems and the cross build never loads lutaml
# (see the Gemfile). The version matches the kotoshu.gemspec floor so the
# dock bundle resolves.
Gem::Specification.new do |spec|
  spec.name = "lutaml"
  spec.version = "0.12.48"
  spec.summary = "rb-sys-dock cross-build placeholder for lutaml"
  spec.authors = ["Ribose Inc."]
  spec.files = []
end

#!/usr/bin/env ruby
# frozen_string_literal: true

# Merge a natively compiled Ruby slice into a cross-built platform gem
# (kotoshu#405). The rb-sys-dock cross build packs one slice per Ruby in
# RUBY_CC_VERSION under lib/kotoshu/<api>/kotoshu_native.<dlext>; the 4.1
# slice could not be cross-built while the Rust-bearing rbsys images still
# carried 4.1.0-preview1, so it was compiled on a hosted runner and added
# here. The gem's required_ruby_version upper bound moves to the merged
# slice.
#
# Retired from the workflows: rake-compiler-dock 1.13.0 (stable) carries
# the Ruby 4.1.0 final cross rubies, so the cross build produces the 4.1
# slice directly. Kept for reference / hand-merging older gems.
#
# Usage: ruby scripts/merge_ruby_slice.rb <platform.gem> <slice> <api> <out_dir>

require "fileutils"
require "rubygems/package"
require "tmpdir"

gem_path, slice_path, api, out_dir = ARGV
unless gem_path && slice_path && api && out_dir
  abort "usage: merge_ruby_slice.rb <platform.gem> <slice> <api> <out_dir>"
end
abort "missing gem: #{gem_path}" unless File.file?(gem_path)
abort "missing slice: #{slice_path}" unless File.file?(slice_path)
abort "api version must look like X.Y: #{api.inspect}" unless api.match?(/\A\d+\.\d+\z/)

package = Gem::Package.new(gem_path)
spec = package.spec
dlext = File.extname(slice_path).delete(".")
relative = "lib/kotoshu/#{api}/kotoshu_native.#{dlext}"

major, minor = api.split(".").map(&:to_i)
lower = spec.required_ruby_version.requirements
  .filter_map { |op, version| version if op == :>= }
  .max_by { |v| Gem::Version.new(v) } || "3.1"

Dir.mktmpdir do |tmp|
  package.extract_files(tmp)
  dest = File.join(tmp, relative)
  FileUtils.mkdir_p(File.dirname(dest))
  FileUtils.cp(slice_path, dest)
  FileUtils.chmod(0o755, dest)

  spec.files << relative unless spec.files.include?(relative)
  spec.required_ruby_version = Gem::Requirement.new([">= #{lower}", "< #{major}.#{minor + 1}.dev"])

  built = Dir.chdir(tmp) do
    original = $stdout
    $stdout = $stderr
    begin
      Gem::Package.build(spec)
    ensure
      $stdout = original
    end
  end
  FileUtils.mkdir_p(out_dir)
  out = File.join(out_dir, File.basename(built))
  FileUtils.mv(File.join(tmp, File.basename(built)), out)
  puts out
end

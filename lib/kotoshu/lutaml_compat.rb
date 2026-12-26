# frozen_string_literal: true

module Kotoshu
  # Keeps lutaml off its native KV lane on the one combination that
  # crashes: a Ruby 4.1 runtime with a prebuilt lutaml gem released before
  # 0.12.48. Those platform gems carry a Ruby 4.1 slice built against
  # 4.1.0-preview1 (ABI 5); Ruby 4.1.0 final declares ABI 8, and a release
  # Ruby performs no ABI gate, so the slice loads and segfaults in
  # register_plan (kotoshu#405, lutaml/lutaml#1937). The :ruby lane
  # returns before the extension is probed, so the slice is never loaded.
  # A source-built lutaml (platform "ruby") is compiled against the
  # running Ruby and keeps lutaml's :auto default.
  module LutamlCompat
    # The first lutaml release that withholds the preview1-built 4.1 slice
    # (its platform gems cap below 4.1, so Ruby 4.1 builds from source).
    FIXED_LUTAML_VERSION = Gem::Version.new("0.12.48")
    # The Ruby line whose final release moved the ABI past preview1.
    BROKEN_RUBY_VERSION = Gem::Version.new("4.1")

    class << self
      # Whether the combination carries the preview1-built Ruby 4.1 slice.
      #
      # @param ruby_version [String] the running Ruby, e.g. "4.1.0"
      # @param lutaml_version [Gem::Version, String] the loaded lutaml gem
      # @param lutaml_platform [String] the loaded gem's platform; "ruby"
      #   for a source build
      # @return [Boolean]
      def broken_slice?(ruby_version:, lutaml_version:, lutaml_platform:)
        platform = lutaml_platform.to_s
        return false if platform.empty? || platform == "ruby"
        return false if Gem::Version.new(ruby_version) < BROKEN_RUBY_VERSION
        return false if Gem::Version.new(lutaml_version.to_s) >= FIXED_LUTAML_VERSION

        true
      end

      # Forces the pure-Ruby KV lane when the running process carries the
      # broken slice. An explicit lane the host chose (:native) is left
      # alone; the :auto default becomes :ruby. Main Ractor only —
      # lutaml's Config is global state, and a worker never takes the
      # native lane anyway.
      #
      # @return [Symbol, nil] the lane in effect after the call, nil in a
      #   non-main Ractor
      def apply!
        return unless main_ractor?
        return unless defined?(Lutaml::Model::Config)

        config = Lutaml::Model::Config
        spec = Gem.loaded_specs["lutaml"]
        return config.native_kv_lane unless spec
        return config.native_kv_lane unless broken_slice?(
          ruby_version: RUBY_VERSION,
          lutaml_version: spec.version,
          lutaml_platform: spec.platform.to_s
        )

        config.native_kv_lane = :ruby if config.native_kv_lane == :auto
        config.native_kv_lane
      end

      private

      # @return [Boolean] whether this is the main Ractor
      def main_ractor?
        !defined?(Ractor) || Ractor.current == Ractor.main
      end
    end
  end
end

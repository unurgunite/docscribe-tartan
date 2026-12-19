# frozen_string_literal: true

module Docscribe
  module Tartan
    # The `tartan:` section of docscribe.yml with defaults for every key.
    class Configuration
      DEFAULTS = {
        'enabled' => true,
        'binary_path' => 'tartan',
        'auto_start_server' => true,
        'mode' => 'fallback_and_verify',
        'emit_verified_tag' => true,
        'verified_tag_name' => 'note',
        'verified_tag_text' => 'Verified by TARTAN (Lean 4)',
        'timeout_ms' => 5000,
        'declarations' => nil,
        'method_scope' => 'file',
        'workspace' => nil
      }.freeze

      MODES = %w[fallback_and_verify fallback_only verify_all strict].freeze
      SCOPES = %w[file documented].freeze

      attr_reader :raw

      def self.load(docscribe_config = nil)
        return docscribe_config if docscribe_config.is_a?(Configuration)

        return new(section_from(docscribe_config)) if docscribe_config.is_a?(Hash)

        config = docscribe_config || Docscribe::Config.load
        return new(section_from(config.raw)) if config.respond_to?(:raw)

        new
      end

      def self.section_from(hash)
        section = hash.key?('tartan') ? hash['tartan'] : hash
        section.is_a?(Hash) ? section : {}
      end

      def initialize(overrides = {})
        @raw = DEFAULTS.merge(stringify_keys(overrides || {}))
      end

      def enabled?
        boolean('enabled')
      end

      def auto_start_server?
        boolean('auto_start_server')
      end

      def emit_verified_tag?
        boolean('emit_verified_tag')
      end

      def binary_path
        value = @raw['binary_path'].to_s
        value.empty? ? DEFAULTS['binary_path'] : value
      end

      def verified_tag_name
        @raw['verified_tag_name'].to_s
      end

      def verified_tag_text
        @raw['verified_tag_text'].to_s
      end

      # Path to a TARTAN declarations document.  With one, the daemon checks
      # each method against its declared type instead of against the type
      # inferred from its own body.
      def declarations
        value = @raw['declarations'].to_s
        value.empty? ? nil : value
      end

      # Directory the auto-started daemon runs in: the Lean project root or
      # the TARTAN checkout.  Without it the daemon starts where Docscribe
      # runs, which has no Lean project in a normal Ruby application.
      def workspace
        value = @raw['workspace'].to_s
        value.empty? ? nil : value
      end

      # Which methods the plugin sends to TARTAN.  `file` verifies the whole
      # source once; `documented` checks only methods with a YARD tag above
      # them and asks the daemon about each symbol separately.
      def method_scope
        value = @raw['method_scope'].to_s
        SCOPES.include?(value) ? value : DEFAULTS['method_scope']
      end

      def warn_cutoffs?
        %w[verify_all strict].include?(mode)
      end

      def mode
        value = @raw['mode'].to_s
        MODES.include?(value) ? value : DEFAULTS['mode']
      end

      def timeout_ms
        Tartan.env_timeout_ms || positive_timeout(@raw['timeout_ms']) || DEFAULTS['timeout_ms']
      end

      private

      def positive_timeout(value)
        integer = Integer(value)
        integer.positive? ? integer : nil
      rescue ArgumentError, TypeError
        nil
      end

      def boolean(key)
        value = @raw[key]
        !(value == false || value.to_s == 'false')
      end

      def stringify_keys(hash)
        hash.each_with_object({}) { |(key, value), memo| memo[key.to_s] = value }
      end
    end
  end
end

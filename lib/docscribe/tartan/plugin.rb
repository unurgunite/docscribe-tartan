# frozen_string_literal: true

require 'tempfile'

module Docscribe
  module Tartan
    # CollectorPlugin that replaces Docscribe's fallback types with the types
    # TARTAN proved for each method and marks proven methods as verified.
    class CollectorPlugin < Docscribe::Plugin::Base::CollectorPlugin
      PRIORITY = 100

      attr_reader :configuration, :client

      def initialize(configuration: nil, client: nil)
        super()
        @configuration = configuration
        @client = client
        @warned = {}
      end

      def collect(ast, buffer)
        config = resolved_configuration
        return [] unless config.enabled?

        methods = MethodWalker.collect(ast)
        return [] if methods.empty?

        result = verify(config, methods, buffer)
        warn_once(:fallback, "docscribe-tartan: #{result.warning}") if result.warning
        build_insertions(methods, result, config)
      rescue Error => e
        warn_once(:unavailable, "docscribe-tartan: #{e.message}; falling back to Docscribe inference")
        []
      rescue StandardError => e
        warn_once(:error, "docscribe-tartan: #{e.class}: #{e.message}; falling back to Docscribe inference")
        []
      end

      private

      def resolved_configuration
        @resolved_configuration ||= Configuration.load(configuration)
      end

      def client_for(config)
        return client if client

        @client_for ||= Client.new(
          binary_path: config.binary_path,
          timeout_ms: config.timeout_ms,
          auto_start_server: config.auto_start_server?
        )
      end

      # Sends the file with a declarations document pruned to the methods it
      # defines, so the daemon proves each method against its declared type.  A
      # document that describes nothing in this file is not sent at all: without
      # it the daemon would compare the inferred type with itself.
      def verify(config, methods, buffer)
        document = declarations_document(config, methods)
        return verify_source(config, buffer, nil) if document.nil?

        Tempfile.create(['docscribe-tartan-declarations', '.json']) do |file|
          file.write(document)
          file.flush
          verify_source(config, buffer, file.path)
        end
      end

      def verify_source(config, buffer, declarations)
        client_for(config).verify_file(
          path: buffer.name,
          source: buffer.source,
          file: buffer.name,
          language: 'ruby',
          declarations: declarations
        )
      end

      def declarations_document(config, methods)
        path = config.declarations
        return nil if path.nil?

        @declarations ||= {}
        declarations = @declarations[path] ||= Declarations.load(path)
        declarations.document_for(methods)
      rescue Error => e
        warn_once(:declarations, e.message)
        nil
      end

      def build_insertions(methods, result, config)
        entries = result.reports.each_with_object({}) do |entry, memo|
          memo[entry['symbol']] = entry
        end

        methods.filter_map do |method|
          entry = entries[method.symbol]
          next unless entry

          insertion_for(method, entry, config)
        end
      end

      def insertion_for(method, entry, config)
        report = entry['report'].is_a?(Hash) ? entry['report'] : {}
        verdict = report['verdict'].to_s
        warn_refuted(method, report, config) if verdict == 'refuted'
        warn_cutoff(method, report) if verdict == 'cutoff' && config.warn_cutoffs?
        return unless %w[proven conditional].include?(verdict)

        override = build_override(method, entry, verdict, config)
        return unless override

        { anchor_node: method.anchor_node, method_override: override }
      end

      def build_override(method, entry, verdict, config)
        types = entry['types'].is_a?(Hash) ? entry['types'] : {}
        override = {}
        return_type = usable_type(types['inferred_return_type'] || types['return_type'])
        override[:return_type] = return_type if return_type
        param_types = param_types_for(method, types['params'])
        override[:param_types] = param_types unless param_types.empty?
        tags = verified_tags(config, verdict)
        override[:tags] = tags unless tags.empty?
        override.empty? ? nil : override
      end

      def usable_type(type)
        formatted = TypeFormatter.format(type)
        return nil if formatted.nil? || formatted.empty? || formatted == 'Object'

        formatted
      end

      def param_types_for(method, params)
        Array(params).each_with_object({}) do |param, memo|
          next unless param.is_a?(Hash)

          name = param['name'].to_s
          next unless method.param_names.include?(name)

          formatted = usable_type(param['type'])
          memo[name] = formatted if formatted
        end
      end

      def verified_tags(config, verdict)
        return [] unless config.emit_verified_tag? && verdict == 'proven'
        return [] if config.mode == 'fallback_only'
        return [] if config.verified_tag_name.empty?

        [{ name: config.verified_tag_name, text: config.verified_tag_text }]
      end

      def warn_refuted(method, report, config)
        return if config.mode == 'fallback_only'

        diagnostic = Array(report['diagnostics']).find { |item| item['code'] == 'tartan.refuted_obligation' }
        detail = diagnostic && diagnostic['message']
        message = "docscribe-tartan: TARTAN refuted #{method.symbol}"
        message += ": #{detail}" if detail && !detail.empty?
        warn_once("refuted:#{method.symbol}", message)
      end

      def warn_cutoff(method, report)
        diagnostic = Array(report['diagnostics']).first
        detail = diagnostic && diagnostic['message']
        message = "docscribe-tartan: TARTAN cutoff for #{method.symbol}"
        message += ": #{detail}" if detail && !detail.empty?
        warn_once("cutoff:#{method.symbol}", message)
      end

      def warn_once(key, message)
        return if @warned[key]

        @warned[key] = true
        warn message
      end
    end
  end
end

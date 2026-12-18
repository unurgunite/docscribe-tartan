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

        all_methods = MethodWalker.collect(ast)
        methods = documented_methods(config, all_methods, buffer)
        return [] if methods.empty?

        result = verify(config, methods, buffer, all_methods)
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

      def documented_methods(config, methods, buffer)
        return methods unless config.method_scope == 'documented'

        lines = buffer.source.to_s.lines
        methods.select { |method| yard_tagged?(method, lines) }
      end

      # Sends the file with a declarations document pruned to the methods it
      # defines, so the daemon proves each method against its declared type.  A
      # document that describes nothing in this file is not sent at all: without
      # it the daemon would compare the inferred type with itself.
      def verify(config, methods, buffer, all_methods = methods)
        document = declarations_document(config, all_methods)
        return verify_methods(config, methods, buffer, document) if config.method_scope == 'documented'

        with_declarations(document) { |path| verify_source(config, buffer, path) }
      end

      # `documented` scope sends one request per method that has a YARD tag, so
      # a file full of untagged methods costs no verification at all.
      def verify_methods(config, methods, buffer, document)
        with_declarations(document) do |path|
          results = methods.filter_map { |method| verify_one_method(config, method, buffer, path) }
          merge_method_results(buffer, results)
        end
      end

      def with_declarations(document)
        return yield(nil) if document.nil?

        Tempfile.create(['docscribe-tartan-declarations', '.json']) do |file|
          file.write(document)
          file.flush
          yield(file.path)
        end
      end

      def verify_one_method(config, method, buffer, path)
        client_for(config).verify_method(
          symbol: method.symbol,
          path: buffer.name,
          source: buffer.source,
          file: buffer.name,
          language: 'ruby',
          declarations: path
        )
      rescue UnknownMethodError => e
        warn_once("unknown:#{method.symbol}", "docscribe-tartan: #{e.message}")
        nil
      end

      def merge_method_results(buffer, results)
        warnings = results.filter_map(&:warning).uniq
        Result.new(
          file: buffer.name.to_s,
          exit_code: results.map(&:exit_code).max || 0,
          reports: results.flat_map(&:reports),
          cutoffs: results.flat_map(&:cutoffs),
          transport: results.first&.transport,
          warning: warnings.empty? ? nil : warnings.join('; ')
        )
      end

      # Walks up from the def (or its sig block) through the comment lines
      # directly above it and looks for a YARD tag at the start of a comment
      # line or inside a =begin/=end block.
      def yard_tagged?(method, lines)
        first_line = method_lines(method).min
        return false unless first_line

        line = first_line - 2
        while line >= 0
          text = lines[line].to_s.strip
          case text
          when /\A#+\s*@\w+/ then return true
          when /\A#/ then line -= 1
          when '=end'
            return true if rdoc_block_tagged?(lines, line - 1)

            line = rdoc_block_start(lines, line - 1) - 1
            return false if line.negative?
          else
            return false
          end
        end
        false
      end

      def rdoc_block_tagged?(lines, last_line)
        last_line.downto(0) do |index|
          text = lines[index].to_s.strip
          return false if text == '=begin'
          return true if text.match?(/\A(?:#+\s*)?@\w+/)
        end
        false
      end

      def rdoc_block_start(lines, last_line)
        last_line.downto(0) do |index|
          return index if lines[index].to_s.strip == '=begin'
        end
        -1
      end

      def method_lines(method)
        [method.node, method.anchor_node].filter_map do |node|
          node.loc.line if node.respond_to?(:loc) && node.loc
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

      def client_for(config)
        return client if client

        @client_for ||= Client.new(
          binary_path: config.binary_path,
          workspace: config.workspace,
          timeout_ms: config.timeout_ms,
          auto_start_server: config.auto_start_server?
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

      def param_types_for(method, params)
        Array(params).each_with_object({}) do |param, memo|
          next unless param.is_a?(Hash)

          name = param['name'].to_s
          next unless method.param_names.include?(name)

          formatted = usable_type(param['type'])
          memo[name] = formatted if formatted
        end
      end

      def usable_type(type)
        formatted = TypeFormatter.format(type)
        return nil if formatted.nil? || formatted.empty? || formatted == 'Object'

        formatted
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

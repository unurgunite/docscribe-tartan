# frozen_string_literal: true

require 'json'

module Docscribe
  module Tartan
    # A TARTAN declarations document, pruned to the methods a source file
    # defines.
    #
    # tartan reads the document as the declared type of each method and does not
    # check it against the source: a signature naming a method the file lacks, or
    # a parameter it does not take, would still become the declared type.  This
    # keeps only the signatures the source can answer for, so what reaches the
    # daemon describes the file being checked.
    class Declarations
      SCHEMA_VERSION = 1
      TYPE_CHARS = /\A[A-Za-z0-9_:?|,()\[\] ]+\z/.freeze

      # One signature as this class keeps it.
      Signature = Struct.new(:owner, :name, :class_method, :params, :return_type, keyword_init: true) do
        def symbol
          return name if owner.to_s.empty?

          "#{owner}#{class_method ? '.' : '#'}#{name}"
        end
      end

      attr_reader :source, :source_version

      def self.load(path)
        from_json(File.read(path))
      rescue Errno::ENOENT, Errno::EACCES, Errno::EISDIR => e
        raise Error, "docscribe-tartan: cannot read declarations #{path}: #{e.message}"
      end

      def self.from_json(text)
        new(JSON.parse(text))
      rescue JSON::ParserError => e
        raise Error, "docscribe-tartan: cannot parse declarations: #{e.message}"
      end

      def initialize(document)
        raise Error, 'docscribe-tartan: declarations must be a JSON object' unless document.is_a?(Hash)

        schema = document['schema_version']
        unless schema.to_i == SCHEMA_VERSION
          raise Error, "docscribe-tartan: unsupported declarations schema #{schema.inspect}"
        end

        methods = document['methods']
        raise Error, 'docscribe-tartan: declarations have no methods list' unless methods.is_a?(Array)

        @source = document['source']
        @source_version = document['source_version']
        @signatures = methods.filter_map { |raw| signature(raw) }
      end

      # The document with only the signatures that describe `methods`, or nil
      # when none of them does.
      def document_for(methods)
        index = methods.each_with_object({}) { |method, memo| memo[method.symbol] = method }
        kept = @signatures.select do |signature|
          method = index[signature.symbol]
          method && same_params?(signature, method)
        end
        return nil if kept.empty?

        JSON.generate(
          'schema_version' => SCHEMA_VERSION,
          'source' => @source || 'unknown',
          'source_version' => @source_version || 'unknown',
          'methods' => kept.map { |signature| payload(signature) }
        )
      end

      private

      def signature(raw)
        return nil unless raw.is_a?(Hash)

        values = signature_values(raw)
        values && Signature.new(**values)
      end

      def signature_values(raw)
        name = text(raw['method'])
        owner = raw['owner']
        return_type = raw['return_type']
        params = parameters(raw['params'])
        return nil if name.nil? || params.nil? || !type?(return_type)
        return nil unless owner.nil? || owner.is_a?(String)

        { owner: owner, name: name, class_method: raw['class_method'] == true,
          params: params, return_type: return_type }
      end

      def parameters(raw)
        return nil unless raw.is_a?(Array)

        parsed = raw.filter_map { |param| parameter(param) }
        parsed.size == raw.size ? parsed : nil
      end

      def text(value)
        return nil unless value.is_a?(String)

        stripped = value.strip
        stripped.empty? ? nil : stripped
      end

      def parameter(raw)
        return nil unless raw.is_a?(Hash)

        name = text(raw['name'])
        type = raw['type']
        return nil if name.nil? || !type?(type)

        { 'name' => name, 'type' => type.strip, 'kind' => kind(raw['kind']) }
      end

      def kind(value)
        %w[required optional rest keyword keyword_rest block].include?(value) ? value : 'required'
      end

      def type?(value)
        return false unless value.is_a?(String)

        text = value.strip
        return false if text.empty?
        return false unless TYPE_CHARS.match?(text)

        balanced?(text)
      end

      def balanced?(text)
        depth = 0
        text.each_char do |char|
          depth += 1 if char == '('
          depth -= 1 if char == ')'
          return false if depth.negative?
        end
        depth.zero?
      end

      def same_params?(signature, method)
        declared = signature.params.map { |param| param['name'] }.sort
        declared == method.param_names.sort
      end

      def payload(signature)
        {
          'owner' => signature.owner,
          'method' => signature.name,
          'class_method' => signature.class_method,
          'params' => signature.params,
          'return_type' => signature.return_type
        }
      end
    end
  end
end

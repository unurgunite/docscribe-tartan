# frozen_string_literal: true

module Docscribe
  module Tartan
    # Renders the type encoding of `tartan ir --format json` in YARD syntax.
    module TypeFormatter
      PRIMITIVES = {
        'int' => 'Integer',
        'float' => 'Float',
        'string' => 'String',
        'bool' => 'Boolean',
        'symbol' => 'Symbol',
        'nil' => 'nil',
        'top' => 'Object',
        'bot' => 'Object'
      }.freeze

      module_function

      def format(type, in_group: false)
        return nil unless type.is_a?(Hash)

        kind = type['kind'].to_s
        return PRIMITIVES[kind] if PRIMITIVES.key?(kind)

        case kind
        when 'nominal' then format_nominal(type)
        when 'union' then format_union(type, in_group: in_group)
        when 'inter' then format_members(type, 'members', ' & ')
        when 'tuple' then format_tuple(type)
        when 'proc' then 'Proc'
        end
      end

      def format_nominal(type)
        name = type['name'].to_s
        args = Array(type['args'])
        return name if args.empty?

        formatted = args.map { |arg| format(arg, in_group: true) }.compact
        return name if formatted.empty?

        "#{name}<#{formatted.join(', ')}>"
      end

      def format_union(type, in_group:)
        members = Array(type['members']).map { |member| format(member, in_group: true) }.compact.uniq
        members.join(in_group ? ' | ' : ', ')
      end

      def format_members(type, key, separator)
        Array(type[key]).map { |member| format(member, in_group: true) }.compact.join(separator)
      end

      def format_tuple(type)
        members = Array(type['elems']).map { |member| format(member, in_group: true) }.compact
        "(#{members.join(', ')})"
      end
    end
  end
end

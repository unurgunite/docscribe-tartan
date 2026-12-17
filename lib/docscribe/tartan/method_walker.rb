# frozen_string_literal: true

module Docscribe
  module Tartan
    # Finds method definitions and their TARTAN symbols (`A#b`, `A.c` or a bare
    # top-level name) while keeping the AST node Docscribe anchors docs to.
    class MethodWalker
      MethodReference = Struct.new(
        :node, :anchor_node, :symbol, :name, :owner, :class_method, :param_names, :line,
        keyword_init: true
      )

      PARAM_TYPES = %i[arg optarg kwarg kwoptarg restarg blockarg kwrestarg].freeze

      def self.collect(ast)
        walker = new
        walker.walk(ast)
        walker.methods
      end

      attr_reader :methods

      def initialize
        @methods = []
      end

      def walk(ast)
        visit_body(ast, nil, false)
      end

      private

      def visit_body(node, owner, class_context)
        return unless node.is_a?(Parser::AST::Node)

        if node.type == :begin
          visit_sequence(node.children, owner, class_context)
        else
          visit_sequence([node], owner, class_context)
        end
      end

      def visit_sequence(nodes, owner, class_context)
        pending_sig = nil
        nodes.each do |child|
          next unless child.is_a?(Parser::AST::Node)

          if signature_node?(child)
            pending_sig = child
          elsif def_node?(child)
            record_def(child, owner, class_context, pending_sig || child)
            pending_sig = nil
          else
            pending_sig = nil
            visit_node(child, owner, class_context)
          end
        end
      end

      def visit_node(node, owner, class_context)
        case node.type
        when :class then visit_class(node, owner)
        when :module then visit_module(node, owner)
        when :sclass then visit_sclass(node, owner)
        when :def, :defs then record_def(node, owner, class_context, node)
        when :begin then visit_sequence(node.children, owner, class_context)
        else visit_children(node, owner, class_context)
        end
      end

      def visit_class(node, owner)
        name, _superclass, body = *node
        visit_body(body, qualify(owner, const_name(name)), false)
      end

      def visit_module(node, owner)
        name, body = *node
        visit_body(body, qualify(owner, const_name(name)), false)
      end

      def visit_sclass(node, owner)
        receiver, body = *node
        visit_body(body, singleton_owner(receiver, owner), true)
      end

      def visit_children(node, owner, class_context)
        node.children.each do |child|
          visit_node(child, owner, class_context) if child.is_a?(Parser::AST::Node)
        end
      end

      def singleton_owner(receiver, owner)
        return owner if self_node?(receiver)
        return qualify(owner, const_name(receiver)) if const_node?(receiver)

        owner
      end

      def record_def(node, owner, class_context, anchor)
        if node.type == :defs
          record_singleton_def(node, owner, anchor)
        else
          record_instance_def(node, owner, class_context, anchor)
        end
      end

      def record_instance_def(node, owner, class_context, anchor)
        name, args, = *node
        add_method(node, anchor, owner, name, class_context, args)
      end

      def record_singleton_def(node, owner, anchor)
        receiver, name, args, = *node
        def_owner = const_node?(receiver) ? qualify(owner, const_name(receiver)) : owner
        add_method(node, anchor, def_owner, name, true, args)
      end

      def add_method(node, anchor, owner, name, class_method, args)
        @methods << MethodReference.new(
          node: node,
          anchor_node: anchor,
          symbol: symbol_for(owner, name, class_method),
          name: name.to_s,
          owner: owner,
          class_method: class_method,
          param_names: param_names(args),
          line: node.loc.line
        )
      end

      def symbol_for(owner, name, class_method)
        return name.to_s if owner.nil? || owner.empty?

        "#{owner}#{class_method ? '.' : '#'}#{name}"
      end

      def param_names(args)
        return [] unless args.is_a?(Parser::AST::Node) && args.type == :args

        args.children.filter_map do |arg|
          next unless arg.is_a?(Parser::AST::Node) && PARAM_TYPES.include?(arg.type)

          name = arg.children.first
          name.to_s if name.is_a?(Symbol) || name.is_a?(String)
        end
      end

      def signature_node?(node)
        return true if node.type == :send && node.children[0].nil? && node.children[1] == :sig
        return true if node.type == :block && signature_node?(node.children[0])

        false
      end

      def def_node?(node)
        %i[def defs].include?(node.type)
      end

      def self_node?(node)
        node.is_a?(Parser::AST::Node) && node.type == :self
      end

      def const_node?(node)
        node.is_a?(Parser::AST::Node) && %i[const cbase].include?(node.type)
      end

      def const_name(node)
        return '' unless node.is_a?(Parser::AST::Node)
        return '' if node.type == :cbase
        return node.to_s unless node.type == :const

        parent, name = *node
        parent_name = parent ? const_name(parent) : nil
        return name.to_s if parent_name.nil? || parent_name.empty?

        "#{parent_name}::#{name}"
      end

      def qualify(owner, name)
        cleaned = name.to_s.sub(/\A::/, '')
        return cleaned if cleaned.empty? || owner.nil? || owner.empty?

        "#{owner}::#{cleaned}"
      end
    end
  end
end

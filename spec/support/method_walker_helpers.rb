# frozen_string_literal: true

module MethodWalkerHelpers
  def methods_for(source)
    buffer = Parser::Source::Buffer.new('lib/sample.rb', source: source)
    ast = Docscribe::Parsing.parse_buffer(buffer)
    Docscribe::Tartan::MethodWalker.collect(ast)
  end
end
